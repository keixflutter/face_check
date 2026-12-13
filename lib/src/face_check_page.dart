import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'coverage.dart';
import 'face_check_controller.dart';
import 'painters.dart';
import 'tokens.dart';

/// Maps the 390×844 design artboard onto the device.
///  * content between the status bar (y 47) and home indicator (y 810)
///    is scaled uniformly to fit the safe area;
///  * header sticks to the top, buttons to the bottom, the ring/text block is
///    centred in any extra height.
class Frame {
  Frame(Size size, EdgeInsets pad) {
    w = size.width;
    h = size.height;
    top = math.max(pad.top, 24);
    bottom = math.max(pad.bottom, 20);
    final hs = h - top - bottom;
    s = math.min(w / 390, hs / 763);
    extra = hs - 763 * s;
    left = (w - 390 * s) / 2;
  }
  late final double w, h, s, top, bottom, extra, left;

  double x(double v) => left + v * s;
  double yTop(double v) => top + (v - 47) * s;
  double yMid(double v) => top + (v - 47) * s + extra / 2;
  double yBot(double v) => h - bottom - (810 - v) * s;
}

class FaceCheckPage extends StatefulWidget {
  const FaceCheckPage({super.key});
  @override
  State<FaceCheckPage> createState() => _FaceCheckPageState();
}

