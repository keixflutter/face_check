import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';

import 'liveness_math.dart';

/// One detected face, platform-neutral. Coordinates are upright image pixels.
class FaceSample {
  FaceSample({
    required this.box,
    this.yaw,
    this.pitch,
    this.roll,
    this.leftEyeOpen,
    this.rightEyeOpen,
    this.smile,
    this.points,
  });
  final Rect box;
  final double? yaw, pitch, roll, leftEyeOpen, rightEyeOpen, smile;
  final FacePoints? points;
}

class FrameResult {
  FrameResult(this.t, this.size, this.luma, this.faces);
  final int t; // capture time, epoch µs
  final Size size; // upright frame size
  final double luma;
  final List<FaceSample> faces;
}

class CameraDeniedException implements Exception {}

abstract class CameraSource {
  factory CameraSource.platform() =>
      Platform.isAndroid ? NativeCameraSource() : PluginCameraSource();

  /// Opens the front camera and starts delivering results.
  /// Throws [CameraDeniedException] if permission is refused.
  Future<void> open(void Function(FrameResult) onFrame);
  Future<void> pause(); // freeze preview + stop analysis
  Future<void> resume();
  Future<void> setAnalyzing(bool on);
  Future<void> close();

  /// Mirrored, upright preview; parent sizes it (use inside FittedBox.cover).
  Widget preview();
}

// ============================================================================
// Android: CameraX + ML Kit in Kotlin (FaceCameraPlugin.kt)
// ============================================================================

class _PreviewInfo {
  const _PreviewInfo(this.textureId, this.width, this.height, this.upright, this.rotation);
  final int textureId;
  final double width, height;
  final bool upright; // texture already rotated by the SurfaceTexture transform
  final int rotation; // clockwise degrees still to apply when !upright
}

class NativeCameraSource implements CameraSource {
  static const _methods = MethodChannel('face_check/camera');
  static const _events = EventChannel('face_check/faces');

  final _info = ValueNotifier<_PreviewInfo?>(null);
  StreamSubscription<dynamic>? _sub;
  int? _textureId;
  bool _handles = false;
  int _sensor = 270;
  double _w = 0, _h = 0;
  int? _xfRotation;
  bool _xfCamera = true;

  @override
  Future<void> open(void Function(FrameResult) onFrame) async {
    _sub ??= _events.receiveBroadcastStream().listen((dynamic e) {
      final m = e as Map;
      switch (m['type']) {
        case 'frame':
          onFrame(_parse(m));
        case 'preview':
          _w = (m['width'] as num).toDouble();
          _h = (m['height'] as num).toDouble();
          _publish();
        case 'transform':
          _xfRotation = m['rotation'] as int;
          _xfCamera = m['hasCameraTransform'] as bool;
          _publish();
      }
    });
    try {
      final r = await _methods.invokeMapMethod<String, dynamic>('start');
      _textureId = r!['textureId'] as int;
      _handles = r['handlesCropAndRotation'] as bool;
      _sensor = r['sensor'] as int;
      _publish();
    } on PlatformException catch (e) {
      if (e.code == 'denied') throw CameraDeniedException();
      rethrow;
    }
  }

  void _publish() {
    final id = _textureId;
    if (id == null || _w == 0) return;
    final upright = _handles && _xfCamera;
    _info.value = _PreviewInfo(id, _w, _h, upright, _xfRotation ?? _sensor);
  }

  static FrameResult _parse(Map m) {
    final faces = <FaceSample>[];
    for (final dynamic raw in m['faces'] as List) {
      final a = raw as Float64List;
      double? v(int i) => a[i].isNaN ? null : a[i];
      FacePoints? pts;
      if (a[10] == 1) {
        Offset p(int i) => Offset(a[11 + i * 2], a[12 + i * 2]);
        pts = FacePoints(p(0), p(1), p(2), p(3), p(4));
      }
      faces.add(FaceSample(
        box: Rect.fromLTRB(a[0], a[1], a[2], a[3]),
        yaw: v(4),
        pitch: v(5),
        roll: v(6),
        leftEyeOpen: v(7),
        rightEyeOpen: v(8),
        smile: v(9),
        points: pts,
      ));
    }
    return FrameResult(
      m['t'] as int,
      Size((m['w'] as int).toDouble(), (m['h'] as int).toDouble()),
      (m['luma'] as num).toDouble(),
      faces,
    );
  }

