import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show AppLifecycleState, Offset, Size;

import 'package:flutter/foundation.dart';

import 'camera_source.dart';
import 'coverage.dart';
import 'liveness_math.dart';

enum Phase {
  intro,
  starting,
  cameraDenied,
  positioning,
  hold,
  scan1,
  scan1Done,
  scan2,
  depth,
  verified,
  spoof,
  timeout,
}

enum Hint { none, noFace, closer, farther, dark, center }

@immutable
class FlowState {
  const FlowState(this.phase, [this.hint = Hint.none, this.faceLost = false]);
  final Phase phase;
  final Hint hint;
  final bool faceLost;

  @override
  bool operator ==(Object other) =>
      other is FlowState && other.phase == phase && other.hint == hint && other.faceLost == faceLost;
  @override
  int get hashCode => Object.hash(phase, hint, faceLost);
}

/// Live values read by the painter every frame (no widget rebuilds).
class LiveFace {
  bool present = false;
  Offset center = const Offset(.5, .5); // in the visible (circle) square, 0..1
  double size = 0; // face width / circle diameter
  double poseAngle = 0; // deg clockwise from top (screen)
  double poseMag = 0; // 1.0 = scan threshold
  double yaw = 0, pitch = 0, roll = 0; // filtered Euler angles (deg, ML Kit)
  Offset eyeMid = const Offset(.5, .45); // midpoint of the eyes, circle coords
  double iod = 0.18; // inter-ocular distance / circle diameter

  /// Per-second velocities + capture time, used by the UI to extrapolate the
  /// pose to "now" and hide detector latency.
  int stamp = 0;
  double vx = 0, vy = 0, vSize = 0, vYaw = 0, vPitch = 0, vRoll = 0;
  double vEx = 0, vEy = 0, vIod = 0;
  Offset _pc = const Offset(.5, .5), _pe = const Offset(.5, .45);
  double _ps = 0, _py = 0, _pp = 0, _pr = 0, _pi = 0;

  void updateVelocity(int t) {
    final dt = stamp == 0 ? 0.0 : (t - stamp) / 1e6;
    if (dt > 0 && dt < 0.4) {
      const k = 0.35; // EMA on velocity (prediction magnifies its noise)
      double ema(double old, double nw) => old + (nw - old) * k;
      vx = ema(vx, (center.dx - _pc.dx) / dt);
      vy = ema(vy, (center.dy - _pc.dy) / dt);
      vSize = ema(vSize, (size - _ps) / dt);
      vYaw = ema(vYaw, (yaw - _py) / dt);
      vPitch = ema(vPitch, (pitch - _pp) / dt);
      vRoll = ema(vRoll, (roll - _pr) / dt);
      vEx = ema(vEx, (eyeMid.dx - _pe.dx) / dt);
      vEy = ema(vEy, (eyeMid.dy - _pe.dy) / dt);
      vIod = ema(vIod, (iod - _pi) / dt);
    } else {
      vx = vy = vSize = vYaw = vPitch = vRoll = vEx = vEy = vIod = 0;
    }
    _pe = eyeMid;
    _pi = iod;
    stamp = t;
    _pc = center;
    _ps = size;
    _py = yaw;
    _pp = pitch;
    _pr = roll;
  }
}

/// Owns camera + ML Kit + the liveness state machine.
///
/// Performance model:
///  * camera at 480p, one frame in flight (frames arriving while ML Kit is
///    busy are dropped, never queued) → no backlog, constant latency;
///  * all results go into plain fields + ValueNotifiers; the ring is painted by
///    a ticker that interpolates, so UI stays at display refresh rate (60/120)
///    regardless of detector fps.
class FaceCheckController with WidgetsBindingObserverMixin {
  FaceCheckController();

  final state = ValueNotifier(const FlowState(Phase.intro));
  final percent = ValueNotifier<int>(0);
  final checks = ValueNotifier<int>(0); // bitmask: 1 depth, 2 eyes, 4 movement
  final previewReady = ValueNotifier<bool>(false);
  CameraSource? source;

  final coverage = AngleCoverage();
  final live = LiveFace();
  double? guideAngle; // where the arrow should sit, null = hidden

