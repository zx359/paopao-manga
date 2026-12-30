import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/app_database.dart';
import 'package:paopao_manga/configured_sources.dart';
import 'package:paopao_manga/dm5_source.dart';
import 'package:paopao_manga/experience.dart';
import 'package:paopao_manga/manga.dart';

class _Dm5UiSource extends Dm5Source {
  _Dm5UiSource({bool domestic = false})
    : super(
        SourceConfiguration(
          id: domestic ? 'preset-dm5-domestic' : 'preset-dm5',
          type: domestic
              ? ConfiguredSourceType.dm5Domestic
              : ConfiguredSourceType.dm5,
          baseUrl: 'https://www.dm5.com',
          displayName: '动漫屋',
          enabled: true,
        ),
      );

  @override
  Future<SourceCatalogPage> catalogPage({
    String? cursor,
    int limit = 10,
  }) async => SourceCatalogPage([
    Comic(
      id: 'book',
      title: configuration.type == ConfiguredSourceType.dm5Domestic
          ? '国漫作品'
          : '日韩作品',
      sourceId: id,
    ),
  ], null);

  @override
  Future<List<Comic>> confirmedReadableComics(
    Iterable<Comic> candidates, {
    void Function(Comic comic, ComicReadability status)? onChecked,
  }) async => candidates.toList();
}

void main() {
  testWidgets('DM5 来源页显示固定地址、启用状态和实际读图范围', (tester) async {
    final source = _Dm5UiSource();
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          categorySourceForTest: source,
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('我的').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('内容源管理'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('动漫屋日漫周榜 · https://www.dm5.com'),
      findsOneWidget,
    );
    expect(find.text('已启用'), findsOneWidget);
    expect(find.text('日韩漫画目录 / 日漫周榜；可阅读作品以逐章读图结果为准'), findsOneWidget);
    expect(find.byKey(const Key('sourceTest-preset-dm5')), findsOneWidget);
    expect(find.byKey(const Key('sourceToggle-preset-dm5')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('DM5 国漫榜在分类页显示国漫筛选', (tester) async {
    final source = _Dm5UiSource(domestic: true);
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          categorySourceForTest: source,
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('分类').last);
    await tester.pumpAndSettle();
    expect(find.text('国漫'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('DM5 分类切换国漫与日韩漫画时更新作品列表', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          categorySourcesForTest: [
            _Dm5UiSource(domestic: true),
            _Dm5UiSource(),
          ],
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('国漫作品'), findsOneWidget);
    await tester.tap(find.text('日韩漫画'));
    await tester.pumpAndSettle();
    expect(find.text('日韩作品'), findsOneWidget);
    expect(find.text('国漫作品'), findsNothing);
    await tester.tap(find.text('国漫'));
    await tester.pumpAndSettle();
    expect(find.text('国漫作品'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
