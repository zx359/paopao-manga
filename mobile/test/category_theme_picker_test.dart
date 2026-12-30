import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/experience.dart';

void main() {
  testWidgets('43 个题材均可从完整抽屉访问', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final fortyThree = List.generate(
      43,
      (index) => CategoryThemeOption('copy', '$index', '拷贝漫画 · 题材$index'),
    );
    String? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CategoryThemePicker(
            options: fortyThree,
            selected: '全部',
            onSelect: (value) => selected = value,
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('categoryThemeMore')));
    await tester.pumpAndSettle();
    final last = find.byKey(const Key('categoryThemeOption-43'));
    await tester.scrollUntilVisible(
      last,
      300,
      scrollable: find.descendant(
        of: find.byKey(const Key('categoryThemeAllList')),
        matching: find.byType(Scrollable),
      ),
    );
    await Scrollable.ensureVisible(tester.element(last), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(selected, '拷贝漫画 · 题材42');
  });

  final options = List.generate(
    20,
    (index) => CategoryThemeOption('copy', '$index', '拷贝漫画 · 题材$index'),
  );

  for (final width in [320.0, 390.0]) {
    testWidgets('$width dp、1.3 倍字体下题材最多三行并可侧边选取', (tester) async {
      tester.view.physicalSize = Size(width, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      String? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
            child: Scaffold(
              body: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: CategoryThemePicker(
                    options: options,
                    selected: '全部',
                    onSelect: (value) => selected = value,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final picker = find.byKey(const Key('categoryThemeRows'));
      expect(tester.getSize(picker).height, lessThanOrEqualTo(165));
      expect(find.byKey(const Key('categoryThemeMore')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const Key('categoryThemeMore')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('categoryThemeAllList')), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const Key('categoryThemeOption-20')),
        250,
        scrollable: find.descendant(
          of: find.byKey(const Key('categoryThemeAllList')),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.tap(find.byKey(const Key('categoryThemeOption-20')));
      await tester.pumpAndSettle();
      expect(selected, '拷贝漫画 · 题材19');
      expect(tester.takeException(), isNull);
    });

    testWidgets('$width dp 侧弹题材按来源分组并多列换行', (tester) async {
      tester.view.physicalSize = Size(width, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final grouped = [
        ...List.generate(
          12,
          (i) => CategoryThemeOption('copy', '$i', '拷贝漫画 · 题材$i'),
        ),
        ...List.generate(
          12,
          (i) => CategoryThemeOption('zai', '$i', '再漫画 · 分类$i'),
        ),
      ];
      String? chosen;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
            child: Scaffold(
              body: CategoryThemePicker(
                options: grouped,
                selected: '全部',
                onSelect: (value) => chosen = value,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('categoryThemeMore')));
      await tester.pumpAndSettle();
      expect(find.text('拷贝漫画'), findsOneWidget);
      expect(find.text('拷贝漫画 · 题材0'), findsNothing);
      final first = tester.getTopLeft(
        find.byKey(const Key('categoryThemeOption-1')),
      );
      final second = tester.getTopLeft(
        find.byKey(const Key('categoryThemeOption-2')),
      );
      expect(first.dy, second.dy);
      expect(second.dx, greaterThan(first.dx));
      await tester.scrollUntilVisible(
        find.byKey(const Key('categoryThemeOption-24')),
        250,
        scrollable: find.descendant(
          of: find.byKey(const Key('categoryThemeAllList')),
          matching: find.byType(Scrollable),
        ),
      );
      await Scrollable.ensureVisible(
        tester.element(find.byKey(const Key('categoryThemeOption-24'))),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('categoryThemeOption-24')));
      await tester.pumpAndSettle();
      expect(chosen, '再漫画 · 分类11');
      expect(tester.takeException(), isNull);
    });
  }
}