  bool _disposed = false;
  int _session = 0;

  // --- tuning -------------------------------------------------------------
  static const _yawFull = 17.0; // deg of yaw that counts as "turned"
  static const _pitchFull = 11.0; // deg of pitch that counts as "tilted"
  static const _minSize = 0.40, _maxSize = 0.86;
  static const _maxOffCenter = 0.16;
  static const _minLuma = 52.0;
  static const _holdMicros = 700000;
  static const _scanTimeout = Duration(seconds: 20);
  static const _depthTimeout = Duration(seconds: 8);
  static const _completeAt = 0.94;

  // --- filters / evidence -------------------------------------------------
  // Light filtering: beta high = almost no lag while moving, still steady at rest.
  final _yawF = OneEuro(minCutoff: 2.0, beta: 0.15);
  final _pitchF = OneEuro(minCutoff: 2.0, beta: 0.15);
  final _rollF = OneEuro(minCutoff: 2.0, beta: 0.15);
  final _cxF = OneEuro(minCutoff: 2.5, beta: 8),
      _cyF = OneEuro(minCutoff: 2.5, beta: 8),
      _sizeF = OneEuro(minCutoff: 2.0, beta: 4),
      _exF = OneEuro(minCutoff: 2.5, beta: 8),
      _eyF = OneEuro(minCutoff: 2.5, beta: 8),
      _iodF = OneEuro(minCutoff: 1.4, beta: 3); // steadier than position, still quick
  double _iodRatio = 0;
  Offset _eyeOff = Offset.zero;
  final depth = ParallaxDepth();
  final blink = BlinkDetector();
  double _smileMin = 1, _smileMax = 0;
  final List<FacePoints> _refFrames = [];

  Hint _pendingHint = Hint.none;
  int _pendingSince = 0;
  int? _goodSince;
  int _lastFaceAt = 0;
  int _eyesOnMicros = 0;
  int? _depthPrevT;
  int _statStart = 0, _statFrames = 0, _statMicros = 0;
  Timer? _timer;
  DateTime? _depthStart;

  Phase get phase => state.value.phase;

  // ======================================================================
  // Public actions
  // ======================================================================

  Future<void> start() async {
    if (phase == Phase.starting) return;
    _set(const FlowState(Phase.starting));
    final ok = await _openCamera();
    if (!ok) return;
    _resetEvidence();
    _set(const FlowState(Phase.positioning, Hint.noFace));
  }

  void continueToScan2() {
    if (phase != Phase.scan1Done) return;
    coverage.reset();
    percent.value = 0;
    _enterScan(Phase.scan2);
  }

  Future<void> retry() async {
    _timer?.cancel();
    final src = source;
    if (src == null) {
      await start();
      return;
    }
    _resetEvidence();
    await src.resume();
    _set(const FlowState(Phase.positioning, Hint.noFace));
  }

  Future<void> close() async {
    _timer?.cancel();
    await _closeCamera();
    _resetEvidence();
    _set(const FlowState(Phase.intro));
  }

  Future<void> dispose() async {
    _disposed = true;
    _timer?.cancel();
    await _closeCamera();
    state.dispose();
    percent.dispose();
    checks.dispose();
    previewReady.dispose();
  }

  // App backgrounded → release camera; foreground → restart the check.
  @override
  void onLifecycle(AppLifecycleState s) {
    // Only `paused`: `inactive` also fires while the OS permission dialog is up.
    if (s == AppLifecycleState.paused || s == AppLifecycleState.hidden) {
      if (source != null) {
        _timer?.cancel();
        _closeCamera();
        if (phase != Phase.intro && phase != Phase.cameraDenied) {
          _set(const FlowState(Phase.intro));
        }
      }
    }
  }

  // ======================================================================
  // Camera
  // ======================================================================

  Future<bool> _openCamera() async {
    final session = ++_session;
    final src = CameraSource.platform();
    try {
      await src.open((r) {
        if (session == _session && !_disposed) _onFrame(r);
      });
      if (session != _session || _disposed) {
        await src.close();
        return false;
      }
      source = src;
      previewReady.value = true;
      return true;
    } on CameraDeniedException {
      await src.close();
      _set(const FlowState(Phase.cameraDenied));
      return false;
    } catch (e) {
      debugPrint('camera: $e');
      await src.close();
      _set(const FlowState(Phase.cameraDenied));
      return false;
    }
  }

