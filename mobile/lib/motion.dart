import 'package:material_ui/material_ui.dart';

/// Short, quiet motion shared by browsing screens. The Android animation
/// preference is read at build time so an open screen responds immediately.
abstract final class BubbleMotion {
  static bool reduced(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context);

  static Duration duration(BuildContext context, int milliseconds) =>
      reduced(context) ? Duration.zero : Duration(milliseconds: milliseconds);

  static const curve = Curves.easeOutCubic;
}

/// Keeps the hit box fixed while only the card's painted content compresses.
class BubblePressable extends StatefulWidget {
  const BubblePressable({
    super.key,
    required this.child,
    required this.onTap,
    this.semanticLabel,
    this.borderRadius,
    this.pulseColor,
  });

  final Widget child;
  final VoidCallback? onTap;
  final String? semanticLabel;
  final BorderRadius? borderRadius;

  /// Enables the one-shot bubble signature on image action cards.
  final Color? pulseColor;

  @override
  State<BubblePressable> createState() => _BubblePressableState();
}

class _BubblePressableState extends State<BubblePressable>
    with SingleTickerProviderStateMixin {
  bool pressed = false;
  Offset? tapPosition;
  late final AnimationController pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  );

  @override
  void dispose() {
    pulse.dispose();
    super.dispose();
  }

  void _setPressed(bool value) {
    if (value &&
        widget.onTap != null &&
        widget.pulseColor != null &&
        !BubbleMotion.reduced(context)) {
      pulse.forward(from: 0);
    }
    if (pressed != value && mounted) setState(() => pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final reduced = BubbleMotion.reduced(context);
    return InkWell(
      onTap: widget.onTap,
      onTapDown: widget.onTap == null
          ? null
          : (details) => setState(() => tapPosition = details.localPosition),
      onHighlightChanged: (value) => _setPressed(value),
      borderRadius: widget.borderRadius,
      splashColor: Colors.transparent,
      highlightColor: Colors.transparent,
      child: Semantics(
        label: widget.semanticLabel,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            AnimatedScale(
              scale: widget.onTap != null && pressed && !reduced ? 0.985 : 1,
              duration: BubbleMotion.duration(context, pressed ? 95 : 155),
              curve: BubbleMotion.curve,
              child: widget.child,
            ),
            if (widget.pulseColor != null && !reduced)
              Positioned.fill(
                child: IgnorePointer(
                  child: ClipRRect(
                    borderRadius: widget.borderRadius ?? BorderRadius.zero,
                    child: CustomPaint(
                      painter: _BubblePulsePainter(
                        pulse,
                        widget.pulseColor!,
                        tapPosition,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _BubblePulsePainter extends CustomPainter {
  _BubblePulsePainter(this.pulse, this.color, this.tapPosition)
    : super(repaint: pulse);

  final AnimationController pulse;
  final Color color;
  final Offset? tapPosition;

  @override
  void paint(Canvas canvas, Size size) {
    final value = pulse.value;
    if (value <= 0 || value >= 1) return;
    final travel = BubbleMotion.curve.transform(value);
    final origin = Offset(size.width * 0.77, size.height * 0.26);
    final towardTap = (tapPosition ?? origin) - origin;
    final distance = towardTap.distance;
    final shift = distance == 0
        ? Offset.zero
        : Offset(towardTap.dx / distance, towardTap.dy / distance) *
              (3 * travel);
    final center = origin + shift;
    final radius = size.shortestSide * (0.08 + 0.92 * travel);
    canvas.drawCircle(
      center,
      radius,
      Paint()..color = color.withValues(alpha: 0.07 * (1 - value)),
    );
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = color.withValues(alpha: 0.38 * (1 - value))
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
    canvas.drawCircle(
      Offset(center.dx - 23 + 8 * travel, center.dy + radius * 0.23),
      4 + 5 * travel,
      Paint()..color = color.withValues(alpha: 0.22 * (1 - value)),
    );
  }

  @override
  bool shouldRepaint(covariant _BubblePulsePainter oldDelegate) =>
      oldDelegate.pulse != pulse ||
      oldDelegate.color != color ||
      oldDelegate.tapPosition != tapPosition;
}

/// Three small bubbles shown only while a real resource future is pending.
/// The animation stops when the widget leaves the tree or reduced motion is on.
class BubbleLoadingDots extends StatefulWidget {
  const BubbleLoadingDots({super.key, this.color = Colors.white});

  final Color color;

  @override
  State<BubbleLoadingDots> createState() => _BubbleLoadingDotsState();
}

/// Paint only inside a caller-owned, bounded image footprint. Keep this widget
/// mounted only while a real resource request or image decode is pending.
class BubbleSkeleton extends StatefulWidget {
  const BubbleSkeleton({
    super.key,
    this.radius = const BorderRadius.all(Radius.circular(18)),
    this.baseColor = const Color(0xff193a25),
    this.highlightColor = const Color(0xffb8ff3d),
  });

  final BorderRadius radius;
  final Color baseColor;
  final Color highlightColor;

  @override
  State<BubbleSkeleton> createState() => _BubbleSkeletonState();
}

class _BubbleSkeletonState extends State<BubbleSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController sweep = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled =
        !BubbleMotion.reduced(context) && TickerMode.valuesOf(context).enabled;
    if (enabled && !sweep.isAnimating) {
      sweep.repeat();
    } else if (!enabled && sweep.isAnimating) {
      sweep.stop();
    }
  }

  @override
  void dispose() {
    sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: SizedBox.expand(
      child: CustomPaint(
        painter: _BubbleSkeletonPainter(
          sweep,
          widget.radius,
          widget.baseColor,
          widget.highlightColor,
          !BubbleMotion.reduced(context) &&
              TickerMode.valuesOf(context).enabled,
        ),
      ),
    ),
  );
}

class _BubbleSkeletonPainter extends CustomPainter {
  _BubbleSkeletonPainter(
    this.sweep,
    this.radius,
    this.baseColor,
    this.highlightColor,
    this.moving,
  ) : super(repaint: sweep);

  final AnimationController sweep;
  final BorderRadius radius;
  final Color baseColor;
  final Color highlightColor;
  final bool moving;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final bounds = Offset.zero & size;
    final rounded = radius.toRRect(bounds);
    canvas.drawRRect(rounded, Paint()..color = baseColor);
    if (!moving) return;
    canvas.save();
    canvas.clipRRect(rounded);
    final width = size.width * 0.72;
    final left = -width + (size.width + width) * sweep.value;
    final band = Rect.fromLTWH(left, 0, width, size.height);
    canvas.drawRect(
      band,
      Paint()
        ..shader = LinearGradient(
          colors: [
            highlightColor.withValues(alpha: 0),
            highlightColor.withValues(alpha: 0.19),
            highlightColor.withValues(alpha: 0),
          ],
          stops: const [0, 0.5, 1],
        ).createShader(band),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _BubbleSkeletonPainter oldDelegate) =>
      oldDelegate.sweep != sweep ||
      oldDelegate.radius != radius ||
      oldDelegate.baseColor != baseColor ||
      oldDelegate.highlightColor != highlightColor ||
      oldDelegate.moving != moving;
}

/// Drop-in return value for Image.frameBuilder. A decoded frame replaces the
/// pending skeleton. Synchronous cache hits and reduced motion are immediate.
/// Pass the image URL/path (including retry generation) as resourceKey so a
/// recycled list cell cannot briefly display the previous image.
class BubbleImageFrame extends StatelessWidget {
  const BubbleImageFrame({
    super.key,
    required this.resourceKey,
    required this.child,
    required this.frame,
    required this.wasSynchronouslyLoaded,
    required this.placeholder,
    this.milliseconds = 180,
  });

  final Object resourceKey;
  final Widget child;
  final int? frame;
  final bool wasSynchronouslyLoaded;
  final Widget placeholder;
  final int milliseconds;

  @override
  Widget build(BuildContext context) {
    final ready = frame != null;
    // Bypass AnimatedSwitcher entirely for immediate states: a zero duration
    // switch can retain an outgoing skeleton until another frame is pumped.
    if (ready && (wasSynchronouslyLoaded || BubbleMotion.reduced(context))) {
      return KeyedSubtree(key: ValueKey(resourceKey), child: child);
    }
    final duration = BubbleMotion.duration(context, milliseconds);
    return KeyedSubtree(
      key: ValueKey(resourceKey),
      child: AnimatedSwitcher(
        duration: duration,
        reverseDuration: duration,
        // The decoded image owns its height as soon as its first frame exists.
        // A taller outgoing skeleton may paint during the fade, but cannot
        // delay a reader sliver's resize and move its scroll anchor later.
        layoutBuilder: (currentChild, previousChildren) => Stack(
          fit: StackFit.passthrough,
          children: [
            if (previousChildren.isNotEmpty)
              Positioned.fill(child: previousChildren.last),
            ?currentChild,
          ],
        ),
        child: ready
            ? KeyedSubtree(key: const ValueKey('decoded'), child: child)
            : KeyedSubtree(key: const ValueKey('pending'), child: placeholder),
      ),
    );
  }
}

class _BubbleLoadingDotsState extends State<BubbleLoadingDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController progress = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (BubbleMotion.reduced(context)) {
      progress.stop();
    } else if (!progress.isAnimating) {
      progress.repeat();
    }
  }

  @override
  void dispose() {
    progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = BubbleMotion.reduced(context);
    return SizedBox(
      width: 38,
      height: 12,
      child: AnimatedBuilder(
        animation: progress,
        builder: (context, _) => Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: List.generate(3, (index) {
            final phase = (progress.value - index / 3 + 1) % 1;
            final crest = reduced ? 0.5 : 1 - (phase - 0.5).abs() * 2;
            return Opacity(
              opacity: 0.40 + 0.60 * crest,
              child: Transform.scale(
                scale: 0.78 + 0.22 * crest,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: widget.color,
                  ),
                  child: const SizedBox(width: 9, height: 9),
                ),
              ),
            );
          }),
        ),
      ),
    );
  }
}

/// Changes a page's opacity and position without animating its text or cover
/// separately. The caller gives each destination a stable key.
class BubblePageSwap extends StatelessWidget {
  const BubblePageSwap({
    super.key,
    required this.child,
    this.milliseconds = 180,
    this.rise = 6,
  });

  final Widget child;
  final int milliseconds;
  final double rise;

  @override
  Widget build(BuildContext context) {
    final reduced = BubbleMotion.reduced(context);
    return AnimatedSwitcher(
      duration: BubbleMotion.duration(context, milliseconds),
      reverseDuration: BubbleMotion.duration(context, milliseconds),
      // The old page is fully gone before the new page starts to appear.
      // This prevents two sets of titles and labels being readable at once.
      switchInCurve: const Interval(0.5, 1, curve: Curves.easeOutCubic),
      switchOutCurve: const Interval(0.5, 1, curve: Curves.easeInCubic),
      // Rapid tab changes can leave several outgoing children alive. Only the
      // most recent one may paint; older pages must not remain legible.
      layoutBuilder: (currentChild, previousChildren) => Stack(
        alignment: Alignment.center,
        children: [
          if (previousChildren.isNotEmpty) previousChildren.last,
          ?currentChild,
        ],
      ),
      transitionBuilder: (current, animation) {
        if (reduced) return current;
        return FadeTransition(
          opacity: animation,
          child: AnimatedBuilder(
            animation: animation,
            builder: (context, child) => Transform.translate(
              offset: Offset(0, rise * (1 - animation.value)),
              child: child,
            ),
            child: current,
          ),
        );
      },
      child: child,
    );
  }
}
