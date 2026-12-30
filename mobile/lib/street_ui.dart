import 'package:material_ui/material_ui.dart';

import 'motion.dart';

/// Shared visual language for the eight-screen mobile experience.
abstract final class StreetTheme {
  static final ValueNotifier<String> mode = ValueNotifier<String>('dark');
  static bool get isLight => mode.value == 'light';

  static void setMode(String value) {
    mode.value = value == 'light' ? 'light' : 'dark';
  }
}

abstract final class StreetColor {
  // Brand palette: cream, light green, fluorescent lime and deep green.
  static const cream = Color(0xfffffdee);
  static const paleGreen = Color(0xffe2fbce);
  static const electric = Color(0xffe3ef26);
  static const deepGreen = Color(0xff076653);
  static const forest = Color(0xff0c342c);
  static Color get background =>
      StreetTheme.isLight ? cream : const Color(0xff07100c);
  static Color get canvas => StreetTheme.isLight ? paleGreen : forest;
  static const reader = Color(0xff050a07);
  static Color get panel =>
      StreetTheme.isLight ? const Color(0xfffffef6) : const Color(0xff123a30);
  static Color get acid => StreetTheme.isLight ? deepGreen : electric;
  static Color get brightAccent => electric;
  static const warm = Color(0xffdfff72);
  static Color get paper => StreetTheme.isLight ? forest : cream;
  static Color get muted =>
      StreetTheme.isLight ? const Color(0xff416c5c) : const Color(0xffa6c7b0);
  static Color get line =>
      StreetTheme.isLight ? const Color(0xff7fae91) : deepGreen;
  static LinearGradient get panelGradient => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: StreetTheme.isLight
        ? const [cream, paleGreen]
        : const [forest, deepGreen],
  );
  static LinearGradient get canvasGradient => LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    stops: const [0, 0.62, 1],
    colors: StreetTheme.isLight
        ? const [cream, paleGreen, cream]
        : const [Color(0xff07100c), forest, deepGreen],
  );
  static LinearGradient get popularCompactGradient => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: StreetTheme.isLight
        ? const [cream, paleGreen]
        : const [forest, deepGreen],
  );
  static LinearGradient get detailCoverWell => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: StreetTheme.isLight
        ? const [cream, paleGreen]
        : const [forest, deepGreen],
  );
  static LinearGradient get primaryAction => LinearGradient(
    begin: Alignment.centerLeft,
    end: Alignment.centerRight,
    colors: StreetTheme.isLight
        ? const [electric, Color(0xffdfff72)]
        : const [electric, Color(0xffdfff72)],
  );
  static LinearGradient get paperGradient => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: StreetTheme.isLight
        ? const [cream, paleGreen]
        : const [deepGreen, forest],
  );
}

/// Layered bubbles keep the browsing canvas lively without covering content.
class StreetBackdrop extends StatelessWidget {
  const StreetBackdrop({super.key, required this.child, this.variant = 0});
  final Widget child;
  final int variant;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      Positioned.fill(
        child: RepaintBoundary(
          child: CustomPaint(
            painter: _StreetBackdropPainter(variant, StreetTheme.isLight),
          ),
        ),
      ),
      child,
    ],
  );
}

class _StreetBackdropPainter extends CustomPainter {
  const _StreetBackdropPainter(this.variant, this.light);
  final int variant;
  final bool light;

  @override
  void paint(Canvas canvas, Size size) {
    final width = size.width;
    final height = size.height;
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = StreetColor.canvasGradient.createShader(Offset.zero & size),
    );

    final right = variant.isEven ? width * 0.94 : width * 0.09;
    canvas.drawCircle(
      Offset(right, height * 0.16),
      width * 0.73,
      Paint()
        ..color = light ? const Color(0xffd6e9d3) : const Color(0xff1b422a),
    );
    canvas.drawCircle(
      Offset(width * (variant.isEven ? 0.08 : 0.94), height * 0.81),
      width * 0.78,
      Paint()
        ..color = light ? const Color(0xfff6faf2) : const Color(0xff0c2115),
    );
    canvas.drawCircle(
      Offset(width * 0.54, height * 0.51),
      width * 0.29,
      Paint()
        ..color = (light ? const Color(0xffa9d8a1) : const Color(0xff2a5034))
            .withValues(alpha: 0.48),
    );