  Future<void> _closeCamera() async {
    _session++;
    previewReady.value = false;
    final src = source;
    source = null;
    await src?.close();
  }

  // ======================================================================
  // Frame pipeline
  // ======================================================================

  void _onFrame(FrameResult r) {
    final now = DateTime.now().microsecondsSinceEpoch;
    _statFrames++;
    _statMicros += now - r.t;
    if (now - _statStart >= 1000000) {
      debugPrint('detect: $_statFrames fps, latency '
          '${(_statMicros / math.max(1, _statFrames) / 1000).toStringAsFixed(1)} ms');
      _statStart = now;
      _statFrames = 0;
      _statMicros = 0;
    }
    _onFaces(r.faces, r.size, r.luma, r.t);
  }

  void _onFaces(List<FaceSample> faces, Size raw, double luma, int t) {
    // Upright (portrait) frame size as ML Kit reports coordinates.
    final uw = raw.width;
    final uh = raw.height;
    // The circle shows the centred square of the upright frame (BoxFit.cover).
    final side = uw;
    final top = (uh - side) / 2;

    FaceSample? f;
    for (final x in faces) {
      if (f == null || x.box.width > f.box.width) f = x;
    }

    if (f == null) {
      live.present = false;
      _handleNoFace(t);
      return;
    }

    _lastFaceAt = t;
    final bb = f.box;
    final cx = 1 - (bb.center.dx / side); // mirrored like the preview
    final cy = (bb.center.dy - top) / side;
    live
      ..present = true
      ..center = Offset(_cxF.filter(cx, t), _cyF.filter(cy, t))
      ..size = _sizeF.filter(bb.width / side, t);

    // Mesh anchor. Eye landmarks are exact when frontal but jump on side
    // views (far eye hidden), so we learn, while frontal, how eye distance and
    // eye position relate to the face box height (which barely changes when
    // the head turns) and lean on that as yaw grows.
    final faceH = bb.height / side;
    final boxC = Offset(cx, cy);
    final pts = f.points;
    final rawYaw = (f.yaw ?? 0).abs(), rawPitch = (f.pitch ?? 0).abs();
    Offset? eyeDet;
    if (pts != null) {
      final em = (pts.lEye + pts.rEye) / 2;
      eyeDet = Offset(1 - em.dx / side, (em.dy - top) / side);
      if (rawYaw < 10 && rawPitch < 10) {
        final r = pts.iod / side / faceH;
        final off = (eyeDet - boxC) / faceH;
        if (_iodRatio == 0) {
          _iodRatio = r;
          _eyeOff = off;
        } else {
          _iodRatio += (r - _iodRatio) * 0.08;
          _eyeOff += (off - _eyeOff) * 0.08;
        }
      }
    }
    final ratio = _iodRatio == 0 ? 0.42 : _iodRatio;
    final eyeOff = _iodRatio == 0 ? const Offset(0, -0.12) : _eyeOff;
    final eyeFromBox = boxC + eyeOff * faceH;
    final w = eyeDet == null ? 0.0 : (1 - rawYaw / 28).clamp(0.0, 1.0);
    final eye = eyeDet == null ? eyeFromBox : eyeDet * w + eyeFromBox * (1 - w);
    live
      ..eyeMid = Offset(_exF.filter(eye.dx, t), _eyF.filter(eye.dy, t))
      ..iod = _iodF.filter(faceH * ratio, t); // frontal-equivalent IOD

    final yaw = _yawF.filter(f.yaw ?? 0, t);
    final pitch = _pitchF.filter(f.pitch ?? 0, t);
    live
      ..yaw = yaw
      ..pitch = pitch
      ..roll = _rollF.filter(f.roll ?? 0, t);
    live.updateVelocity(t);
    // Screen vector of where the nose points (preview is mirrored).
    final nx = -yaw / _yawFull;
    final ny = -pitch / _pitchFull;
    live.poseMag = math.sqrt(nx * nx + ny * ny);
    live.poseAngle = (math.atan2(nx, -ny) * 180 / math.pi + 360) % 360;

    blink.add(f.leftEyeOpen, f.rightEyeOpen, t);
    final sm = f.smile;
    if (sm != null) {
      _smileMin = math.min(_smileMin, sm);
      _smileMax = math.max(_smileMax, sm);
    }

    switch (phase) {
      case Phase.positioning:
      case Phase.hold:
        _positioning(f, luma, t);
      case Phase.scan1:
      case Phase.scan2:
        _scanning(f, t);
      case Phase.depth:
        _depthFrame(f, t);
      default:
        break;
    }
  }

