import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/experience.dart';
import 'package:paopao_manga/manga.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('发现页返回详情保留滚动位置，并可一键回顶', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final items = List.generate(
      10,
      (index) => DiscoveryFeedItem(
        Comic(id: '$index', title: '作品 $index', sourceId: 'local-zip'),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          discoveryPageLoader: (_, _) async => DiscoveryFeedBatch(items, null),
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final scroll = tester
        .widget<CustomScrollView>(find.byKey(const Key('discoveryScroll')))
        .controller!;
    await tester.drag(
      find.byKey(const Key('discoveryScroll')),
      const Offset(0, -720),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('作品 4'),
      300,
      scrollable: find
          .descendant(
            of: find.byKey(const Key('discoveryScroll')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await Scrollable.ensureVisible(
      tester.element(find.text('作品 4').first),
      alignment: 0.2,
    );
    await tester.pumpAndSettle();
    final before = scroll.offset;
    expect(before, greaterThan(520));
    expect(find.byKey(const Key('discoveryBackToTop')), findsOneWidget);
    await tester.tap(find.text('作品 4').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回').first);
    await tester.pumpAndSettle();
    expect(scroll.offset, closeTo(before, 2));
    await tester.drag(
      find.byKey(const Key('discoveryScroll')),
      const Offset(0, 90),
    );
    await tester.pumpAndSettle();
    final searchPointer = find
        .ancestor(
          of: find.byKey(const Key('discoveryFloatingSearch')),
          matching: find.byType(IgnorePointer),
        )
        .first;
    expect(tester.widget<IgnorePointer>(searchPointer).ignoring, isFalse);
    await tester.drag(
      find.byKey(const Key('discoveryScroll')),
      const Offset(0, -90),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<IgnorePointer>(searchPointer).ignoring, isTrue);
    await tester.tap(find.byKey(const Key('discoveryBackToTop')));
    await tester.pumpAndSettle();
    expect(scroll.offset, closeTo(0, 2));
  });

  testWidgets('减少动画时回顶直接跳转且无滚动动画断言', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final items = List.generate(
      10,
      (index) => DiscoveryFeedItem(
        Comic(id: '$index', title: '作品 $index', sourceId: 'local-zip'),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: ExperienceScreen(
            discoveryPageLoader: (_, _) async =>
                DiscoveryFeedBatch(items, null),
            readerLauncher: (_, _, _, _, _, _, _, _) async => null,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final scroll = tester
        .widget<CustomScrollView>(find.byKey(const Key('discoveryScroll')))
        .controller!;
    await tester.drag(
      find.byKey(const Key('discoveryScroll')),
      const Offset(0, -720),
    );
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(520));
    await tester.tap(find.byKey(const Key('discoveryBackToTop')));
    await tester.pump();
    expect(scroll.offset, 0);
    expect(tester.takeException(), isNull);
  });
}