    final ring = Paint()
      ..color = (light ? const Color(0xff6da737) : StreetColor.acid).withValues(
        alpha: light ? 0.2 : 0.13,
      )
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2;
    canvas.drawCircle(Offset(right, height * 0.16), width * 0.51, ring);
    canvas.drawCircle(Offset(right, height * 0.16), width * 0.62, ring);
    canvas.drawCircle(Offset(width * 0.76, height * 0.72), width * 0.28, ring);

    final small = Paint()
      ..color = (light ? const Color(0xff75a079) : StreetColor.paper)
          .withValues(alpha: 0.09);
    canvas.drawCircle(Offset(width * 0.13, height * 0.38), 15, small);
    canvas.drawCircle(Offset(width * 0.23, height * 0.42), 6, small);
    canvas.drawCircle(Offset(width * 0.87, height * 0.88), 10, small);

    // Lime reflection adds depth without changing the brand hue.
    canvas.drawCircle(
      Offset(width * 0.83, height * 0.34),
      7,
      Paint()..color = StreetColor.warm.withValues(alpha: 0.34),
    );
    canvas.drawCircle(
      Offset(width * 0.83, height * 0.34),
      11,
      Paint()
        ..color = StreetColor.warm.withValues(alpha: 0.16)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );

    // A sparse print grain sits inside the lower bubble, below all content.
    final grain = Paint()
      ..color = (light ? const Color(0xff315b39) : StreetColor.paper)
          .withValues(alpha: 0.045);
    for (double y = height * 0.64; y < height * 0.88; y += 19) {
      for (double x = width * 0.13; x < width * 0.55; x += 19) {
        canvas.drawCircle(Offset(x, y), 0.85, grain);
      }
    }

    final glint = Paint()
      ..color = (light ? const Color(0xff47844c) : StreetColor.paper)
          .withValues(alpha: 0.08)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawArc(
      Rect.fromCircle(
        center: Offset(right, height * 0.16),
        radius: width * 0.68,
      ),
      -2.2,
      0.72,
      false,
      glint,
    );
  }

  @override
  bool shouldRepaint(covariant _StreetBackdropPainter oldDelegate) =>
      variant != oldDelegate.variant || light != oldDelegate.light;
}

/// Static print dots and one soft highlight for the featured paper panel.
class StreetPaperTexture extends StatelessWidget {
  const StreetPaperTexture({super.key});

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: const _StreetPaperTexturePainter(),
    size: Size.infinite,
  );
}

class _StreetPaperTexturePainter extends CustomPainter {
  const _StreetPaperTexturePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final dot = Paint()..color = StreetColor.reader.withValues(alpha: 0.065);
    for (double y = 22; y < size.height * 0.58; y += 16) {
      for (double x = size.width * 0.65; x < size.width; x += 16) {
        canvas.drawCircle(Offset(x, y), 0.9, dot);
      }
    }
    canvas.drawArc(
      Rect.fromLTWH(11, 2, size.width - 22, size.height - 5),
      -2.5,
      0.7,
      false,
      Paint()
        ..color = const Color(0xffffffff).withValues(alpha: 0.46)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3,
    );
    canvas.drawCircle(
      Offset(size.width - 22, 20),
      5,
      Paint()..color = StreetColor.warm.withValues(alpha: 0.82),
    );
  }

  @override
  bool shouldRepaint(covariant _StreetPaperTexturePainter oldDelegate) => false;
}

enum StreetActionArtKind { sample, import }

/// Original vector artwork for the two real actions on the discovery page.
class StreetActionArt extends StatelessWidget {
  const StreetActionArt(this.kind, {super.key});
  final StreetActionArtKind kind;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(painter: _StreetActionArtPainter(kind), size: Size.infinite);
}