  // ---------------------------------------------------------------- phases

  void _handleNoFace(int t) {
    switch (phase) {
      case Phase.positioning:
      case Phase.hold:
        _goodSince = null;
        _proposeHint(Hint.noFace, t);
      case Phase.scan1:
      case Phase.scan2:
        coverage.lift();
        guideAngle = null;
        if (t - _lastFaceAt > 600000 && !state.value.faceLost) {
          _set(FlowState(phase, Hint.none, true));
        }
      default:
        break;
    }
  }

  Hint _qualityHint(double luma) {
    if (luma < _minLuma) return Hint.dark;
    final off = (live.center - const Offset(.5, .5)).distance;
    if (off > _maxOffCenter) return Hint.center;
    if (live.size < _minSize) return Hint.closer;
    if (live.size > _maxSize) return Hint.farther;
    return Hint.none;
  }

  void _positioning(FaceSample f, double luma, int t) {
    final hint = _qualityHint(luma);
    final frontal = live.poseMag < 0.75;
    final eyes = (f.leftEyeOpen ?? 1) > 0.35 &&
        (f.rightEyeOpen ?? 1) > 0.35;
    final good = hint == Hint.none;

    if (!good) {
      _goodSince = null;
      _refFrames.clear();
      _proposeHint(hint, t);
      return;
    }
    if (phase == Phase.positioning) {
      _set(const FlowState(Phase.hold));
    }
    _pendingHint = Hint.none;
    if (!frontal || !eyes) {
      _goodSince = null;
      _refFrames.clear();
      return;
    }
    _goodSince ??= t;
    final pts = f.points;
    if (pts != null) _refFrames.add(pts);
    if (t - _goodSince! >= _holdMicros && _refFrames.length >= 3) {
      depth.reference = _average(_refFrames);
      _refFrames.clear();
      _enterScan(Phase.scan1);
    }
  }

  /// Debounced hint changes so the headline never flickers.
  void _proposeHint(Hint h, int t) {
    final cur = state.value;
    if (cur.phase == Phase.positioning && cur.hint == h) {
      _pendingHint = h;
      return;
    }
    if (_pendingHint != h) {
      _pendingHint = h;
      _pendingSince = t;
      // first hint after the "finding" state shows immediately
      if (!(cur.phase == Phase.positioning && cur.hint == Hint.noFace)) return;
    }
    if (t - _pendingSince >= 300000 ||
        (cur.phase == Phase.positioning && cur.hint == Hint.noFace)) {
      _set(FlowState(Phase.positioning, h));
    }
  }

  void _enterScan(Phase p) {
    coverage.lift();
    guideAngle = null;
    _set(FlowState(p));
    _timer?.cancel();
    _timer = Timer(_scanTimeout, () {
      if (phase == Phase.scan1 || phase == Phase.scan2) _finishTimeout();
    });
  }

