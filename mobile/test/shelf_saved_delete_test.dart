import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/experience.dart';
import 'package:paopao_manga/manga.dart';
import 'package:paopao_manga/street_ui.dart';

void main() {
  for (final width in [320.0, 390.0]) {
    testWidgets('$width dp 收藏卡右上删除先确认，取消与确认均不打开详情', (tester) async {
      StreetTheme.setMode('light');
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        StreetTheme.setMode('dark');
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final books = [
        for (var i = 0; i < 25; i++)
          Comic(id: '$i', title: '收藏作品 $i', sourceId: 'source-a'),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
            child: ExperienceScreen(
              savedBooksForTest: books,
              readerLauncher: (_, _, _, _, _, _, _, _) async => null,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final remove = find.byKey(const Key('shelfRemoveSaved')).first;
      expect(tester.getSize(remove).width, greaterThanOrEqualTo(44));
      await tester.scrollUntilVisible(
        remove,
        260,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(remove);
      await tester.pumpAndSettle();
      expect(find.textContaining('只移除收藏标记'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('收藏作品 0'), findsOneWidget);
      await tester.tap(remove);
      await tester.pumpAndSettle();
      await tester.tap(find.text('移除'));
      await tester.pumpAndSettle();
      expect(find.text('收藏作品 0'), findsNothing);
      expect(find.text('收藏作品 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('25 本收藏加载后移除中段作品保留书架滚动位置', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final books = [
      for (var i = 0; i < 25; i++)
        Comic(id: '$i', title: '收藏作品 $i', sourceId: 'source-a'),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          savedBooksForTest: books,
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('收藏作品 15'),
      500,
      scrollable: find.byType(Scrollable).first,
    );
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first);
    final before = scroll.position.pixels;
    final card = find.byKey(const ValueKey('shelfCard:source-a:15'));
    final delete = find.descendant(
      of: card,
      matching: find.byKey(const Key('shelfRemoveSaved')),
    );
    await tester.tap(delete);
    await tester.pumpAndSettle();
    await tester.tap(find.text('移除'));
    await tester.pumpAndSettle();
    expect(find.text('收藏作品 15'), findsNothing);
    expect(scroll.position.pixels, closeTo(before, 2));
    expect(tester.takeException(), isNull);
  });
}