class _StreetActionArtPainter extends CustomPainter {
  const _StreetActionArtPainter(this.kind);
  final StreetActionArtKind kind;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    canvas.save();
    if (kind == StreetActionArtKind.import && w < 130) {
      final scale = w / 130;
      canvas.translate(w, 0);
      canvas.scale(scale);
      canvas.translate(-w, 0);
    }
    if (kind == StreetActionArtKind.sample) {
      canvas.drawCircle(
        Offset(w * 0.94, h * 0.12),
        61,
        Paint()..color = const Color(0xffb8ff3d),
      );
      canvas.drawCircle(
        Offset(w * 0.87, h * 0.26),
        48,
        Paint()..color = const Color(0xff356b42),
      );
      canvas.drawCircle(
        Offset(w * 0.87, h * 0.26),
        33,
        Paint()..color = const Color(0xffe7efd6),
      );
      canvas.drawCircle(
        Offset(w * 0.73, h * 0.15),
        8,
        Paint()..color = StreetColor.warm,
      );
      canvas.save();
      canvas.translate(w * 0.55, h * 0.04);
      canvas.rotate(-0.12);
      final page = RRect.fromRectAndRadius(
        const Rect.fromLTWH(0, 0, 52, 71),
        const Radius.circular(9),
      );
      canvas.drawRRect(page, Paint()..color = const Color(0xff102719));
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(7, 8, 38, 23),
          const Radius.circular(5),
        ),
        Paint()..color = const Color(0xffb8ff3d),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(7, 37, 16, 25),
          const Radius.circular(5),
        ),
        Paint()..color = const Color(0xffd9edd0),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(28, 37, 17, 25),
          const Radius.circular(5),
        ),
        Paint()..color = const Color(0xff9bd861),
      );
      canvas.restore();
    } else {
      canvas.drawCircle(
        Offset(w * 0.85, h * 0.14),
        66,
        Paint()..color = const Color(0xffb8ff3d),
      );
      canvas.drawCircle(
        Offset(w * 0.88, h * 0.12),
        44,
        Paint()..color = const Color(0xff285e37),
      );
      canvas.drawCircle(
        Offset(w * 0.78, h * 0.55),
        17,
        Paint()..color = const Color(0xffe7efd6).withValues(alpha: 0.32),
      );
      canvas.drawCircle(
        Offset(w * 0.97, h * 0.64),
        9,
        Paint()..color = const Color(0xffb8ff3d).withValues(alpha: 0.56),
      );
      canvas.save();
      canvas.translate(w * 0.57, h * 0.06);
      canvas.rotate(0.1);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(0, 0, 47, 62),
          const Radius.circular(8),
        ),
        Paint()..color = const Color(0xffe7efd6),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(7, 10, 33, 20),
          const Radius.circular(5),
        ),
        Paint()..color = const Color(0xffb8ff3d),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(7, 36, 15, 18),
          const Radius.circular(4),
        ),
        Paint()..color = const Color(0xff356b42),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(27, 36, 13, 18),
          const Radius.circular(4),
        ),
        Paint()..color = const Color(0xff9bd861),
      );
      canvas.restore();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _StreetActionArtPainter oldDelegate) =>
      oldDelegate.kind != kind;
}

enum StreetTab { discover, categories, ranking, shelf, mine }

extension StreetTabPresentation on StreetTab {
  String get label => switch (this) {
    StreetTab.discover => '发现',
    StreetTab.categories => '分类',
    StreetTab.ranking => '排行',
    StreetTab.shelf => '书架',
    StreetTab.mine => '我的',
  };

  IconData get icon => switch (this) {
    StreetTab.discover => Icons.auto_awesome_rounded,
    StreetTab.categories => Icons.grid_view_rounded,
    StreetTab.ranking => Icons.leaderboard_rounded,
    StreetTab.shelf => Icons.bookmark_border_rounded,
    StreetTab.mine => Icons.person_outline_rounded,
  };
}

