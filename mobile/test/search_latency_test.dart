import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/app_database.dart';
import 'package:paopao_manga/configured_sources.dart';
import 'package:paopao_manga/experience.dart';
import 'package:paopao_manga/guazi_source.dart';
import 'package:paopao_manga/manga.dart';

class _FastSearchSource extends ZaimanhuaSource {
  _FastSearchSource(String id, {this.response})
    : super(
        SourceConfiguration(
          id: id,
          type: ConfiguredSourceType.zaimanhua,
          baseUrl: 'https://v4api.zaimanhua.com/app/v1',
          displayName: id == 'slow' ? '慢源' : '快源',
          enabled: true,
        ),
      );

  final queries = <String>[];
  final Future<SourceCatalogPage> Function(String)? response;

  @override
  Future<SourceCatalogPage> searchPage(
    String query, {
    String? cursor,
    int limit = 10,
  }) async {
    queries.add(query);
    if (response != null) return response!(query);
    return SourceCatalogPage([
      Comic(id: query, title: '$query 的作品', sourceId: id),
    ], null);
  }

  @override
  Future<List<Comic>> confirmedReadableComics(
    Iterable<Comic> candidates, {
    void Function(Comic comic, ComicReadability status)? onChecked,
  }) async {
    final result = candidates.toList();
    for (final comic in result) {
      onChecked?.call(comic, ComicReadability.readable);
    }
    return result;
  }
}

class _GuaziSearchSource extends GuaziSource {
  _GuaziSearchSource()
    : super(
        const SourceConfiguration(
          id: 'guazi',
          type: ConfiguredSourceType.guazi,
          baseUrl: 'https://www.guazimanhua.com',
          displayName: '瓜子漫画',
          enabled: true,
        ),
      );

  final queries = <String>[];

  @override
  Future<SourceCatalogPage> searchPage(
    String query, {
    String? cursor,
    int limit = 10,
  }) async {
    queries.add(query);
    return SourceCatalogPage([
      Comic(id: 'guazi-$query', title: '$query 瓜子作品', sourceId: id),
    ], null);
  }

  @override
  Future<List<Comic>> confirmedReadableComics(
    Iterable<Comic> candidates, {
    void Function(Comic comic, ComicReadability status)? onChecked,
  }) async => candidates.toList();
}

void main() {
  testWidgets('搜索待载显示骨架，成功后退场显示结果', (tester) async {
    final pending = Completer<SourceCatalogPage>();
    final source = _FastSearchSource('fast', response: (_) => pending.future);
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          searchSourcesForTest: [source],
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.search_rounded).first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'jojo');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(find.byKey(const Key('searchResultSkeleton')), findsOneWidget);
    pending.complete(const SourceCatalogPage([
      Comic(id: 'result', title: 'jojo 作品', sourceId: 'fast'),
    ], null));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('searchResultSkeleton')), findsNothing);
    expect(find.text('jojo 作品'), findsOneWidget);
  });

  testWidgets('搜索未完成显示结果骨架，完成后退出骨架', (tester) async {
    final pending = Completer<SourceCatalogPage>();
    final source = _FastSearchSource('fast', response: (_) => pending.future);
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          searchSourcesForTest: [source],
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.search_rounded).first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '泡泡');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(find.byKey(const Key('searchResultSkeleton')), findsOneWidget);
    pending.complete(const SourceCatalogPage([], null));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('searchResultSkeleton')), findsNothing);
  });

  testWidgets('切换瓜子来源后沿用关键词并显示该来源结果', (tester) async {
    final zai = _FastSearchSource('fast');
    final guazi = _GuaziSearchSource();
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          searchSourcesForTest: [zai, guazi],
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.search_rounded).first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'jojo');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    await tester.tap(find.text('瓜子漫画').first);
    await tester.pumpAndSettle();
    expect(guazi.queries, ['jojo', 'jojo']);
    expect(find.text('jojo 瓜子作品'), findsOneWidget);
    expect(find.text('jojo 的作品'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('提交搜索即请求在线源，不等待本机历史写入', (tester) async {
    final history = Completer<void>();
    final source = _FastSearchSource('fast');
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          searchSourcesForTest: [source],
          searchHistorySaverForTest: (_) => history.future,
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.search_rounded).first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '泡泡');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(history.isCompleted, isFalse);
    expect(source.queries, ['泡泡']);
    expect(find.text('泡泡 的作品'), findsOneWidget);
    history.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('快来源先显示，旧关键词慢结果不覆盖新关键词', (tester) async {
    final slowOld = Completer<SourceCatalogPage>();
    final fast = _FastSearchSource('fast');
    final slow = _FastSearchSource(
      'slow',
      response: (query) {
        if (query == '旧词') return slowOld.future;
        return Future.value(
          SourceCatalogPage([
            Comic(id: query, title: '$query 慢源作品', sourceId: 'slow'),
          ], null),
        );
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          searchSourcesForTest: [fast, slow],
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.search_rounded).first);
    await tester.pumpAndSettle();
    final input = find.byType(TextField).first;
    await tester.enterText(input, '旧词');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(find.text('旧词 的作品'), findsOneWidget);
    expect(slowOld.isCompleted, isFalse);
    expect(find.byKey(const Key('searchPendingSources')), findsOneWidget);
    expect(find.textContaining('正在核对 慢源'), findsOneWidget);
    await tester.enterText(input, '新词');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(find.text('新词 的作品'), findsOneWidget);
    slowOld.complete(
      SourceCatalogPage([
        const Comic(id: 'old', title: '旧词 慢源作品', sourceId: 'slow'),
      ], null),
    );
    await tester.pumpAndSettle();
    expect(find.text('旧词 慢源作品'), findsNothing);
    expect(find.text('新词 慢源作品'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