  void _scanning(FaceSample f, int t) {
    if (state.value.faceLost) _set(FlowState(phase));

    if (live.poseMag >= 1) {
      coverage.add(live.poseAngle);
      final pts = f.points;
      if (pts != null) depth.addSample(pts);
    } else if (live.poseMag < 0.45) {
      coverage.lift();
    }
    final pc = (coverage.progress * 100).floor();
    if (pc != percent.value) percent.value = pc;

    // Keep the current target while the head is near centre (angle is noise
    // there) so the arrow doesn't wander.
    final g = guideAngle;
    if (g == null ||
        coverage.covered[AngleCoverage.binOf(g)] == 1 ||
        live.poseMag >= 0.5) {
      guideAngle = coverage.nearestGap(live.poseMag >= 0.5 ? live.poseAngle : (g ?? 0));
    }

    if (coverage.progress >= _completeAt) {
      coverage.completeAll();
      percent.value = 100;
      guideAngle = null;
      _timer?.cancel();
      if (phase == Phase.scan1) {
        _set(const FlowState(Phase.scan1Done));
      } else {
        _enterDepth();
      }
    }
  }

  void _enterDepth() {
    checks.value = 0;
    _eyesOnMicros = 0;
    _depthPrevT = null;
    _depthStart = DateTime.now();
    _set(const FlowState(Phase.depth));
    if (kDebugMode) {
      debugPrint('depth: score=${depth.score.toStringAsFixed(3)} '
          'n=${depth.residuals.length} blinks=${blink.blinks} '
          'smileRange=${(_smileMax - _smileMin).toStringAsFixed(2)}');
    }
    // Reveal the geometric result after a beat so the scan reads as a step.
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 900), () {
      if (phase != Phase.depth) return;
      if (depth.isThreeD) {
        checks.value |= 1;
      } else {
        _finish(false);
      }
    });
  }

  void _depthFrame(FaceSample f, int t) {
    final elapsed = DateTime.now().difference(_depthStart!);
    final prev = _depthPrevT;
    _depthPrevT = t;
    final dtMicros = prev == null ? 0 : math.min(150000, t - prev);
    final frontal = live.poseMag < 0.7;
    final eyesOpen = (f.leftEyeOpen ?? 0) > 0.5 &&
        (f.rightEyeOpen ?? 0) > 0.5;
    if ((checks.value & 1) != 0) {
      if (frontal && eyesOpen) _eyesOnMicros += dtMicros;
      if ((checks.value & 2) == 0 && _eyesOnMicros >= 500000) {
        checks.value |= 2;
      }
      final moved = blink.blinks > 0 || (_smileMax - _smileMin) > 0.35;
      if ((checks.value & 2) != 0 && (checks.value & 4) == 0 && moved) {
        checks.value |= 4;
        _timer?.cancel();
        _timer = Timer(const Duration(milliseconds: 550), () {
          if (phase == Phase.depth) _finish(true);
        });
      }
    }
    if (elapsed > _depthTimeout && (checks.value & 4) == 0) _finish(false);
  }

  Future<void> _finish(bool live_) async {
    _timer?.cancel();
    await source?.pause(); // freeze the last frame like the design
    _set(FlowState(live_ ? Phase.verified : Phase.spoof));
  }

  Future<void> _finishTimeout() async {
    await source?.pause();
    _set(const FlowState(Phase.timeout));
  }

  // ---------------------------------------------------------------- helpers

  static FacePoints _average(List<FacePoints> l) {
    Offset avg(Offset Function(FacePoints) g) =>
        l.map(g).reduce((a, b) => a + b) / l.length.toDouble();
    return FacePoints(avg((e) => e.lEye), avg((e) => e.rEye), avg((e) => e.lMouth),
        avg((e) => e.rMouth), avg((e) => e.nose));
  }

  void _resetEvidence() {
    coverage.reset();
    percent.value = 0;
    checks.value = 0;
    depth.reset();
    blink.reset();
    _smileMin = 1;
    _smileMax = 0;
    _refFrames.clear();
    _goodSince = null;
    _pendingHint = Hint.none;
    guideAngle = null;
    live.present = false;
    live.stamp = 0;
    _iodRatio = 0;
    for (final f in [_yawF, _pitchF, _rollF, _cxF, _cyF, _sizeF, _exF, _eyF, _iodF]) {
      f.reset();
    }
  }

  void _set(FlowState s) {
    if (_disposed) return;
    if (state.value != s) state.value = s;
  }
}

/// Tiny mixin so the page can forward lifecycle events without the controller
/// depending on widgets.
mixin WidgetsBindingObserverMixin {
  void onLifecycle(AppLifecycleState s);
}
