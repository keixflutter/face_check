import 'dart:math' as math;
import 'dart:ui' show Offset;

/// One Euro filter: low lag when moving, low jitter when still.
class OneEuro {
  OneEuro({this.minCutoff = 1.2, this.beta = 0.02, this.dCutoff = 1.0});
  final double minCutoff, beta, dCutoff;
  double? _x, _dx;
  int? _t;

  double filter(double x, int tMicros) {
    final t0 = _t;
    _t = tMicros;
    if (t0 == null || _x == null) {
      _x = x;
      _dx = 0;
      return x;
    }
    final dt = math.max(1e-3, (tMicros - t0) / 1e6);
    final dx = (x - _x!) / dt;
    _dx = _dx! + _alpha(dCutoff, dt) * (dx - _dx!);
    final cutoff = minCutoff + beta * _dx!.abs();
    _x = _x! + _alpha(cutoff, dt) * (x - _x!);
    return _x!;
  }

  void reset() {
    _x = null;
    _dx = null;
    _t = null;
  }

  static double _alpha(double cutoff, double dt) {
    final tau = 1 / (2 * math.pi * cutoff);
    return 1 / (1 + tau / dt);
  }
}

/// Facial points used by the parallax test, in upright image pixels.
class FacePoints {
  const FacePoints(this.lEye, this.rEye, this.lMouth, this.rMouth, this.nose);
  final Offset lEye, rEye, lMouth, rMouth, nose;
  double get iod => (lEye - rEye).distance;
  List<Offset> get anchors => [lEye, rEye, lMouth, rMouth];
}

/// 3-D structure test ("3D depth").
///
/// A photo or a screen is a plane: when it is tilted, every point moves by the
/// same (nearly affine) transform. A real face is not flat: the nose sits
/// ~2 cm in front of the eye/mouth plane, so when the head turns the nose
/// drifts away from where a plane-fit of eyes + mouth corners predicts it.
///
/// We fit an affine map reference→sample on the 4 near-planar anchors and
/// measure the nose's off-plane residual, normalised by inter-ocular distance.
class ParallaxDepth {
  /// Median residual (in IOD units) above which the face is treated as 3-D.
  static const double threshold = 0.055;
  static const int minSamples = 6;

  FacePoints? reference;
  final List<double> residuals = [];

  void reset() {
    reference = null;
    residuals.clear();
  }

  void addSample(FacePoints s) {
    final ref = reference;
    if (ref == null || s.iod < 8) return;
    final a = _fitAffine(ref.anchors, s.anchors);
    if (a == null) return;
    final p = Offset(
      a[0] * ref.nose.dx + a[1] * ref.nose.dy + a[2],
      a[3] * ref.nose.dx + a[4] * ref.nose.dy + a[5],
    );
    residuals.add((p - s.nose).distance / s.iod);
    if (residuals.length > 240) residuals.removeAt(0);
  }

  double get score {
    if (residuals.isEmpty) return 0;
    final r = [...residuals]..sort();
    // 70th percentile: strong turns matter more than near-frontal samples.
    return r[(r.length * 0.7).floor().clamp(0, r.length - 1)];
  }

  bool get enoughData => residuals.length >= minSamples;
  bool get isThreeD => enoughData && score >= threshold;

  /// Least-squares 2×3 affine (row-major [a,b,c,d,e,f]).
  static List<double>? _fitAffine(List<Offset> src, List<Offset> dst) {
    double sxx = 0, sxy = 0, sx = 0, syy = 0, sy = 0;
    double ux = 0, uy = 0, u1 = 0, vx = 0, vy = 0, v1 = 0;
    final n = src.length.toDouble();
    for (var i = 0; i < src.length; i++) {
      final x = src[i].dx, y = src[i].dy, u = dst[i].dx, v = dst[i].dy;
      sxx += x * x;
      sxy += x * y;
      sx += x;
      syy += y * y;
      sy += y;
      ux += u * x;
      uy += u * y;
      u1 += u;
      vx += v * x;
      vy += v * y;
      v1 += v;
    }
    // Normal matrix M = [[sxx,sxy,sx],[sxy,syy,sy],[sx,sy,n]]
    final det = sxx * (syy * n - sy * sy) -
        sxy * (sxy * n - sy * sx) +
        sx * (sxy * sy - syy * sx);
    if (det.abs() < 1e-6) return null;
    List<double> solve(double b0, double b1, double b2) {
      final d0 = b0 * (syy * n - sy * sy) -
          sxy * (b1 * n - sy * b2) +
          sx * (b1 * sy - syy * b2);
      final d1 = sxx * (b1 * n - sy * b2) -
          b0 * (sxy * n - sy * sx) +
          sx * (sxy * b2 - b1 * sx);
      final d2 = sxx * (syy * b2 - b1 * sy) -
          sxy * (sxy * b2 - b1 * sx) +
          b0 * (sxy * sy - syy * sx);
      return [d0 / det, d1 / det, d2 / det];
    }

    return [...solve(ux, uy, u1), ...solve(vx, vy, v1)];
  }
}

/// Blink detector on the mean eye-open probability.
class BlinkDetector {
  bool _wasOpen = false;
  int? _closedAt;
  int blinks = 0;

  void reset() {
    _wasOpen = false;
    _closedAt = null;
    blinks = 0;
  }

  void add(double? l, double? r, int tMicros) {
    if (l == null || r == null) return;
    final p = (l + r) / 2;
    if (p > 0.6) {
      final c = _closedAt;
      if (c != null && tMicros - c < 900000) blinks++;
      _closedAt = null;
      _wasOpen = true;
    } else if (p < 0.3 && _wasOpen) {
      _closedAt ??= tMicros;
      _wasOpen = false;
    }
  }
}
