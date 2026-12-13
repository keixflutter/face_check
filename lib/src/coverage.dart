import 'dart:typed_data';

/// Angular coverage of head poses, split into the 8 ring segments of the
/// design, each subdivided into [binsPerSegment] bins so the ring can fill
/// partially (as in "08 Scan 1 – Move head").
///
/// Angles are in degrees, clockwise from 12 o'clock, in *screen* space.
class AngleCoverage {
  static const int segments = 8;
  static const int binsPerSegment = 6;
  static const int bins = segments * binsPerSegment; // 48
  static const double binDeg = 360 / bins; // 7.5°

  final Uint8List covered = Uint8List(bins);
  int count = 0;
  double? _last;

  double get progress => count / bins;

  void reset() {
    covered.fillRange(0, bins, 0);
    count = 0;
    _last = null;
  }

  /// Bin b spans [b*7.5 - 22.5, b*7.5 - 15) so that segment i
  /// (bins 6i..6i+5) is centred on i*45°.
  static int binOf(double a) => (((a + 22.5) % 360 + 360) % 360 ~/ binDeg) % bins;
  static double binCenter(int b) => b * binDeg - 22.5 + binDeg / 2;

  void _mark(int b) {
    if (covered[b] == 0) {
      covered[b] = 1;
      count++;
    }
  }

  /// Adds a pose sample. Consecutive samples less than 70° apart fill the arc
  /// between them, so a 15 fps detector still yields a continuous sweep.
  void add(double a) {
    final last = _last;
    if (last != null) {
      final d = _delta(last, a);
      if (d.abs() <= 70) {
        final steps = (d.abs() / (binDeg / 2)).ceil();
        for (var i = 0; i <= steps; i++) {
          _mark(binOf(last + d * i / (steps == 0 ? 1 : steps)));
        }
        _last = a;
        return;
      }
    }
    _mark(binOf(a));
    _last = a;
  }

  /// Head went back to centre: next sample starts a new stroke.
  void lift() => _last = null;

  /// Fills every remaining bin (used once coverage is "good enough").
  void completeAll() {
    covered.fillRange(0, bins, 1);
    count = bins;
  }

  /// Centre angle of the uncovered bin closest to [from].
  double? nearestGap(double from) {
    if (count >= bins) return null;
    final start = binOf(from);
    for (var k = 0; k <= bins ~/ 2; k++) {
      final cw = (start + k) % bins;
      if (covered[cw] == 0) return binCenter(cw);
      final ccw = (start - k + bins) % bins;
      if (covered[ccw] == 0) return binCenter(ccw);
    }
    return null;
  }

  static double _delta(double from, double to) {
    var d = (to - from) % 360;
    if (d > 180) d -= 360;
    if (d < -180) d += 360;
    return d;
  }
}
