import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'coverage.dart';
import 'face_mesh_data.dart';
import 'tokens.dart';

enum BadgeKind { none, check, alert }

/// Everything the ring needs, animated by a ticker in the page.
/// Values are mutated in place; [tick] notifies the painter (no rebuilds).
class RingVisuals extends ChangeNotifier {
  final Float32List fill = Float32List(AngleCoverage.bins);
  Color fillColor = FC.blue;
  double segmentsAlpha = 1;
  double lock = 0; // 0..1 green lock ring ("Hold still")
  double guideAngle = 0;
  double guideAlpha = 0;
  double badge = 0; // 0..1 scale-in
  BadgeKind badgeKind = BadgeKind.none;
  Color badgeColor = FC.green;
  double time = 0;

  /// Radial tick ring: extra length of each bar (design px), driven by where
  /// the head points (live) and the next missing angle (gentle pulse).
  static const int ticks = 96;
  final Float32List tickLen = Float32List(ticks);

  // Face-mesh overlay, eased every frame toward the detector's values so the
  // dots glide at display rate even though ML Kit runs at ~15–30 fps.
  double meshAlpha = 0;
  double meshX = .5, meshY = .45, meshSize = .18; // eye midpoint + IOD (circle units)
  double meshYaw = 0, meshPitch = 0, meshRoll = 0;

  void tick() => notifyListeners();

  bool stepMesh({
    required double dt,
    required bool show,
    required Offset center,
    required double size,
    required double yaw,
    required double pitch,
    required double roll,
  }) {
    final wasHidden = meshAlpha == 0;
    final moved = _approach(() => meshAlpha, (v) => meshAlpha = v, show ? 1 : 0, dt / 0.3);
    if (show) {
      final k = wasHidden ? 1.0 : 1 - math.exp(-dt * 30); // ~33 ms ease
      meshX += (center.dx - meshX) * k;
      meshY += (center.dy - meshY) * k;
      meshSize += (size - meshSize) * k;
      meshYaw += (yaw - meshYaw) * k;
      meshPitch += (pitch - meshPitch) * k;
      meshRoll += (roll - meshRoll) * k;
    }
    return moved || meshAlpha > 0;
  }

  /// Advances all animations toward targets. Returns true if anything moved.
  bool step({
    required double dt,
    required Uint8List covered,
    required Color targetColor,
    required double targetLock,
    required double? targetGuide,
    required BadgeKind targetBadge,
    required Color targetBadgeColor,
    double? poseAngle,
    double poseMag = 0,
  }) {
    var moved = false;
    time += dt;

    // Bins grow along the ring (≈180 ms per bin) and clear fast on reset.
    for (var i = 0; i < fill.length; i++) {
      final t = covered[i].toDouble();
      final f = fill[i];
      if (f != t) {
        fill[i] = t > f ? math.min(t, f + dt / 0.18) : math.max(t, f - dt / 0.22);
        moved = true;
      }
    }

    final k = 1 - math.exp(-dt * 12);
    if (fillColor != targetColor) {
      final c = Color.lerp(fillColor, targetColor, k)!;
      fillColor = _close(c, targetColor) ? targetColor : c;
      moved = true;
    }

    moved |= _approach(() => lock, (v) => lock = v, targetLock, dt / 0.22);
    segmentsAlpha = 1 - lock;

    if (targetGuide != null) {
      if (guideAlpha == 0) guideAngle = targetGuide;
      var d = (targetGuide - guideAngle) % 360;
      if (d > 180) d -= 360;
      if (d < -180) d += 360;
      if (d.abs() > 0.05) {
        guideAngle = (guideAngle + d * (1 - math.exp(-dt * 9))) % 360;
        moved = true;
      }
    }
    moved |= _approach(
        () => guideAlpha, (v) => guideAlpha = v, targetGuide == null ? 0 : 1, dt / 0.2);

    // Tick lengths: bars toward the head direction stretch out; bars at the
    // nearest missing angle breathe.
    final kt = 1 - math.exp(-dt * 20);
    final pull = poseAngle == null ? 0.0 : 13 * math.min(poseMag, 1.3) / 1.3;
    final pulse = guideAlpha * (0.5 + 0.5 * math.sin(time * 7)) * 6;
    for (var i = 0; i < ticks; i++) {
      final a = i * 360 / ticks;
      var target = 0.0;
      if (pull > 0) {
        final d = _angDist(a, poseAngle!) / 16;
        target += pull * math.exp(-d * d);
      }
      if (pulse > 0) {
        final d = _angDist(a, guideAngle) / 9;
        target += pulse * math.exp(-d * d);
      }
      final cur = tickLen[i];
      if ((target - cur).abs() > 0.01) {
        tickLen[i] = cur + (target - cur) * kt;
        moved = true;
      } else if (cur != target) {
        tickLen[i] = target;
        moved = true;
      }
    }

    if (targetBadge != badgeKind) {
      if (badge > 0) {
        moved |= _approach(() => badge, (v) => badge = v, 0, dt / 0.12);
      } else {
        badgeKind = targetBadge;
        badgeColor = targetBadgeColor;
        moved = true;
      }
    } else if (badgeKind != BadgeKind.none) {
      moved |= _approach(() => badge, (v) => badge = v, 1, dt / 0.35);
    }
    return moved;
  }