class BubbleClipper extends CustomClipper<Path> {
  const BubbleClipper({this.radius = 18});
  final double radius;

  @override
  Path getClip(Size size) => Path()
    ..addRRect(
      RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)),
    );

  @override
  bool shouldReclip(covariant BubbleClipper oldClipper) =>
      oldClipper.radius != radius;
}

class StreetMark extends StatelessWidget {
  const StreetMark({super.key, this.size = 34});
  final double size;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String>(
    valueListenable: StreetTheme.mode,
    builder: (context, _, child) => Container(
      width: size,
      height: size,
      decoration: StreetTheme.isLight
          ? BoxDecoration(
              color: StreetColor.reader,
              borderRadius: BorderRadius.circular(size * 0.23),
            )
          : null,
      child: Image.asset(
        'assets/logo-mark.png',
        width: size,
        height: size,
        semanticLabel: '泡泡漫画',
      ),
    ),
  );
}

class StreetSticker extends StatelessWidget {
  const StreetSticker(this.text, {super.key, this.pink = false, this.tilt = 0});
  final String text;
  final bool pink;
  final double tilt;

  @override
  Widget build(BuildContext context) => Transform.rotate(
    angle: tilt,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: pink ? StreetColor.paleGreen : StreetColor.brightAccent,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: StreetColor.reader,
          fontSize: 12,
          fontWeight: FontWeight.w900,
          letterSpacing: 0.6,
        ),
      ),
    ),
  );
}

class StreetPageHead extends StatelessWidget {
  const StreetPageHead({super.key, this.trailing});
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [const StreetMark(), ?trailing],
    ),
  );
}

class StreetSectionHead extends StatelessWidget {
  const StreetSectionHead(
    this.title, {
    super.key,
    required this.number,
    this.trailing,
    this.onTap,
  });
  final String title;
  final String number;
  final String? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String>(
    valueListenable: StreetTheme.mode,
    builder: (context, _, child) => Padding(
      padding: const EdgeInsets.only(top: 25, bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 11,
            height: 11,
            margin: const EdgeInsets.only(right: 9),
            decoration: BoxDecoration(
              color: StreetColor.acid,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: StreetColor.acid.withValues(alpha: 0.22),
                  blurRadius: 8,
                ),
              ],
            ),
          ),
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                color: StreetColor.paper,
                fontSize: 18,
                fontWeight: FontWeight.w900,
                letterSpacing: -0.3,
              ),
            ),
          ),
          if (trailing != null)
            InkWell(
              onTap: onTap,
              child: SizedBox(
                height: 44,
                child: Center(
                  child: Text(
                    '$trailing ↗',
                    style: TextStyle(
                      color: StreetColor.acid,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
            )
          else
            const SizedBox.shrink(),
        ],
      ),
    ),
  );
}

