import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'motion.dart';

/// The mascot is decorative and never covers comic pages or handles taps.
enum MascotScene { still, empty, loading, success, failure }

class PaoMascot extends StatefulWidget {
  const PaoMascot({
    super.key,
    this.width = 96,
    this.scene = MascotScene.still,
    this.onDark = false,
    this.idleBlink = false,
    this.visible = true,
  });

  final double width;
  final MascotScene scene;
  final bool onDark;
  /// Enable only on an empty shelf or an introduction that remains visible.
  final bool idleBlink;
  /// The page must set this false when a retained widget leaves the viewport.
  final bool visible;

  @override
  State<PaoMascot> createState() => _PaoMascotState();
}

class _PaoMascotState extends State<PaoMascot>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController entry = AnimationController(
    vsync: this, duration: const Duration(milliseconds: 220));
  late final AnimationController gesture = AnimationController(
    vsync: this, duration: const Duration(milliseconds: 300));
  late final AnimationController blink = AnimationController(
    vsync: this, duration: const Duration(milliseconds: 150));

  Timer? blinkTimer;
  bool foreground = true;
  bool canAnimate = false;
  bool started = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncMotion();
  }

  @override
  void didUpdateWidget(covariant PaoMascot oldWidget) {
    super.didUpdateWidget(oldWidget);
    final sceneChanged = widget.scene != oldWidget.scene;
    if (sceneChanged || widget.visible != oldWidget.visible) {
      _syncMotion(sceneChanged: sceneChanged);
    } else {
      _scheduleBlink();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (mounted) _syncMotion();
  }

  bool get _staticScene => widget.scene == MascotScene.loading ||
      widget.scene == MascotScene.failure;

  bool get _gestureScene => widget.scene == MascotScene.empty ||
      widget.scene == MascotScene.success;

  void _syncMotion({bool sceneChanged = false}) {
    final allowed = widget.visible && foreground &&
        TickerMode.valuesOf(context).enabled &&
        !BubbleMotion.reduced(context) && !_staticScene;
    if (!allowed) {
      canAnimate = false;
      blinkTimer?.cancel();
      blinkTimer = null;
      entry.stop();
      gesture.stop();
      blink.stop();
      entry.value = 1;
      gesture.value = 0;
      blink.value = 0;
      return;
    }
    canAnimate = true;
    if (sceneChanged && !_gestureScene) {
      gesture.stop();
      gesture.value = 0;
      blink.stop();
      blink.value = 0;
    }
    if (!started) {
      started = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted || !canAnimate) return;
        try {
          await entry.forward(from: 0);
          if (mounted && canAnimate && _gestureScene) {
            _playGesture();
          }
        } on TickerCanceled {
          // The page left the tree during its brief entrance.
        }
      });
    } else if (sceneChanged && _gestureScene && entry.isCompleted) {
      final requested = widget.scene;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && canAnimate && widget.scene == requested &&
            entry.isCompleted) {
          _playGesture();
        }
      });
    }
    _scheduleBlink();
  }

  void _playGesture() {
    gesture.duration = Duration(milliseconds:
        widget.scene == MascotScene.success ? 260 : 300);
    gesture.forward(from: 0);
  }

  void _scheduleBlink() {
    final shouldBlink = canAnimate && widget.visible && widget.idleBlink &&
        widget.scene == MascotScene.empty;
    if (!shouldBlink) {
      blinkTimer?.cancel();
      blinkTimer = null;
      return;
    }
    blinkTimer ??= Timer.periodic(const Duration(seconds: 7), (_) {
      if (mounted && canAnimate && !blink.isAnimating) {
        blink.forward(from: 0);
      }
    });
  }

  @override
  void dispose() {
    blinkTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    entry.dispose();
    gesture.dispose();
    blink.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    image: true,
    label: '泡泡漫画吉祥物，漫画页小精灵',
    child: IgnorePointer(
      child: RepaintBoundary(
        child: SizedBox(
          width: widget.width,
          height: widget.width * 360 / 320,
          child: CustomPaint(
            painter: _MascotPainter(
              entry: entry,
              gesture: gesture,
              blink: blink,
              scene: widget.scene,
              onDark: widget.onDark,
            ),
          ),
        ),
      ),
    ),
  );
}