class _FaceCheckPageState extends State<FaceCheckPage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final c = FaceCheckController();
  final ring = RingVisuals();
  final introRing = RingVisuals();
  late final Ticker _ticker;
  Duration _last = Duration.zero;
  Phase _prevPhase = Phase.intro;

  // Static illustration on the intro card (design: 5 blue segments).
  static final _introCovered = () {
    final l = List<int>.filled(AngleCoverage.bins, 0);
    for (final seg in [7, 0, 1, 2, 3]) {
      for (var j = 0; j < AngleCoverage.binsPerSegment; j++) {
        l[seg * AngleCoverage.binsPerSegment + j] = 1;
      }
    }
    return l;
  }();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    for (var i = 0; i < AngleCoverage.bins; i++) {
      introRing.fill[i] = _introCovered[i].toDouble();
    }
    _ticker = createTicker(_onTick)..start();
    c.state.addListener(_onState);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) => c.onLifecycle(s);

  void _onState() {
    final p = c.state.value.phase;
    if (p != _prevPhase) {
      if (p == Phase.scan1Done || p == Phase.verified) {
        HapticFeedback.mediumImpact();
      } else if (p == Phase.spoof || p == Phase.timeout) {
        HapticFeedback.heavyImpact();
      } else if (p == Phase.scan1 || p == Phase.scan2) {
        HapticFeedback.selectionClick();
      }
      _prevPhase = p;
      if (!_ticker.isActive) _ticker.start();
    }
  }

  void _onTick(Duration now) {
    final dt = ((now - _last).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _last = now;
    final st = c.state.value;
    final p = st.phase;
    final scanning = p == Phase.scan1 || p == Phase.scan2;

    final Color color = switch (p) {
      Phase.scan1Done || Phase.depth || Phase.verified => FC.green,
      Phase.spoof => FC.red,
      Phase.timeout => FC.muted,
      _ => FC.blue,
    };
    final moved = ring.step(
      dt: dt,
      covered: c.coverage.covered,
      targetColor: color,
      targetLock: p == Phase.hold ? 1 : 0,
      targetGuide: scanning && c.live.present && !st.faceLost ? c.guideAngle : null,
      targetBadge: p == Phase.verified
          ? BadgeKind.check
          : p == Phase.spoof
              ? BadgeKind.alert
              : BadgeKind.none,
      targetBadgeColor: p == Phase.spoof ? FC.red : FC.green,
      poseAngle: scanning && c.live.present ? c.live.poseAngle : null,
      poseMag: c.live.poseMag,
    );
    // Repaint only when something animates (depth dots always animate).
    final l = c.live;
    final meshOn = l.present &&
        (p == Phase.hold ||
            p == Phase.scan1 ||
            p == Phase.scan1Done ||
            p == Phase.scan2 ||
            p == Phase.depth);
    // Extrapolate the last detection to the present frame (dead reckoning):
    // detector result age + its processing latency, capped at 160 ms.
    final age = l.stamp == 0
        ? 0.0
        : ((DateTime.now().microsecondsSinceEpoch - l.stamp) / 1e6).clamp(0.0, 0.2);
    // Predict only real motion: below the noise floor the gain is 0 (no
    // wobble at rest), ramping to full prediction for deliberate movement.
    double g(double v, double lo, double hi) {
      final t = ((v.abs() - lo) / (hi - lo)).clamp(0.0, 1.0);
      return v * t * t * (3 - 2 * t);
    }

    final meshMoving = ring.stepMesh(
      dt: dt,
      show: meshOn,
      center: l.eyeMid + Offset(g(l.vEx, 0.04, 0.25), g(l.vEy, 0.04, 0.25)) * age,
      size: l.iod + g(l.vIod, 0.03, 0.15) * age,
      yaw: l.yaw + g(l.vYaw, 10, 45) * age,
      pitch: l.pitch + g(l.vPitch, 10, 45) * age,
      roll: l.roll + g(l.vRoll, 10, 45) * age,
    );
    if (moved || meshMoving) {
      ring.tick();
    } else if (p == Phase.intro || p == Phase.cameraDenied) {
      _ticker.stop(); // idle: no frames scheduled on the intro screen
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    c.state.removeListener(_onState);
    c.dispose();
    ring.dispose();
    introRing.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final f = Frame(mq.size, mq.padding);
    return ColoredBox(
      color: FC.white,
      child: ValueListenableBuilder<FlowState>(
        valueListenable: c.state,
        builder: (context, st, _) {
          final intro = st.phase == Phase.intro ||
              st.phase == Phase.starting ||
              st.phase == Phase.cameraDenied;
          return Stack(
            children: [
              Positioned.fill(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 260),
                  switchInCurve: Curves.easeOut,
                  switchOutCurve: Curves.easeIn,
                  child: intro
                      ? KeyedSubtree(key: const ValueKey('intro'), child: _intro(f, st))
                      : KeyedSubtree(key: const ValueKey('flow'), child: _flow(f, st)),
                ),
              ),
              ..._header(f, st),
            ],
          );
        },
      ),
    );
  }

  // ------------------------------------------------------------------ header

  List<Widget> _header(Frame f, FlowState st) {
    final tag = switch (st.phase) {
      Phase.scan1 || Phase.scan1Done => 'Scan 1 of 2',
      Phase.scan2 => 'Scan 2 of 2',
      _ => null,
    };
    return [
      Positioned(
        left: f.x(16),
        top: f.yTop(54),
        child: _Pressable(
          onTap: () {
            if (c.phase == Phase.intro) {
              SystemNavigator.pop();
            } else {
              c.close();
            }
          },
          child: Container(
            width: 32 * f.s,
            height: 32 * f.s,
            decoration: const BoxDecoration(color: FC.chip, shape: BoxShape.circle),
            alignment: Alignment.center,
            child: CustomPaint(
              size: Size.square(12 * f.s),
              painter: const IconPainter('close'),
            ),
          ),
        ),
      ),
      Positioned(
        left: f.x(95),
        width: 200 * f.s,
        top: f.yTop(60),
        child: Text('Face Check',
            textAlign: TextAlign.center,
            style: FC.text(17 * f.s, FontWeight.w600, FC.ink)),
      ),
      Positioned(
        left: f.x(254),
        width: 120 * f.s,
        top: f.yTop(63),
        child: AnimatedOpacity(
          opacity: tag == null ? 0 : 1,
          duration: const Duration(milliseconds: 200),
          child: Text(tag ?? 'Scan 2 of 2',
              textAlign: TextAlign.right,
              style: FC.text(13 * f.s, FontWeight.w600, FC.inkSoft)),
        ),
      ),
    ];
  }

  // ------------------------------------------------------------------- intro

  Widget _intro(Frame f, FlowState st) {
    final denied = st.phase == Phase.cameraDenied;
    final center = Offset(f.x(195), f.yMid(250));
    final cam = 160 * f.s;
    Widget step(int n, double y, String label) => Positioned(
          left: f.x(40),
          top: f.yMid(y),
          child: Row(
            children: [
              Container(
                width: 28 * f.s,
                height: 28 * f.s,
                alignment: Alignment.center,
                decoration:
                    const BoxDecoration(color: FC.badgeBg, shape: BoxShape.circle),
                child: Text('$n', style: FC.text(14 * f.s, FontWeight.w700, FC.blue)),
              ),
              SizedBox(width: 14 * f.s),
              Text(label, style: FC.text(15 * f.s, FontWeight.w500, FC.ink)),
            ],
          ),
        );

    return Stack(
      children: [
        Positioned(
          left: center.dx - cam / 2,
          top: center.dy - cam / 2,
          width: cam,
          height: cam,
          child: ClipOval(
            child: OverflowBox(
              maxWidth: 179.2 * f.s,
              maxHeight: 179.2 * f.s,
              // design: feed 179.2 px, offset (-9.6, -18.6) inside the 160 px circle
              alignment: const Alignment(0, 0.9375),
              child: Image.asset(
                'assets/images/intro_face.jpg',
                width: 179.2 * f.s,
                height: 179.2 * f.s,
                fit: BoxFit.cover,
                filterQuality: FilterQuality.medium,
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: RepaintBoundary(
            child: CustomPaint(
              painter: RingPainter(introRing, center: center, radius: 98 * f.s, scale: f.s),
            ),
          ),
        ),
        Positioned(
          left: f.x(25),
          width: 340 * f.s,
          top: f.yMid(380),
          child: Text(
            denied ? 'Camera access needed' : 'Confirm it’s really you',
            textAlign: TextAlign.center,
            style: FC.text(28 * f.s, FontWeight.w700, FC.ink, spacing: -0.6 * f.s),
          ),
        ),
        Positioned(
          left: f.x(35),
          width: 320 * f.s,
          top: f.yMid(424),
          child: Text(
            denied
                ? 'Allow camera access for this app in Settings, then try again.'
                : 'A quick face scan, the same way phones unlock with your face. It takes about 20 seconds.',
            textAlign: TextAlign.center,
            style: FC.text(16 * f.s, FontWeight.w400, FC.inkSoft, height: 1.4),
          ),
        ),
        step(1, 520, 'Center your face in the circle'),
        step(2, 568, 'Move your head slowly in a circle, twice'),
        step(3, 616, 'Keep your eyes on the screen'),
        Positioned(
          left: f.x(20),
          width: 350 * f.s,
          top: f.yBot(714),
          child: Text(
            'Your face data is encrypted and used only for this check.',
            textAlign: TextAlign.center,
            style: FC.text(12 * f.s, FontWeight.w400, FC.inkSoft),
          ),
        ),
        _button(f, 744, denied ? 'Try Again' : 'Start Face Check', c.start,
            busy: st.phase == Phase.starting),
      ],
    );
  }

  // -------------------------------------------------------------------- flow

  Widget _flow(Frame f, FlowState st) {
    final p = st.phase;
    final center = Offset(f.x(195), f.yMid(380));
    final cam = 260 * f.s;
    final (head, help) = _copy(st);

    final buttons = <Widget>[
      if (p == Phase.scan1Done) _button(f, 744, 'Continue', c.continueToScan2),
      if (p == Phase.verified) _button(f, 744, 'Done', c.close),
      if (p == Phase.timeout) _button(f, 744, 'Try Again', c.retry),
      if (p == Phase.spoof) ...[
        _button(f, 686, 'Try Again', c.retry),
        _button(f, 744, 'Cancel', c.close, secondary: true),
      ],
    ];

    return Stack(
      children: [
        Positioned(
          left: center.dx - cam / 2,
          top: center.dy - cam / 2,
          width: cam,
          height: cam,
          child: RepaintBoundary(child: _cameraCircle(f, st, cam)),
        ),
        Positioned.fill(
          child: RepaintBoundary(
            child: CustomPaint(
              painter: RingPainter(ring, center: center, radius: 152 * f.s, scale: f.s),
            ),
          ),
        ),
        Positioned(
          left: f.x(30),
          width: 330 * f.s,
          top: f.yMid(570),
          child: _Swap(
            text: head,
            style: FC.text(22 * f.s, FontWeight.w700, FC.ink, spacing: -0.4 * f.s),
          ),
        ),
        Positioned(
          left: f.x(40),
          width: 310 * f.s,
          top: f.yMid(606),
          child: _Swap(
            text: help,
            style: FC.text(15 * f.s, FontWeight.w400, FC.inkSoft, height: 1.4),
          ),
        ),
        if (p == Phase.scan1 || p == Phase.scan2)
          Positioned(
            left: f.x(95),
            width: 200 * f.s,
            top: f.yMid(700),
            child: ValueListenableBuilder<int>(
              valueListenable: c.percent,
              builder: (_, v, _) => Text('$v% captured',
                  textAlign: TextAlign.center,
                  style: FC.text(13 * f.s, FontWeight.w600, FC.blue)),
            ),
          ),
        if (p == Phase.depth) ..._checklist(f),
        ...buttons,
      ],
    );
  }

  (String, String) _copy(FlowState st) {
    switch (st.phase) {
      case Phase.positioning:
        return switch (st.hint) {
          Hint.closer => ('Move a little closer', 'Your face should fill most of the circle.'),
          Hint.farther => ('Move back a little', 'Your whole face should fit inside the circle.'),
          Hint.dark => (
              'Find better lighting',
              'Face a window or a lamp so your whole face is evenly lit.'
            ),
          Hint.center => ('Move into the circle', 'Keep your whole face inside the circle.'),
          _ => (
              'Position your face in the circle',
              'Hold your phone at eye level, about an arm’s length away.'
            ),
        };
      case Phase.hold:
        return ('Hold still', 'Look at the screen with your eyes open.');
      case Phase.scan1:
        return (
          'Move your head in a circle',
          st.faceLost
              ? 'Keep your whole face inside the circle.'
              : 'Slowly tilt your head toward the arrow until the ring is complete.'
        );
      case Phase.scan2:
        return (
          'Move your head in a circle',
          st.faceLost
              ? 'Keep your whole face inside the circle.'
              : 'Same as before. Follow the arrow until the ring is complete.'
        );
      case Phase.scan1Done:
        return ('One more time', 'We need a second scan to capture your face from every angle.');
      case Phase.depth:
        return ('Checking depth…', 'Keep looking at the screen. This takes a second.');
      case Phase.verified:
        return ('You’re verified', 'We’ve confirmed it’s really you. You can continue.');
      case Phase.spoof:
        return (
          'We couldn’t confirm a live face',
          'Photos, screens and masks can’t be used. Make sure you’re in front of the camera yourself.'
        );
      case Phase.timeout:
        return (
          'Check timed out',
          'We didn’t capture enough angles. Move your head slowly in a full circle.'
        );
      default:
        return ('', '');
    }
  }

  List<Widget> _checklist(Frame f) {
    Widget row(int bit, double y, String label) => Positioned(
          left: f.x(120),
          top: f.yMid(y),
          child: ValueListenableBuilder<int>(
            valueListenable: c.checks,
            builder: (_, mask, _) {
              final done = mask & bit != 0;
              return Row(
                children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    width: 16 * f.s,
                    height: 16 * f.s,
                    decoration: BoxDecoration(
                        color: done ? FC.green : FC.ringIdle, shape: BoxShape.circle),
                  ),
                  SizedBox(width: 10 * f.s),
                  AnimatedDefaultTextStyle(
                    duration: const Duration(milliseconds: 220),
                    style: FC.text(14 * f.s, FontWeight.w500, done ? FC.ink : FC.inkSoft),
                    child: Text(label),
                  ),
                ],
              );
            },
          ),
        );
    return [
      row(1, 676, '3D depth'),
      row(2, 704, 'Eyes on screen'),
      row(4, 732, 'Natural movement'),
    ];
  }

  Widget _cameraCircle(Frame f, FlowState st, double d) {
    final p = st.phase;
    final showPlaceholder =
        (p == Phase.positioning && st.hint == Hint.noFace) || p == Phase.timeout;
    return ClipOval(
      child: Stack(
        fit: StackFit.expand,
        children: [
          const ColoredBox(color: FC.placeholder),
          ValueListenableBuilder<bool>(
            valueListenable: c.previewReady,
            builder: (_, ready, _) {
              final src = c.source;
              if (!ready || src == null) return const SizedBox.shrink();
              Widget preview = src.preview();
              if (p == Phase.spoof) {
                preview = ColorFiltered(
                  colorFilter: const ColorFilter.matrix(<double>[
                    0.2126, 0.7152, 0.0722, 0, 0, //
                    0.2126, 0.7152, 0.0722, 0, 0, //
                    0.2126, 0.7152, 0.0722, 0, 0, //
                    0, 0, 0, 1, 0,
                  ]),
                  child: preview,
                );
              }
              return preview;
            },
          ),
          IgnorePointer(child: CustomPaint(painter: FaceMeshPainter(ring, f.s))),
          IgnorePointer(
            child: AnimatedOpacity(
              opacity: showPlaceholder ? 1 : 0,
              duration: const Duration(milliseconds: 240),
              child: ColoredBox(
                color: FC.placeholder,
                child: Center(
                  child: CustomPaint(
                    size: Size.square((p == Phase.timeout ? 64 : 72) * f.s),
                    painter: IconPainter(p == Phase.timeout ? 'clock' : 'person'),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _button(Frame f, double y, String label, VoidCallback onTap,
      {bool secondary = false, bool busy = false}) {
    return Positioned(
      left: f.x(16),
      width: 358 * f.s,
      top: f.yBot(y),
      height: 52 * f.s,
      child: _Pressable(
        onTap: busy ? null : onTap,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: secondary ? FC.chip : FC.blue,
            borderRadius: BorderRadius.circular(26 * f.s),
          ),
          child: Center(
            child: Text(label,
                style:
                    FC.text(17 * f.s, FontWeight.w600, secondary ? FC.ink : FC.white)),
          ),
        ),
      ),
    );
  }
}

/// Cross-fades text changes without layout jumps.
class _Swap extends StatelessWidget {
  const _Swap({required this.text, required this.style});
  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
        duration: const Duration(milliseconds: 180),
        layoutBuilder: (cur, prev) => Stack(
          alignment: Alignment.topCenter,
          children: [...prev, ?cur],
        ),
        child: Text(text, key: ValueKey(text), textAlign: TextAlign.center, style: style),
      );
}

/// Opacity press feedback (iOS-like), no Material dependency.
class _Pressable extends StatefulWidget {
  const _Pressable({required this.child, required this.onTap});
  final Widget child;
  final VoidCallback? onTap;
  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  bool _down = false;
  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _down = true),
        onTapCancel: () => setState(() => _down = false),
        onTapUp: (_) => setState(() => _down = false),
        onTap: widget.onTap,
        child: AnimatedOpacity(
          opacity: widget.onTap == null ? 0.6 : (_down ? 0.7 : 1),
          duration: const Duration(milliseconds: 120),
          child: widget.child,
        ),
      );
}
