import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/app_database.dart';
import 'package:paopao_manga/configured_sources.dart';
import 'package:paopao_manga/experience.dart';
import 'package:paopao_manga/manga.dart';

class _RankSource extends ConfiguredOnlineSource {
  _RankSource(String id, this.count, {this.unreadableBefore = 0})
    : super(
        SourceConfiguration(
          id: id,
          type: ConfiguredSourceType.dm5,
          baseUrl: 'https://www.dm5.com',
          displayName: id,
          enabled: true,
        ),
      );

  final int count;
  final int unreadableBefore;
  final List<String?> cursors = [];
  bool failNext = false;

  @override
  Future<SourceRankPage> rankPage({String? cursor, int limit = 10}) async {
    cursors.add(cursor);
    if (failNext) {
      failNext = false;
      throw const SourceApiException('暂时失败');
    }
    final start = cursor == null ? 0 : int.parse(cursor);
    final end = (start + limit).clamp(0, count);
    return SourceRankPage([
      for (var i = start; i < end; i++)
        SourceRankedComic(
          Comic(id: '$i', title: '$id 作品 ${i + 1}', sourceId: id),
          i + 1,
          null,
        ),
    ], end < count ? '$end' : null);
  }

  @override
  Future<List<Comic>> confirmedReadableComics(
    Iterable<Comic> candidates, {
    void Function(Comic comic, ComicReadability status)? onChecked,
  }) async => candidates
      .where((comic) => int.parse(comic.id) >= unreadableBefore)
      .toList();

  @override
  Future<SourceCatalogPage> catalogPage({
    String? cursor,
    int limit = 10,
  }) async => const SourceCatalogPage([], null);

  @override
  Future<List<Comic>> comics() async => const [];

  @override
  Future<Comic> detail(Comic comic) async => comic;

  @override
  Future<List<Chapter>> chapters(Comic comic) async => const [];

  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) async => const [];

  @override
  Future<ComicPage> refreshPage(
    Comic comic,
    Chapter chapter,
    int pageIndex,
  ) async => const ComicPage('https://example.org/page.jpg');
}

void main() {
  testWidgets('首页热门下拉保留加载失败来源且只重试所选来源', (tester) async {
    String? retried;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DiscoveryPopularRail(
            rankings: const {},
            sourceIds: const ['甲源', '瓜子'],
            sourceNames: const {'甲源': '甲源', '瓜子': '瓜子漫画'},
            loadingSourceIds: const {'甲源'},
            sourceErrors: const {'瓜子': '榜单暂时无法读取'},
            onRetry: (id) => retried = id,
            onOpen: (_) {},
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('popularSourcePicker')), findsOneWidget);
    await tester.tap(find.byKey(const Key('popularSourcePicker')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('瓜子漫画').last);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('popularSourceState-瓜子')), findsOneWidget);
    await tester.tap(find.text('重试此来源'));
    expect(retried, '瓜子');
  });

  testWidgets('不可读名次留空，下一批仍保留来源原排名', (tester) async {
    final source = _RankSource('甲源', 12, unreadableBefore: 2);
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          rankingSourcesForTest: [source],
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('rankingPodium-3')), findsOneWidget);
    expect(find.byKey(const Key('rankingRow-1')), findsNothing);
    expect(find.byKey(const Key('rankingRow-2')), findsNothing);
    expect(find.text('甲源 作品 3'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('rankingMissing-甲源-1')),
        matching: find.byType(TextButton),
      ),
      findsNothing,
    );
    await tester.scrollUntilVisible(
      find.byKey(const Key('rankingLoadMore-甲源')),
      350,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.byKey(const Key('rankingLoadMore-甲源')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('rankingLoadMore-甲源')));
    await tester.pumpAndSettle();
    expect(source.cursors, [null, '10']);
    expect(find.byKey(const Key('rankingRow-11')), findsOneWidget);
    expect(find.byKey(const Key('rankingRow-12')), findsOneWidget);
  });

  testWidgets('排行按来源独立十条分页，失败后重试原游标', (tester) async {
    final a = _RankSource('甲源', 25);
    final b = _RankSource('乙源', 12);
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          rankingSourcesForTest: [a, b],
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(a.cursors, [null]);
    expect(b.cursors, isEmpty);
    expect(find.byKey(const Key('rankingRow-10')), findsOneWidget);
    a.failNext = true;
    await tester.scrollUntilVisible(
      find.byKey(const Key('rankingLoadMore-甲源')),
      350,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.byKey(const Key('rankingLoadMore-甲源')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('rankingLoadMore-甲源')));
    await tester.pumpAndSettle();
    expect(a.cursors.last, '10');
    expect(a.failNext, isFalse);
    await tester.scrollUntilVisible(
      find.byKey(const Key('rankingRetry-甲源')),
      350,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const Key('rankingRetry-甲源')));
    await tester.pumpAndSettle();
    expect(a.cursors.last, '10');
    expect(find.byKey(const Key('rankingRow-20')), findsOneWidget);
    tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .jumpTo(0);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('rankingSourcePicker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('乙源').last);
    await tester.pumpAndSettle();
    expect(b.cursors, [null]);
    expect(find.text('乙源 作品 1'), findsOneWidget);
    expect(find.text('甲源 作品 1'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首批无可读作品时可手动继续查找下一批', (tester) async {
    final source = _RankSource('甲源', 11, unreadableBefore: 10);
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          rankingSourcesForTest: [source],
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(source.cursors, [null]);
    await tester.tap(find.text('继续查找下一批'));
    await tester.pumpAndSettle();
    expect(source.cursors, [null, '10']);
    expect(find.text('甲源 作品 11'), findsOneWidget);
    expect(find.text('已经到底'), findsOneWidget);
  });

  testWidgets('首批部分名次不可读时保留名次并显示占位', (tester) async {
    final source = _RankSource('甲源', 3, unreadableBefore: 1);
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          rankingSourcesForTest: [source],
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('rankingMissing-甲源-1')), findsOneWidget);
    expect(find.text('甲源 作品 1'), findsNothing);
    expect(find.text('甲源 作品 2'), findsOneWidget);
    expect(find.text('甲源 作品 3'), findsOneWidget);
  });

  testWidgets('首批失败保留起点，空态可重试同一批', (tester) async {
    final source = _RankSource('甲源', 2)..failNext = true;
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          rankingSourcesForTest: [source],
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(source.cursors, [null]);
    await tester.tap(find.text('重试本批'));
    await tester.pumpAndSettle();
    expect(source.cursors, [null, null]);
    expect(find.text('甲源 作品 1'), findsOneWidget);
  });

  testWidgets('榜单触底按10条追加至第50名后停止', (tester) async {
    final source = _RankSource('甲源', 53);
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          rankingSourcesForTest: [source],
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (var page = 2; page <= 5; page++) {
      await tester.scrollUntilVisible(
        find.byKey(const Key('rankingLoadMore-甲源')),
        500,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.byKey(const Key('rankingLoadMore-甲源')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('rankingLoadMore-甲源')));
      await tester.pumpAndSettle();
      expect(source.cursors.last, '${(page - 1) * 10}');
    }
    expect(source.cursors, [null, '10', '20', '30', '40']);
    expect(find.byKey(const Key('rankingRow-50')), findsOneWidget);
    expect(find.byKey(const Key('rankingLoadMore-甲源')), findsNothing);
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first);
    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(source.cursors.length, 5);
  });
}