  static double _angDist(double a, double b) {
    final d = (a - b).abs() % 360;
    return d > 180 ? 360 - d : d;
  }

  static bool _close(Color a, Color b) =>
      (a.r - b.r).abs() < .004 && (a.g - b.g).abs() < .004 && (a.b - b.b).abs() < .004;

  static bool _approach(double Function() get, void Function(double) set, double target,
      double speed) {
    final v = get();
    if (v == target) return false;
    set(v < target ? math.min(target, v + speed) : math.max(target, v - speed));
    return true;
  }
}

/// Radial tick coverage ring, lock ring and result badge.
class RingPainter extends CustomPainter {
  RingPainter(this.v, {required this.center, required this.radius, required this.scale})
      : super(repaint: v);

  final RingVisuals v;
  final Offset center;
  final double radius;
  final double scale;

  static double _rad(double clockFromTopDeg) => (clockFromTopDeg - 90) * math.pi / 180;

  @override
  void paint(Canvas canvas, Size size) {

    if (v.segmentsAlpha > 0.001) {
      // Radial bars (Face ID-style), geometry relative to the main ring.
      final g = radius / 152;
      final inner = radius - 9 * g;
      final idle = Path(), filled = Path();
      for (var i = 0; i < RingVisuals.ticks; i++) {
        final deg = i * 360 / RingVisuals.ticks;
        final f = v.fill[AngleCoverage.binOf(deg)];
        final len = (9 + 5 * f + v.tickLen[i]) * g;
        final a = _rad(deg);
        final ca = math.cos(a), sa = math.sin(a);
        final path = f >= 0.5 ? filled : idle;
        path
          ..moveTo(center.dx + ca * inner, center.dy + sa * inner)
          ..lineTo(center.dx + ca * (inner + len), center.dy + sa * (inner + len));
      }
      final w = 3.2 * g;
      canvas.drawPath(
        idle,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = w
          ..strokeCap = StrokeCap.round
          ..color = FC.ringIdle.withValues(alpha: v.segmentsAlpha),
      );
      canvas.drawPath(
        filled,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = w
          ..strokeCap = StrokeCap.round
          ..color = v.fillColor.withValues(alpha: v.fillColor.a * v.segmentsAlpha),
      );
    }

    if (v.lock > 0.001) {
      canvas.drawCircle(
        center,
        140 * scale * (0.97 + 0.03 * v.lock),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4 * scale
          ..color = FC.green.withValues(alpha: v.lock),
      );
    }

    if (v.badge > 0.001 && v.badgeKind != BadgeKind.none) _badge(canvas);
  }

