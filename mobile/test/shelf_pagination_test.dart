import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/experience.dart';
import 'package:paopao_manga/manga.dart';
import 'package:paopao_manga/app_database.dart';

void main() {
  testWidgets('重启恢复的在线进度不依赖当前目录首批', (tester) async {
    final restored = <({Comic comic, ReaderPosition position})>[
      (
        comic: const Comic(
          id: 'peppercarrot',
          title: 'Pepper&Carrot',
          sourceId: 'peppercarrot-ja',
        ),
        position: ReaderPosition('ep07', 3, 1, chapterNumber: 7),
      ),
      for (var index = 1; index <= 7; index++)
        (
          comic: Comic(
            id: '$index',
            title: '再漫画续读 $index',
            sourceId: 'preset-zaimanhua',
          ),
          position: ReaderPosition(
            'chapter-$index',
            index,
            index + 1,
            chapterNumber: index,
          ),
        ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          restoredRecentForTest: restored,
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('8 本'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('再漫画续读 7'), 350);
    expect(find.text('再漫画续读 7'), findsOneWidget);
    expect(find.text('第 7 章 · 第 8 页'), findsOneWidget);
  });

  testWidgets('25 本收藏分三批出现，最后一张进详情返回保持位置', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final books = [
      for (var index = 1; index <= 25; index++)
        Comic(
          id: 'shelf-$index',
          title: '书架作品 $index',
          sourceId: 'offline-source',
        ),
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
    expect(find.text('25 本'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('shelfCard:offline-source:shelf-25')),
      findsNothing,
    );
    final last = find.byKey(
      const ValueKey('shelfCard:offline-source:shelf-25'),
      skipOffstage: false,
    );
    for (var attempt = 0; attempt < 12 && last.evaluate().isEmpty; attempt++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -650));
      await tester.pumpAndSettle();
      final more = find.byKey(const Key('shelfLoadMore'));
      if (more.evaluate().isNotEmpty && tester.getTopLeft(more).dy < 844) {
        await tester.tap(more);
        await tester.pumpAndSettle();
      }
    }
    expect(last, findsOneWidget);
    await Scrollable.ensureVisible(tester.element(last), alignment: 0.5);
    await tester.pumpAndSettle();
    final before = tester
        .widget<ListView>(find.byType(ListView).first)
        .controller!
        .offset;
    await tester.tap(
      find.descendant(of: last, matching: find.byKey(const Key('shelfDetail'))),
    );
    await tester.pumpAndSettle();
    expect(find.text('书架作品 25'), findsWidgets);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    final after = tester
        .widget<ListView>(find.byType(ListView).first)
        .controller!
        .offset;
    expect(last, findsOneWidget);
    expect(after, closeTo(before, 3));
  });
}
