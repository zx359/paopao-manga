import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/app_database.dart';
import 'package:paopao_manga/configured_sources.dart';
import 'package:paopao_manga/dm5_source.dart';
import 'package:paopao_manga/experience.dart';
import 'package:paopao_manga/manga.dart';

class _CategorySessionSource extends Dm5Source {
  _CategorySessionSource(String id, ConfiguredSourceType type)
    : super(
        SourceConfiguration(
          id: id,
          type: type,
          baseUrl: 'https://www.dm5.com',
          displayName: id,
          enabled: true,
        ),
      );

  final requests = <String?>[];

  @override
  Future<SourceCatalogPage> catalogPage({
    String? cursor,
    int limit = 10,
  }) async {
    requests.add(cursor);
    final first = cursor == null;
    return SourceCatalogPage([
      Comic(
        id: first ? 'first' : 'second',
        title: '$id ${first ? '第一批' : '第二批'}',
        sourceId: id,
      ),
    ], first ? 'next' : null);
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

class _OutOfOrderCategorySource extends _CategorySessionSource {
  _OutOfOrderCategorySource()
    : super('ordered', ConfiguredSourceType.dm5Domestic);

  @override
  Future<SourceCatalogPage> catalogPage({
    String? cursor,
    int limit = 10,
  }) async => SourceCatalogPage([
    for (var index = 1; index <= 3; index++)
      Comic(id: '$index', title: '目录第$index本', sourceId: id),
  ], null);

  @override
  Future<List<Comic>> confirmedReadableComics(
    Iterable<Comic> candidates, {
    void Function(Comic comic, ComicReadability status)? onChecked,
  }) async {
    final items = candidates.toList();
    for (final comic in items.reversed) {
      onChecked?.call(comic, ComicReadability.readable);
    }
    return items;
  }
}

class _DelayedCategorySource extends _CategorySessionSource {
  _DelayedCategorySource(this.pending)
    : super('delayed', ConfiguredSourceType.dm5Domestic);

  final Completer<SourceCatalogPage> pending;

  @override
  Future<SourceCatalogPage> catalogPage({String? cursor, int limit = 10}) =>
      pending.future;
}

void main() {
  testWidgets('分类目录请求期间显示卡片骨架，完成后退出', (tester) async {
    final pending = Completer<SourceCatalogPage>();
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          categorySourcesForTest: [_DelayedCategorySource(pending)],
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('categoryResultSkeleton')), findsOneWidget);
    pending.complete(const SourceCatalogPage([], null));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('categoryResultSkeleton')), findsNothing);
  });

  testWidgets('并发读图按完成顺序返回时，分类卡仍按来源目录顺序排版', (tester) async {
    tester.view.physicalSize = const Size(390, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          categorySourcesForTest: [_OutOfOrderCategorySource()],
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final first = tester.getTopLeft(find.text('目录第1本'));
    final second = tester.getTopLeft(find.text('目录第2本'));
    final third = tester.getTopLeft(find.text('目录第3本'));
    expect(first.dy, second.dy);
    expect(first.dx, lessThan(second.dx));
    expect(third.dy, greaterThan(first.dy));
  });

  testWidgets('分类切源立即恢复各自可读首批与游标，继续加载不会混源', (tester) async {
    tester.view.physicalSize = const Size(390, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final domestic = _CategorySessionSource(
      'domestic',
      ConfiguredSourceType.dm5Domestic,
    );
    final japan = _CategorySessionSource('japan', ConfiguredSourceType.dm5);
    await tester.pumpWidget(
      MaterialApp(
        home: ExperienceScreen(
          categorySourcesForTest: [domestic, japan],
          readerLauncher: (_, _, _, _, _, _, _, _) async => null,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(domestic.requests, [null]);
    expect(find.text('domestic 第一批'), findsOneWidget);
    await tester.tap(find.text('日韩漫画'));
    await tester.pumpAndSettle();
    expect(japan.requests, [null]);
    expect(find.text('japan 第一批'), findsOneWidget);
    expect(find.text('domestic 第一批'), findsNothing);
    await tester.tap(find.text('国漫'));
    await tester.pumpAndSettle();
    expect(find.text('domestic 第一批'), findsOneWidget);
    expect(domestic.requests, [null]);
    expect(find.text('japan 第一批'), findsNothing);
    await tester.drag(find.byType(ListView).first, const Offset(0, -700));
    await tester.pumpAndSettle();
    expect(domestic.requests, [null, 'next']);
    expect(find.text('domestic 第二批'), findsOneWidget);
    expect(japan.requests, [null]);
    expect(tester.takeException(), isNull);
  });
}