  void _badge(Canvas canvas) {
    // Centre at 135° on r = 144 (design: 48 px badge at 273,458).
    final a = _rad(135);
    final p = center + Offset(math.cos(a), math.sin(a)) * 144 * scale;
    final t = Curves.easeOutBack.transform(v.badge.clamp(0, 1));
    final s = scale * t;
    canvas.drawCircle(p, 24 * s, Paint()..color = v.badgeColor);
    canvas.drawCircle(
      p,
      24 * s,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4 * s
        ..color = FC.white,
    );
    final ink = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6 * s
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = FC.white;
    if (v.badgeKind == BadgeKind.check) {
      canvas.drawPath(
        Path()
          ..moveTo(p.dx - 6 * s, p.dy + 0.5 * s)
          ..lineTo(p.dx - 1.8 * s, p.dy + 4.5 * s)
          ..lineTo(p.dx + 6 * s, p.dy - 4 * s),
        ink,
      );
    } else {
      canvas.drawLine(p + Offset(0, -5.5 * s), p + Offset(0, 1.5 * s), ink);
      canvas.drawCircle(p + Offset(0, 5.5 * s), 1.6 * s, Paint()..color = FC.white);
    }
  }

  @override
  bool shouldRepaint(RingPainter old) =>
      old.center != center || old.radius != radius || old.scale != scale || old.v != v;
}

/// "AI scan" overlay ("Checking depth…" in the design): navy tint + cyan dots
/// on a real 3-D face surface (MediaPipe canonical face, resampled to a grid).
///
/// Fitted every frame from the detector: eye midpoint → position, inter-ocular
/// distance → scale, yaw/pitch/roll → rotation. Each dot is lit by its surface
/// normal, so nose, brows, cheeks, lips and chin read as relief, and dots on
/// surfaces turned away from the camera vanish. 551 points, 5 draw calls.
class FaceMeshPainter extends CustomPainter {
  FaceMeshPainter(this.v, this.scale) : super(repaint: v);
  final RingVisuals v;
  final double scale;

  static final Float32List _m = Float32List.fromList(kFaceMesh);
  static final _buckets = List.generate(5, (_) => <double>[]);
  // Light from the front, slightly above (screen y is down).
  static const _lx = 0.0, _ly = -0.38, _lz = 0.925;