class StreetNavBar extends StatelessWidget {
  const StreetNavBar({
    super.key,
    required this.current,
    required this.onSelect,
  });
  final StreetTab current;
  final ValueChanged<StreetTab> onSelect;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: StreetTheme.isLight ? StreetColor.cream : StreetColor.forest,
      border: Border(top: BorderSide(color: StreetColor.line, width: 1)),
    ),
    child: SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 6, 6, 5),
        child: Row(
          children: StreetTab.values
              .map(
                (tab) => Expanded(
                  child: Semantics(
                    selected: tab == current,
                    button: true,
                    label: tab.label,
                    child: InkWell(
                      onTap: () => onSelect(tab),
                      child: SizedBox(
                        height: 56,
                        child: AnimatedContainer(
                          duration: BubbleMotion.duration(context, 200),
                          curve: BubbleMotion.curve,
                          decoration: BoxDecoration(
                            color: tab == current
                                ? StreetColor.brightAccent
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(18),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              AnimatedSlide(
                                duration: BubbleMotion.duration(context, 200),
                                curve: BubbleMotion.curve,
                                offset: tab == current
                                    ? const Offset(0, -0.09)
                                    : Offset.zero,
                                child: Icon(
                                  tab.icon,
                                  size: 21,
                                  color: tab == current
                                      ? StreetColor.reader
                                      : StreetColor.muted,
                                ),
                              ),
                              SizedBox(height: 2),
                              Text(
                                tab.label,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                  color: tab == current
                                      ? StreetColor.reader
                                      : StreetColor.muted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              )
              .toList(),
        ),
      ),
    ),
  );
}

class StreetDemoCover extends StatelessWidget {
  const StreetDemoCover({
    super.key,
    required this.title,
    this.variant = 0,
    this.height = 190,
  });
  final String title;
  final int variant;
  final double height;

  @override
  Widget build(BuildContext context) {
    const backgrounds = [
      StreetColor.forest,
      StreetColor.paleGreen,
      StreetColor.cream,
    ];
    final background = backgrounds[variant % backgrounds.length];
    final foreground = variant % backgrounds.length == 0
        ? StreetColor.acid
        : StreetColor.reader;
    return ClipPath(
      clipper: const BubbleClipper(radius: 15),
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned.fill(child: ColoredBox(color: background)),
            Positioned(
              right: -40,
              top: 22,
              child: Container(
                width: 145,
                height: 145,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: foreground.withValues(alpha: 0.22),
                    width: 23,
                  ),
                ),
              ),
            ),
            Positioned(
              right: 15,
              bottom: 21,
              child: Container(
                width: 45,
                height: 45,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: foreground.withValues(alpha: 0.18),
                ),
              ),
            ),
            Positioned(
              left: 12,
              top: 12,
              right: 12,
              child: Text(
                title.replaceAll(' ', '\n'),
                style: TextStyle(
                  color: foreground,
                  fontSize: 28,
                  height: 0.95,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -1.8,
                ),
              ),
            ),
            Positioned(
              left: 9,
              bottom: 10,
              child: StreetSticker('演示', pink: true),
            ),
          ],
        ),
      ),
    );
  }
}

class StreetEmptyPanel extends StatelessWidget {
  const StreetEmptyPanel({
    super.key,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
    this.spotlight = false,
  });
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool spotlight;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String>(
    valueListenable: StreetTheme.mode,
    builder: (context, _, child) => Container(
      width: double.infinity,
      padding: const EdgeInsets.all(19),
      decoration: BoxDecoration(
        gradient: spotlight
            ? StreetColor.paperGradient
            : StreetColor.panelGradient,
        borderRadius: BorderRadius.circular(23),
        border: Border.all(
          color: spotlight ? StreetColor.acid : StreetColor.line,
          width: 1.5,
        ),
      ),
      child: Stack(
        children: [
          if (spotlight)
            Positioned(
              right: -15,
              top: -32,
              child: Container(
                width: 142,
                height: 142,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: StreetColor.acid.withValues(alpha: 0.67),
                    width: 25,
                  ),
                ),
              ),
            ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'NO PANELS YET',
                style: TextStyle(
                  color: spotlight ? StreetColor.reader : StreetColor.acid,
                  fontSize: 10,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 2,
                ),
              ),
              SizedBox(height: 9),
              Text(
                title,
                style: TextStyle(
                  color: spotlight ? StreetColor.reader : StreetColor.paper,
                  fontSize: 26,
                  fontWeight: FontWeight.w900,
                  height: 1.1,
                  letterSpacing: -1.2,
                ),
              ),
              SizedBox(height: 8),
              Text(
                message,
                style: TextStyle(
                  color: spotlight
                      ? const Color(0xff31513a)
                      : StreetColor.muted,
                  fontSize: 13,
                  height: 1.5,
                ),
              ),
              if (actionLabel != null) ...[
                SizedBox(height: 15),
                FilledButton(
                  onPressed: onAction,
                  style: FilledButton.styleFrom(
                    backgroundColor: StreetColor.brightAccent,
                    foregroundColor: StreetColor.reader,
                    shape: const StadiumBorder(),
                  ),
                  child: Text(actionLabel!),
                ),
              ],
            ],
          ),
        ],
      ),
    ),
  );
}
