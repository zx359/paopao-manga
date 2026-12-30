import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/app_database.dart';
import 'package:paopao_manga/configured_sources.dart';
import 'package:paopao_manga/copy_manga_source.dart';
import 'package:paopao_manga/experience.dart';
import 'package:paopao_manga/manga.dart';

class FakeCategorySource extends CopyMangaWebSource {
  FakeCategorySource({this.hideUnconfirmed = false, this.extraItems = 0})
    : super(
        const SourceConfiguration(
          id: 'copy-test',
          type: ConfiguredSourceType.copyMangaWeb,
          baseUrl: 'https://www.copy20.com',
          displayName: '拷贝漫画',
          enabled: true,
        ),
      );

  int popularCalls = 0;
  int themeCalls = 0;
  final bool hideUnconfirmed;
  final int extraItems;

  @override
  Future<List<Comic>> confirmedReadableComics(
    Iterable<Comic> candidates, {
    void Function(Comic, ComicReadability)? onChecked,
  }) async => hideUnconfirmed ? [] : candidates.toList();

  @override
  Future<SourceCatalogPage> categoryCatalogPage({
    String? cursor,
    int limit = 10,
    SourcePublicationStatus publicationStatus = SourcePublicationStatus.all,
  }) async {
    popularCalls++;
    return SourceCatalogPage([
      const Comic(id: 'hot', title: '热门首册', sourceId: 'copy-test'),
      for (var index = 0; index < extraItems; index++)
        Comic(id: 'extra-$index', title: '更多作品 $index', sourceId: 'copy-test'),
    ], null);
  }

  @override
  Future<SourceCatalogPage> themeCatalogPage(
    String themeSlug, {
    String? cursor,
    int limit = 10,
    SourceCategorySort sort = SourceCategorySort.sourcePopular,
    SourcePublicationStatus publicationStatus = SourcePublicationStatus.all,
  }) async {
    themeCalls++;
    return const SourceCatalogPage([
      Comic(id: 'fantasy', title: '奇幻首册', sourceId: 'copy-test'),
    ], null);
  }
}

class FakeStatusSource extends ZaimanhuaSource {
  FakeStatusSource()
    : super(
        const SourceConfiguration(
          id: 'zai-test',
          type: ConfiguredSourceType.zaimanhua,
          baseUrl: 'https://v4api.zaimanhua.com/app/v1',
          displayName: '再漫画',
          enabled: true,
        ),
      );

  final requested = <SourcePublicationStatus>[];

  @override
  Future<SourceCatalogPage> catalogPage({String? cursor, int limit = 10}) =>
      publicationCatalogPage(cursor: cursor, limit: limit);

  @override
  Future<List<Comic>> confirmedReadableComics(
    Iterable<Comic> candidates, {
    void Function(Comic, ComicReadability)? onChecked,
  }) async => candidates.toList();

  @override
  Future<SourceCatalogPage> publicationCatalogPage({
    String? cursor,
    int limit = 10,
    SourcePublicationStatus publicationStatus = SourcePublicationStatus.all,
  }) async {
    requested.add(publicationStatus);
    return SourceCatalogPage([
      Comic(
        id: publicationStatus.name,
        title: '状态 ${publicationStatus.name}',
        sourceId: id,
      ),
    ], null);
  }
}

class _PendingCategorySource extends FakeCategorySource {
  final pending = Completer<SourceCatalogPage>();

  @override
  Future<SourceCatalogPage> categoryCatalogPage({
    String? cursor,
    int limit = 10,
    SourcePublicationStatus publicationStatus = SourcePublicationStatus.all,
  }) => pending.future;
}

void main() {
  testWidgets('分类待载为双列骨架，完成后退场显示作品', (tester) async {
    final source = _PendingCategorySource();
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          categorySourceForTest: source,
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('categoryResultSkeleton')), findsOneWidget);
    expect(find.byKey(const Key('categoryResult-skeleton-0')), findsOneWidget);
    expect(find.byKey(const Key('categoryResult-skeleton-1')), findsOneWidget);
    source.pending.complete(const SourceCatalogPage([
      Comic(id: 'ready', title: '分类已加载', sourceId: 'copy-test'),
    ], null));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('categoryResultSkeleton')), findsNothing);
    expect(find.text('分类已加载'), findsOneWidget);
  });

  testWidgets('分类下滑后回顶出现，上滑时搜索栏滑出', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          categorySourceForTest: FakeCategorySource(extraItems: 30),
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final page = find.byType(ListView).first;
    await tester.drag(page, const Offset(0, -650));
    await tester.pumpAndSettle();
    await tester.drag(page, const Offset(0, 75));
    await tester.pumpAndSettle();
    final floating = find.byKey(const Key('categoryFloatingSearch'));
    expect(floating, findsOneWidget);
    final top = find.byKey(const Key('categoryBackToTop'));
    expect(top, findsOneWidget);
    await tester.tap(top);
    await tester.pumpAndSettle();
    expect(tester.widget<ListView>(page).controller!.offset, closeTo(0, 2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('再漫画连载和完结筛选请求服务端完整目录', (tester) async {
    final source = FakeStatusSource();
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          categorySourceForTest: source,
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('categoryStatusFilters')), findsOneWidget);
    await tester.tap(find.text('连载中'));
    await tester.pumpAndSettle();
    expect(source.requested.last, SourcePublicationStatus.ongoing);
    expect(find.text('状态 ongoing'), findsOneWidget);
    await tester.tap(find.text('已完结'));
    await tester.pumpAndSettle();
    expect(source.requested.last, SourcePublicationStatus.completed);
    expect(find.text('状态 completed'), findsOneWidget);
  });

  testWidgets('来源热门 → 奇幻 → 全部立即恢复已确认可读首批', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final source = FakeCategorySource();
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          categorySourceForTest: source,
          categoryThemesForTest: const [
            CategoryThemeOption('copy-test', 'fantasy', '拷贝漫画 · 奇幻'),
          ],
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(source.popularCalls, 1);
    expect(find.text('热门首册'), findsOneWidget);
    expect(find.byKey(const Key('categoryStatusFilters')), findsNothing);

    await tester.tap(find.byKey(const Key('categoryThemeChip-拷贝漫画 · 奇幻')));
    await tester.pumpAndSettle();
    expect(source.themeCalls, 1);
    expect(find.text('奇幻首册'), findsOneWidget);

    await tester.tap(find.byKey(const Key('categoryThemeChip-全部')));
    await tester.pumpAndSettle();
    expect(source.popularCalls, 1);
    expect(find.text('热门首册'), findsOneWidget);
    expect(find.text('没有匹配作品。'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('分类来源列表不展示未确认可阅览的作品', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final source = FakeCategorySource(hideUnconfirmed: true);
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          categorySourceForTest: source,
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(source.popularCalls, 1);
    expect(find.text('热门首册'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