class _MascotPainter extends CustomPainter {
  _MascotPainter({
    required this.entry,
    required this.gesture,
    required this.blink,
    required this.scene,
    required this.onDark,
  }) : super(repaint: Listenable.merge([entry, gesture, blink]));

  final AnimationController entry;
  final AnimationController gesture;
  final AnimationController blink;
  final MascotScene scene;
  final bool onDark;

  static const acid = Color(0xffb8ff3d);
  static const ink = Color(0xff07100c);
  static const paper = Color(0xffeff8ef);
  static const mint = Color(0xff58ffc2);
  static const depth = Color(0xff315a38);

  Paint _paint(Color color) => Paint()
    ..color = color
    ..isAntiAlias = true;

  void _shape(Canvas canvas, Path path, Color color,
      {Color? outline, double width = 0}) {
    canvas.drawPath(path, _paint(color));
    if (outline != null) {
      canvas.drawPath(path, _paint(outline)
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round);
    }
  }

  void _stroke(Canvas canvas, Path path, Color color, double width) {
    canvas.drawPath(path, _paint(color)
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round);
  }

  Path _body() => Path()
    ..moveTo(100, 65)..lineTo(219, 65)..lineTo(245, 92)
    ..lineTo(245, 257)..quadraticBezierTo(245, 280, 222, 280)
    ..lineTo(99, 280)..quadraticBezierTo(76, 280, 76, 257)
    ..lineTo(76, 89)..quadraticBezierTo(76, 65, 100, 65)..close();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 320, size.height / 360);
    final eased = Curves.easeOutCubic.transform(entry.value);
    final beat = math.sin(math.pi * gesture.value);
    final flip = scene == MascotScene.empty || scene == MascotScene.success
        ? beat : 0.0;
    final nod = scene == MascotScene.success ? 4 * math.pi / 180 * beat : 0.0;
    final eyeClose = math.sin(math.pi * blink.value).clamp(0.0, 1.0);

    canvas.saveLayer(const Rect.fromLTWH(0, 0, 320, 360),
        _paint(Colors.white.withValues(alpha: eased)));
    canvas.drawOval(const Rect.fromLTWH(72, 322, 176, 24),
        _paint(ink.withValues(alpha: 0.24)));
    canvas.translate(160, 176 + 8 * (1 - eased));
    canvas.rotate(nod);
    final scale = 0.96 + 0.04 * eased;
    canvas.scale(scale, scale);
    canvas.translate(-160, -176);
    if (onDark) {
      _stroke(canvas, _body(), paper, 20);
    }
    _drawFeet(canvas);
    _drawArms(canvas);
    canvas.save();
    canvas.translate(7, 8);
    _shape(canvas, _body(), depth, outline: ink, width: 8);
    canvas.restore();
    _shape(canvas, _body(), acid, outline: ink, width: 8);
    _drawCorner(canvas, flip);
    canvas.drawRRect(RRect.fromRectAndRadius(
      const Rect.fromLTWH(100, 133, 118, 46), const Radius.circular(23)),
      _paint(ink));
    _drawEyes(canvas, eyeClose);
    _stroke(canvas, Path()..moveTo(144, 187)..quadraticBezierTo(160, 202, 177, 187),
        ink, 7);
    _drawLogo(canvas);
    canvas.restore();
    canvas.restore();
  }

  void _drawFeet(Canvas canvas) {
    final legs = Path()..moveTo(128, 274)..lineTo(119, 314)
      ..moveTo(195, 274)..lineTo(206, 314);
    _stroke(canvas, legs, ink, 15);
    _stroke(canvas, legs, acid, 7);
    final left = Path()..moveTo(94, 316)
      ..quadraticBezierTo(98, 300, 116, 300)..lineTo(134, 300)
      ..quadraticBezierTo(142, 300, 144, 315)..lineTo(141, 325)
      ..lineTo(98, 325)..quadraticBezierTo(90, 323, 94, 316)..close();
    final right = Path()..moveTo(185, 315)
      ..quadraticBezierTo(188, 300, 204, 300)..lineTo(222, 300)
      ..quadraticBezierTo(239, 300, 242, 317)..lineTo(237, 325)
      ..lineTo(190, 325)..close();
    _shape(canvas, left, paper, outline: ink, width: 7);
    _shape(canvas, right, paper, outline: ink, width: 7);
  }

  void _drawArms(Canvas canvas) {
    final arms = Path()..moveTo(80, 165)..quadraticBezierTo(62, 161, 55, 143)
      ..moveTo(240, 174)..quadraticBezierTo(257, 175, 267, 152);
    _stroke(canvas, arms, ink, 17);
    _stroke(canvas, arms, acid, 8);
    canvas.save();
    canvas.translate(10, 0);
    final left = Path()..moveTo(31, 144)
      ..quadraticBezierTo(20, 134, 27, 123)..lineTo(35, 119)
      ..lineTo(31, 109)..quadraticBezierTo(28, 100, 36, 97)
      ..quadraticBezierTo(42, 95, 47, 102)..lineTo(54, 115)
      ..quadraticBezierTo(65, 118, 66, 129)..lineTo(60, 143)
      ..quadraticBezierTo(50, 152, 31, 144)..close();
    _shape(canvas, left, acid, outline: ink, width: 7);
    canvas.restore();
    canvas.save();
    canvas.translate(-10, 0);
    final right = Path()..moveTo(272, 146)
      ..quadraticBezierTo(270, 129, 282, 122)..lineTo(290, 118)
      ..quadraticBezierTo(298, 113, 303, 120)
      ..quadraticBezierTo(308, 128, 300, 134)..lineTo(295, 138)
      ..quadraticBezierTo(300, 153, 291, 160)..lineTo(277, 162)
      ..quadraticBezierTo(268, 157, 272, 146)..close();
    _shape(canvas, right, acid, outline: ink, width: 7);
    canvas.restore();
  }

  void _drawCorner(Canvas canvas, double lift) {
    canvas.save();
    canvas.translate(219, 65);
    canvas.rotate(-8 * math.pi / 180 * lift);
    canvas.translate(-219, -65);
    final corner = Path()..moveTo(219, 65)..lineTo(219, 92)
      ..lineTo(245, 92)..close();
    _shape(canvas, corner, mint, outline: ink, width: 7);
    canvas.restore();
  }

  void _drawEyes(Canvas canvas, double close) {
    final height = 1 - 0.9 * close;
    final left = Path()..moveTo(118, 153)..lineTo(145, 144)
      ..lineTo(140, 166)..lineTo(114, 165)..close();
    final right = Path()..moveTo(172, 144)..lineTo(201, 153)
      ..lineTo(205, 165)..lineTo(176, 166)..close();
    for (final eye in [left, right]) {
      canvas.save();
      canvas.translate(0, 155);
      canvas.scale(1, height);
      canvas.translate(0, -155);
      _shape(canvas, eye, paper);
      canvas.restore();
    }
  }

  void _drawLogo(Canvas canvas) {
    canvas.save();
    canvas.translate(110, 187);
    canvas.scale(0.72, 0.72);
    final p = Path()..moveTo(34, 27)..lineTo(76, 27)
      ..cubicTo(92, 27, 105, 39.8, 105, 55.5)
      ..cubicTo(105, 71.2, 92, 84, 76, 84)
      ..lineTo(58, 84)..lineTo(58, 105)..lineTo(34, 105)..close();
    _shape(canvas, p, ink);
    canvas.drawRRect(RRect.fromRectAndRadius(
      const Rect.fromLTWH(56, 44, 34, 26), const Radius.circular(7)),
      _paint(acid));
    _shape(canvas, Path()..moveTo(72, 44)..lineTo(77, 44)
      ..lineTo(69, 70)..lineTo(64, 70)..close(), ink);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MascotPainter oldDelegate) =>
      oldDelegate.scene != scene || oldDelegate.onDark != onDark ||
      oldDelegate.entry != entry || oldDelegate.gesture != gesture ||
      oldDelegate.blink != blink;
}
