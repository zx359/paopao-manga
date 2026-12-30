import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/motion.dart';

void main() {
  testWidgets('real action cards fill both halves of the home row', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              Expanded(
                child: BubblePressable(
                  onTap: () => taps++,
                  pulseColor: Colors.green,
                  child: Container(
                    key: const Key('left'),
                    height: 130,
                    color: Colors.green,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: BubblePressable(
                  onTap: () => taps++,
                  pulseColor: Colors.green,
                  child: Container(
                    key: const Key('right'),
                    height: 130,
                    color: Colors.green,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    expect(tester.getSize(find.byKey(const Key('left'))).width, 176);
    expect(tester.getSize(find.byKey(const Key('right'))).width, 176);
    await tester.tapAt(const Offset(170, 65));
    await tester.pumpAndSettle();
    expect(taps, 1);
  });

  testWidgets('page swap never shows two readable pages together', (
    tester,
  ) async {
    Widget page(String label) => MaterialApp(
      home: Scaffold(
        body: BubblePageSwap(
          milliseconds: 200,
          rise: 0,
          child: SizedBox(
            key: ValueKey(label),
            child: Text(label, textDirection: TextDirection.ltr),
          ),
        ),
      ),
    );

    double opacity(String label) {
      final fade = find.ancestor(
        of: find.text(label),
        matching: find.byType(FadeTransition),
      );
      return tester.widget<FadeTransition>(fade.first).opacity.value;
    }

    await tester.pumpWidget(page('旧页'));
    await tester.pumpWidget(page('新页'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(opacity('旧页'), greaterThan(0));
    expect(opacity('新页'), 0);
    await tester.pump(const Duration(milliseconds: 100));
    expect(opacity('旧页'), 0);
    expect(opacity('新页'), greaterThan(0));
  });

  testWidgets('reduce motion removes page duration and card feedback', (
    tester,
  ) async {
    Widget reduced(String label) => MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: Scaffold(
          body: Column(
            children: [
              BubblePageSwap(child: Text(label, key: ValueKey(label))),
              BubblePressable(
                onTap: () {},
                pulseColor: Colors.green,
                child: const SizedBox(
                  key: Key('card'),
                  width: 180,
                  height: 130,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    await tester.pumpWidget(reduced('旧页'));
    await tester.pumpWidget(reduced('新页'));
    expect(
      tester.widget<AnimatedSwitcher>(find.byType(AnimatedSwitcher)).duration,
      Duration.zero,
    );
    expect(find.text('旧页'), findsNothing);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('card'))),
    );
    await tester.pump(const Duration(milliseconds: 30));
    expect(tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale, 1);
    expect(
      find.descendant(
        of: find.byType(BubblePressable),
        matching: find.byType(CustomPaint),
      ),
      findsNothing,
    );
    await gesture.up();
  });

  testWidgets('resource dots move only while motion is allowed', (
    tester,
  ) async {
    Widget dots(bool reduced) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: const Scaffold(body: BubbleLoadingDots()),
      ),
    );
    double firstOpacity() =>
        tester.widgetList<Opacity>(find.byType(Opacity)).first.opacity;

    await tester.pumpWidget(dots(false));
    final initial = firstOpacity();
    await tester.pump(const Duration(milliseconds: 150));
    expect(firstOpacity(), isNot(initial));

    await tester.pumpWidget(dots(true));
    final staticOpacity = firstOpacity();
    await tester.pump(const Duration(milliseconds: 300));
    expect(firstOpacity(), staticOpacity);
  });

  testWidgets('rapid page changes keep at most one readable motion page', (
    tester,
  ) async {
    Widget page(int index) => MaterialApp(
      home: Scaffold(
        body: BubblePageSwap(
          milliseconds: 180,
          rise: 0,
          child: Text('page $index', key: ValueKey(index)),
        ),
      ),
    );

    await tester.pumpWidget(page(0));
    for (var index = 1; index <= 10; index++) {
      await tester.pumpWidget(page(index));
      await tester.pump(const Duration(milliseconds: 10));
    }
    final fades = find.descendant(
      of: find.byType(BubblePageSwap),
      matching: find.byType(FadeTransition, skipOffstage: false),
    );
    expect(fades.evaluate().length, lessThanOrEqualTo(2));
    final readable = tester
        .widgetList<FadeTransition>(fades)
        .where((fade) => fade.opacity.value > 0.05)
        .length;
    expect(readable, lessThanOrEqualTo(1));
  });

  testWidgets(
    'decoded image fades in after pending frame without changing box',
    (tester) async {
      Widget frame(
        int? frame, {
        bool cached = false,
        Object resource = 'cover-a',
      }) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 120,
              height: 90,
              child: BubbleImageFrame(
                resourceKey: resource,
                frame: frame,
                wasSynchronouslyLoaded: cached,
                placeholder: const BubbleSkeleton(key: Key('skeleton')),
                child: const ColoredBox(
                  key: Key('decoded-image'),
                  color: Colors.green,
                ),
              ),
            ),
          ),
        ),
      );

      await tester.pumpWidget(frame(null));
      expect(find.byKey(const Key('skeleton')), findsOneWidget);
      expect(
        tester.getSize(find.byType(BubbleImageFrame)),
        const Size(120, 90),
      );
      await tester.pumpWidget(frame(0));
      await tester.pump(const Duration(milliseconds: 90));
      final fades = find.descendant(
        of: find.byType(BubbleImageFrame),
        matching: find.byType(FadeTransition),
      );
      expect(
        tester
            .widgetList<FadeTransition>(fades)
            .any((fade) => fade.opacity.value > 0 && fade.opacity.value < 1),
        isTrue,
      );
      expect(
        tester.getSize(find.byType(BubbleImageFrame)),
        const Size(120, 90),
      );
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byKey(const Key('skeleton')), findsNothing);
      expect(find.byKey(const Key('decoded-image')), findsOneWidget);
    },
  );

  testWidgets('short decoded image sets height before skeleton fade ends', (
    tester,
  ) async {
    Widget frame(int? frame) => MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 120,
            child: BubbleImageFrame(
              resourceKey: 'short-page',
              frame: frame,
              wasSynchronouslyLoaded: false,
              placeholder: const SizedBox(height: 120, child: BubbleSkeleton()),
              child: const SizedBox(
                height: 60,
                child: ColoredBox(color: Colors.green),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.pumpWidget(frame(null));
    expect(tester.getSize(find.byType(BubbleImageFrame)).height, 120);
    await tester.pumpWidget(frame(0));
    expect(tester.getSize(find.byType(BubbleImageFrame)).height, 60);
    await tester.pump(const Duration(milliseconds: 90));
    expect(tester.getSize(find.byType(BubbleImageFrame)).height, 60);
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.getSize(find.byType(BubbleImageFrame)).height, 60);
  });

  testWidgets(
    'cache and reduced motion reveal immediately; reuse drops old image',
    (tester) async {
      Widget frame(
        Object resource,
        int? frame, {
        bool cached = false,
        bool reduced = false,
      }) => MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: Scaffold(
            body: SizedBox(
              width: 100,
              height: 80,
              child: BubbleImageFrame(
                resourceKey: resource,
                frame: frame,
                wasSynchronouslyLoaded: cached,
                placeholder: const BubbleSkeleton(key: Key('waiting')),
                child: Text('image $resource'),
              ),
            ),
          ),
        ),
      );

      await tester.pumpWidget(frame('a', null));
      await tester.pumpWidget(frame('a', 0, cached: true));
      expect(find.text('image a'), findsOneWidget);
      expect(find.byKey(const Key('waiting')), findsNothing);
      await tester.pumpWidget(frame('b', null));
      expect(find.text('image a'), findsNothing);
      expect(find.byKey(const Key('waiting')), findsOneWidget);
      await tester.pumpWidget(frame('b', 0, reduced: true));
      expect(find.text('image b'), findsOneWidget);
      expect(find.byKey(const Key('waiting')), findsNothing);
    },
  );

  testWidgets(
    'skeleton stops painting when reduced motion or route ticker is off',
    (tester) async {
      Widget skeleton({required bool reduced, required bool active}) =>
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: reduced),
              child: TickerMode(
                enabled: active,
                child: const Scaffold(
                  body: SizedBox(
                    width: 120,
                    height: 80,
                    child: BubbleSkeleton(),
                  ),
                ),
              ),
            ),
          );

      await tester.pumpWidget(skeleton(reduced: false, active: true));
      await tester.pumpWidget(skeleton(reduced: true, active: true));
      await tester.pump(const Duration(milliseconds: 1500));
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.pumpWidget(skeleton(reduced: false, active: false));
      await tester.pump(const Duration(milliseconds: 1500));
      expect(tester.binding.hasScheduledFrame, isFalse);
    },
  );
}