  @override
  Future<void> pause() => _methods.invokeMethod('pause');
  @override
  Future<void> resume() => _methods.invokeMethod('resume');
  @override
  Future<void> setAnalyzing(bool on) => _methods.invokeMethod('analyze', on);

  @override
  Future<void> close() async {
    await _sub?.cancel();
    _sub = null;
    _info.value = null;
    _textureId = null;
    _w = _h = 0;
    _xfRotation = null;
    try {
      await _methods.invokeMethod('stop');
    } catch (_) {}
  }

  @override
  Widget preview() => ValueListenableBuilder<_PreviewInfo?>(
        valueListenable: _info,
        builder: (_, i, _) {
          if (i == null) return const SizedBox.shrink();
          final long = math.max(i.width, i.height), short = math.min(i.width, i.height);
          Widget tex = Texture(textureId: i.textureId, filterQuality: FilterQuality.low);
          final Widget upright;
          if (i.upright) {
            upright = SizedBox(width: short, height: long, child: tex);
          } else {
            upright = RotatedBox(
              quarterTurns: i.rotation ~/ 90,
              child: SizedBox(width: i.width, height: i.height, child: tex),
            );
          }
          // Front camera: show like a mirror.
          return FittedBox(
            fit: BoxFit.cover,
            clipBehavior: Clip.hardEdge,
            child: Transform.flip(flipX: true, child: upright),
          );
        },
      );
}

// ============================================================================
// iOS (and fallback): camera plugin image stream + google_mlkit plugin
// ============================================================================

class PluginCameraSource implements CameraSource {
  CameraController? _c;
  FaceDetector? _det;
  bool _busy = false;
  bool _analyze = true;
  final _ready = ValueNotifier(false);
  void Function(FrameResult)? _onFrame;

  @override
  Future<void> open(void Function(FrameResult) onFrame) async {
    _onFrame = onFrame;
    final cams = await availableCameras();
    final front = cams.firstWhere((c) => c.lensDirection == CameraLensDirection.front,
        orElse: () => cams.first);
    final c = CameraController(front, ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup:
            Platform.isAndroid ? ImageFormatGroup.nv21 : ImageFormatGroup.bgra8888);
    try {
      await c.initialize();
    } on CameraException catch (e) {
      await c.dispose();
      if (e.code.contains('Denied') || e.code.contains('denied')) {
        throw CameraDeniedException();
      }
      rethrow;
    }
    await c.lockCaptureOrientation(DeviceOrientation.portraitUp);
    _c = c;
    _det ??= FaceDetector(
      options: FaceDetectorOptions(
        performanceMode: FaceDetectorMode.fast,
        enableLandmarks: true,
        enableClassification: true,
        minFaceSize: 0.2,
      ),
    );
    await c.startImageStream(_frame);
    _ready.value = true;
  }

  void _frame(CameraImage img) {
    final c = _c, det = _det;
    if (_busy || !_analyze || c == null || det == null) return;
    final input = _toInput(img, c.description);
    if (input == null) return;
    _busy = true;
    final t = DateTime.now().microsecondsSinceEpoch;
    final luma = _centerLuma(img);
    final raw = Size(img.width.toDouble(), img.height.toDouble());
    det.processImage(input).then((faces) {
      final cb = _onFrame;
      if (cb == null) return;
      cb(FrameResult(
        t,
        Size(math.min(raw.width, raw.height), math.max(raw.width, raw.height)),
        luma,
        faces.map(_sample).toList(),
      ));
    }).catchError((Object e) {
      debugPrint('mlkit: $e');
    }).whenComplete(() => _busy = false);
  }