  @override
  void paint(Canvas canvas, Size size) {
    final a = v.meshAlpha;
    if (a <= 0.001) return;
    canvas.drawRect(
        Offset.zero & size, Paint()..color = FC.scanTint.withValues(alpha: FC.scanTint.a * a));

    final d = size.width;
    final ya = -v.meshYaw * math.pi / 180; // mirrored preview
    final pa = v.meshPitch * math.pi / 180;
    final ra = v.meshRoll * math.pi / 180;
    final cy = math.cos(ya), sy = math.sin(ya);
    final cp = math.cos(pa), sp = math.sin(pa);
    final cr = math.cos(ra), sr = math.sin(ra);

    // Rotate a vector; writes screen x,y and depth z into _o.
    void rot(double x, double y, double z) {
      final x1 = x * cy + z * sy;
      final z1 = -x * sy + z * cy;
      final y1 = y * cp - z1 * sp;
      _o2 = y * sp + z1 * cp;
      _o0 = x1 * cr - y1 * sr;
      _o1 = x1 * sr + y1 * cr;
    }

    rot(kFaceEyeA[0], kFaceEyeA[1], kFaceEyeA[2]);
    final ax = _o0, ay = _o1;
    rot(kFaceEyeB[0], kFaceEyeB[1], kFaceEyeB[2]);
    final bx = _o0, by = _o1;
    // meshSize is the frontal-equivalent IOD, so divide by the model's frontal
    // eye distance (not the rotated one) — scale stays put when the head turns.
    const eyeCm = 6.302;
    // 0.98: visual fit on device (mesh read ~2–4 px wide of the face edge).
    final k = v.meshSize * d / eyeCm * 0.98; // px per cm
    final tx = v.meshX * d - k * (ax + bx) / 2;
    final ty = v.meshY * d - k * (ay + by) / 2;
    final sweep = (v.time % 2.0) / 2.0 * 26 - 13; // scan band, cm, top→bottom

    for (final b in _buckets) {
      b.clear();
    }
    final m = _m;
    for (var i = 0; i < m.length; i += 6) {
      rot(m[i + 3], m[i + 4], m[i + 5]); // normal
      final nz = _o2;
      if (nz < 0.12) continue; // facing away / grazing → hidden
      final lambert = (_o0 * _lx + _o1 * _ly + nz * _lz).clamp(0.0, 1.0);
      rot(m[i], m[i + 1], m[i + 2]); // position
      final band = 1 - (m[i + 1] - sweep).abs() / 1.6;
      var o = 0.12 + 0.78 * lambert * lambert + (band > 0 ? 0.5 * band : 0);
      o *= (nz - 0.12) / 0.3 < 1 ? (nz - 0.12) / 0.3 : 1; // soft silhouette
      o = o.clamp(0.0, 1.0);
      _buckets[(o * 4.999).floor()]
        ..add(tx + _o0 * k)
        ..add(ty + _o1 * k);
    }
    final dot = (k * 0.17).clamp(1.2 * scale, 3.2 * scale);
    for (var i = 0; i < 5; i++) {
      final pts = _buckets[i];
      if (pts.isEmpty) continue;
      canvas.drawRawPoints(
        ui.PointMode.points,
        Float32List.fromList(pts),
        Paint()
          ..strokeCap = StrokeCap.round
          ..strokeWidth = dot * (0.75 + i * 0.12)
          ..color = FC.depthDot.withValues(alpha: (0.12 + i * 0.22) * a),
      );
    }
  }

  static double _o0 = 0, _o1 = 0, _o2 = 0;

  @override
  bool shouldRepaint(FaceMeshPainter old) => old.v != v || old.scale != scale;
}

/// Icons drawn as vectors (no icon font, crisp at any scale).
class IconPainter extends CustomPainter {
  const IconPainter(this.kind);
  final String kind; // close | person | clock

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    if (kind == 'close') {
      final p = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8 * s / 12
        ..strokeCap = StrokeCap.round
        ..color = FC.ink;
      final a = s / 12, b = s * 11 / 12;
      canvas.drawLine(Offset(a, a), Offset(b, b), p);
      canvas.drawLine(Offset(b, a), Offset(a, b), p);
      return;
    }
    final k = s / 72; // icon box is 72 (person) / 64 (clock) in the design
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = FC.muted;
    final c = Offset(s / 2, s / 2);
    if (kind == 'person') {
      p.strokeWidth = 3 * k;
      canvas.drawCircle(c + Offset(0, -8 * k), 14 * k, p);
      canvas.drawPath(
        Path()
          ..moveTo(c.dx - 26 * k, c.dy + 30 * k)
          ..cubicTo(c.dx - 23 * k, c.dy + 17 * k, c.dx - 13 * k, c.dy + 10 * k, c.dx,
              c.dy + 10 * k)
          ..cubicTo(c.dx + 13 * k, c.dy + 10 * k, c.dx + 23 * k, c.dy + 17 * k,
              c.dx + 26 * k, c.dy + 30 * k),
        p,
      );
    } else {
      final q = s / 64;
      p.strokeWidth = 3.5 * q;
      canvas.drawCircle(c, 26 * q, p);
      canvas.drawPath(
        Path()
          ..moveTo(c.dx, c.dy - 14 * q)
          ..lineTo(c.dx, c.dy)
          ..lineTo(c.dx + 9 * q, c.dy + 6 * q),
        p,
      );
    }
  }

  @override
  bool shouldRepaint(IconPainter old) => old.kind != kind;
}
