import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/copy_manga_source.dart';
import 'package:paopao_manga/experience.dart';
import 'package:paopao_manga/manga.dart';
import 'package:paopao_manga/street_ui.dart';

void main() {
  testWidgets('五来源热门筛选保留失败项，DM5 重试不改变原名次', (tester) async {
    String? retried;
    const sourceNames = {
      'copy': '拷贝漫画',
      'zai': '再漫画',
      'guazi': '瓜子漫画',
      'dm5': '动漫屋',
      'domestic': '动漫屋国内版',
    };
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DiscoveryPopularRail(
            rankings: const {
              'copy': [
                CopyPopularItem(
                  comic: Comic(id: 'a', title: '榜首作品', sourceId: 'copy'),
                  rank: 1,
                ),
              ],
              'dm5': [
                CopyPopularItem(
                  comic: Comic(id: 'third', title: '第三名', sourceId: 'dm5'),
                  rank: 3,
                ),
              ],
            },
            sourceIds: sourceNames.keys.toList(),
            sourceNames: sourceNames,
            sourceErrors: const {'domestic': '榜单暂时无法读取'},
            onRetry: (id) => retried = id,
            onOpen: (_) {},
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('popularSourcePicker')));
    await tester.pumpAndSettle();
    for (final name in sourceNames.values) {
      expect(find.text(name).last, findsOneWidget);
    }
    await tester.tap(find.text('动漫屋').last);
    await tester.pumpAndSettle();
    expect(find.text('TOP 3'), findsOneWidget);
    expect(find.text('第三名'), findsOneWidget);
    await tester.tap(find.byKey(const Key('popularSourcePicker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('动漫屋国内版').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('popularSourceState-domestic')), findsOneWidget);
    await tester.tap(find.text('重试此来源'));
    expect(retried, 'domestic');
  });

  test('慢来源返回和同源追加不会移动已显示作品', () {
    const fast = Comic(id: 'fast', title: '先到作品', sourceId: 'source-b');
    const slow = Comic(id: 'slow', title: '后到作品', sourceId: 'source-a');
    const next = Comic(id: 'next', title: '后续作品', sourceId: 'source-b');
    var visible = appendConfirmedOnlineComics([], [fast]);
    visible = appendConfirmedOnlineComics(visible, [slow]);
    visible = appendConfirmedOnlineComics(visible, [next, fast, slow]);
    expect(visible.map((comic) => comic.id), ['fast', 'slow', 'next']);
  });

  test('热门编组按 3+4 分页，末页只保留实际作品', () {
    for (final expected in {1: 1, 3: 1, 4: 2, 7: 2, 8: 3, 10: 3}.entries) {
      expect(popularGroupCount(expected.key), expected.value);
    }
    final ten = List.generate(
      10,
      (index) => CopyPopularItem(
        comic: Comic(
          id: '${index + 1}',
          title: '作品 ${index + 1}',
          sourceId: 'copy',
        ),
        rank: index + 1,
      ),
    );
    expect(popularGroupItems(ten, 0).map((item) => item.rank), [1, 2, 3]);
    expect(popularGroupItems(ten, 1).map((item) => item.rank), [4, 5, 6, 7]);
    expect(popularGroupItems(ten, 2).map((item) => item.rank), [8, 9, 10]);
  });

  testWidgets('热门区按来源榜单顺序横滑并显示来源切换', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final first = List.generate(
      5,
      (index) => CopyPopularItem(
        comic: Comic(
          id: '${index + 1}',
          title: '漫画 ${index + 1}',
          sourceId: 'copy-a',
        ),
        rank: index + 1,
      ),
    );
    const second = [
      CopyPopularItem(
        comic: Comic(id: 'b1', title: '另一来源', sourceId: 'copy-b'),
        rank: 1,
      ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DiscoveryPopularRail(
            rankings: {'copy-a': first, 'copy-b': second},
            sourceNames: const {'copy-a': '来源甲', 'copy-b': '来源乙'},
            onOpen: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('TOP 1'), findsOneWidget);
    expect(find.text('漫画 1'), findsOneWidget);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(
      tester.widget<ComicCover>(find.byType(ComicCover).first).fit,
      BoxFit.cover,
    );
    await tester.drag(
      find.byKey(const Key('popularRail')),
      const Offset(-330, 0),
    );
    await tester.pumpAndSettle();
    expect(find.text('TOP 4'), findsOneWidget);
    expect(find.text('2 / 2'), findsOneWidget);
    await tester.tap(find.byKey(const Key('popularSourcePicker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('来源乙').last);
    await tester.pumpAndSettle();
    expect(find.text('另一来源'), findsOneWidget);
    expect(find.text('1 / 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320dp 与 1.3 倍字体下首组一大两小，后续 2×2', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final items = List.generate(
      10,
      (index) => CopyPopularItem(
        comic: Comic(
          id: '${index + 1}',
          title: '作品 ${index + 1}',
          sourceId: 'copy',
        ),
        rank: index + 1,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: Scaffold(
            body: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: DiscoveryPopularRail(
                rankings: {'copy': items},
                sourceNames: const {'copy': '拷贝漫画'},
                onOpen: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('1 / 3'), findsOneWidget);
    expect(
      tester.widget<ComicCover>(find.byType(ComicCover).first).fit,
      BoxFit.cover,
    );
    final firstRect = tester.getRect(find.text('TOP 1'));
    final secondRect = tester.getRect(find.text('TOP 2'));
    final thirdRect = tester.getRect(find.text('TOP 3'));
    expect(secondRect.left, greaterThan(firstRect.right));
    expect(thirdRect.top, greaterThan(secondRect.bottom));
    await tester.drag(
      find.byKey(const Key('popularRail')),
      const Offset(-240, 0),
    );
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);
    final secondGroup = find.byKey(const Key('popularGroup-copy-1'));
    expect(
      find.descendant(of: secondGroup, matching: find.text('TOP 4')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: secondGroup, matching: find.text('TOP 7')),
      findsOneWidget,
    );
    final fourth = tester.getRect(find.text('TOP 4'));
    final fifth = tester.getRect(find.text('TOP 5'));
    final sixth = tester.getRect(find.text('TOP 6'));
    expect(fourth.top, closeTo(fifth.top, 2));
    expect(sixth.top, greaterThan(fourth.bottom));
    await tester.drag(
      find.byKey(const Key('popularRail')),
      const Offset(-240, 0),
    );
    await tester.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);
    final lastGroup = find.byKey(const Key('popularGroup-copy-2'));
    expect(
      find.descendant(of: lastGroup, matching: find.text('TOP 8')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: lastGroup, matching: find.text('TOP 10')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('320dp 1.3 倍字体下可切换长名称来源且页码重置', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    const first = [
      CopyPopularItem(
        comic: Comic(id: 'a1', title: '第一来源作品', sourceId: 'a'),
        rank: 1,
      ),
      CopyPopularItem(
        comic: Comic(id: 'a2', title: '第一来源第二本', sourceId: 'a'),
        rank: 2,
      ),
      CopyPopularItem(
        comic: Comic(id: 'a3', title: '第一来源第三本', sourceId: 'a'),
        rank: 3,
      ),
      CopyPopularItem(
        comic: Comic(id: 'a4', title: '第一来源第四本', sourceId: 'a'),
        rank: 4,
      ),
    ];
    const second = [
      CopyPopularItem(
        comic: Comic(id: 'b1', title: '第二来源作品', sourceId: 'b'),
        rank: 1,
      ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: Scaffold(
            body: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: DiscoveryPopularRail(
                rankings: const {'a': first, 'b': second},
                sourceNames: const {'a': '很长的第一来源名称', 'b': '很长的第二来源名称'},
                onOpen: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.drag(
      find.byKey(const Key('popularRail')),
      const Offset(-240, 0),
    );
    await tester.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);
    await tester.tap(find.byKey(const Key('popularSourcePicker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('很长的第二来源名称').last);
    await tester.pumpAndSettle();
    expect(find.text('1 / 1'), findsOneWidget);
    expect(find.byKey(const ValueKey('popularSource-b')), findsOneWidget);
    expect(find.text('第二来源作品'), findsOneWidget);
    expect(find.text('第一来源第四本'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('390dp 第二组为四张 2×2，末组只有三张', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final items = List.generate(
      10,
      (index) => CopyPopularItem(
        comic: Comic(
          id: '${index + 1}',
          title: '作品 ${index + 1}',
          sourceId: 'copy',
        ),
        rank: index + 1,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: DiscoveryPopularRail(
              rankings: {'copy': items},
              sourceNames: const {'copy': '拷贝漫画'},
              onOpen: (_) {},
            ),
          ),
        ),
      ),
    );
    expect(find.text('1 / 3'), findsOneWidget);
    await tester.drag(
      find.byKey(const Key('popularRail')),
      const Offset(-340, 0),
    );
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);
    final rects = [
      for (var rank = 4; rank <= 7; rank++)
        tester.getRect(find.text('TOP $rank')),
    ];
    expect(rects[0].top, closeTo(rects[1].top, 2));
    expect(rects[2].top, closeTo(rects[3].top, 2));
    expect(rects[2].top, greaterThan(rects[0].bottom));
    expect(rects[1].left, greaterThan(rects[0].right));
    await tester.drag(
      find.byKey(const Key('popularRail')),
      const Offset(-340, 0),
    );
    await tester.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);
    final last = find.byKey(const Key('popularGroup-copy-2'));
    expect(
      find.descendant(of: last, matching: find.text('TOP 10')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: last, matching: find.text('TOP 11')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('390dp 1.3 倍字体下深浅主题四卡组保持可读', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      StreetTheme.setMode('dark');
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final items = List.generate(
      10,
      (index) => CopyPopularItem(
        comic: Comic(
          id: '${index + 1}',
          title: '作品 ${index + 1}',
          sourceId: 'copy',
        ),
        rank: index + 1,
        author: '作者 ${index + 1}',
      ),
    );
    for (final mode in ['dark', 'light']) {
      StreetTheme.setMode(mode);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
            child: Scaffold(
              body: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: DiscoveryPopularRail(
                  key: ValueKey(mode),
                  rankings: {'copy': items},
                  sourceNames: const {'copy': '拷贝漫画'},
                  onOpen: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.drag(
        find.byKey(const Key('popularRail')),
        const Offset(-340, 0),
      );
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);
      expect(find.text('作者 4'), findsOneWidget);
      expect(find.text('作者 7'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });
}