  static FaceSample _sample(Face f) {
    Offset? p(FaceLandmarkType t) {
      final l = f.landmarks[t];
      return l == null ? null : Offset(l.position.x.toDouble(), l.position.y.toDouble());
    }

    final le = p(FaceLandmarkType.leftEye), re = p(FaceLandmarkType.rightEye);
    final lm = p(FaceLandmarkType.leftMouth), rm = p(FaceLandmarkType.rightMouth);
    final n = p(FaceLandmarkType.noseBase);
    return FaceSample(
      box: f.boundingBox,
      yaw: f.headEulerAngleY,
      pitch: f.headEulerAngleX,
      roll: f.headEulerAngleZ,
      leftEyeOpen: f.leftEyeOpenProbability,
      rightEyeOpen: f.rightEyeOpenProbability,
      smile: f.smilingProbability,
      points: (le == null || re == null || lm == null || rm == null || n == null)
          ? null
          : FacePoints(le, re, lm, rm, n),
    );
  }

  static InputImage? _toInput(CameraImage img, CameraDescription d) {
    final rotation = InputImageRotationValue.fromRawValue(d.sensorOrientation % 360);
    final format = InputImageFormatValue.fromRawValue(img.format.raw as int);
    if (rotation == null || format == null || img.planes.length != 1) return null;
    final p = img.planes.first;
    return InputImage.fromBytes(
      bytes: p.bytes,
      metadata: InputImageMetadata(
        size: Size(img.width.toDouble(), img.height.toDouble()),
        rotation: rotation,
        format: format,
        bytesPerRow: p.bytesPerRow,
      ),
    );
  }

  static double _centerLuma(CameraImage img) {
    final p = img.planes.first;
    final Uint8List b = p.bytes;
    final w = img.width, h = img.height, row = p.bytesPerRow;
    final bgra = Platform.isIOS;
    var sum = 0, n = 0;
    for (var j = 0; j < 16; j++) {
      final y = h ~/ 4 + (h ~/ 2) * j ~/ 16;
      for (var i = 0; i < 16; i++) {
        final x = w ~/ 4 + (w ~/ 2) * i ~/ 16;
        final o = bgra ? y * row + x * 4 : y * row + x;
        if (o + (bgra ? 2 : 0) >= b.length) continue;
        sum += bgra ? (b[o] * 29 + b[o + 1] * 150 + b[o + 2] * 77) >> 8 : b[o];
        n++;
      }
    }
    return n == 0 ? 255 : sum / n;
  }

  @override
  Future<void> pause() async {
    _analyze = false;
    try {
      await _c?.pausePreview();
    } catch (_) {}
  }

  @override
  Future<void> resume() async {
    try {
      await _c?.resumePreview();
    } catch (_) {}
    _analyze = true;
  }

  @override
  Future<void> setAnalyzing(bool on) async => _analyze = on;

  @override
  Future<void> close() async {
    _onFrame = null;
    _ready.value = false;
    final c = _c;
    _c = null;
    if (c != null) {
      try {
        if (c.value.isStreamingImages) await c.stopImageStream();
      } catch (_) {}
      await c.dispose();
    }
  }

  @override
  Widget preview() => ValueListenableBuilder<bool>(
        valueListenable: _ready,
        builder: (_, ready, _) {
          final c = _c;
          if (!ready || c == null || !c.value.isInitialized) return const SizedBox.shrink();
          final ps = c.value.previewSize!;
          return FittedBox(
            fit: BoxFit.cover,
            clipBehavior: Clip.hardEdge,
            child: SizedBox(
              width: math.min(ps.width, ps.height),
              height: math.max(ps.width, ps.height),
              child: CameraPreview(c),
            ),
          );
        },
      );
}
