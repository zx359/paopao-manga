import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:paopao_manga/app_database.dart';
import 'package:paopao_manga/configured_sources.dart';
import 'package:paopao_manga/guazi_source.dart';
import 'package:paopao_manga/manga.dart';

const config = SourceConfiguration(
  id: 'user-guazi',
  type: ConfiguredSourceType.guazi,
  baseUrl: 'https://www.guazimanhua.com',
  displayName: '瓜子',
  enabled: false,
);

http.Response html(String body) => http.Response.bytes(utf8.encode(body), 200);

String catalogHtml(int page, {String? keyword, bool next = true}) {
  final count = keyword == null ? 36 : 2;
  return '''<script type="application/ld+json">${jsonEncode({
    'mainEntity': {
      '@type': 'ItemList',
      'numberOfItems': count,
      'itemListElement': [
        for (var i = 0; i < count; i++) {'url': '/comic.php?id=${page * 100 + i}', 'name': '漫画 $i'},
      ],
    },
  })}</script>
      ${next ? '<a href="/category.php?page=${page + 1}">下一页</a>' : ''}''';
}

void main() {
  test('factory selects fixed host and keeps research source disabled', () {
    expect(config.enabled, isFalse);
    final source = sourceFromConfiguration(config);
    expect(source, isA<GuaziSource>());
    source.dispose();
    expect(
      () => GuaziSource(
        const SourceConfiguration(
          id: 'other',
          type: ConfiguredSourceType.guazi,
          baseUrl: 'https://example.com',
          displayName: '错误地址',
          enabled: true,
        ),
      ),
      throwsFormatException,
    );
  });

  test(
    'catalog splits 36 into batches of ten and uses real next link',
    () async {
      final calls = <int>[];
      final source = GuaziSource(
        config,
        client: MockClient((request) async {
          final page = int.parse(request.url.queryParameters['page']!);
          calls.add(page);
          return html(catalogHtml(page, next: page == 1));
        }),
      );
      String? cursor;
      final lengths = <int>[];
      for (var n = 0; n < 5; n++) {
        final batch = await source.catalogPage(cursor: cursor);
        lengths.add(batch.items.length);
        cursor = batch.nextCursor;
      }
      expect(lengths, [10, 10, 10, 6, 10]);
      expect(calls, [1, 2]);
      source.dispose();
    },
  );

  test('search requests keyword from server', () async {
    final source = GuaziSource(
      config,
      client: MockClient((request) async {
        expect(request.url.queryParameters['keyword'], '一人之下');
        return html(catalogHtml(1, keyword: '一人之下', next: false));
      }),
    );
    final first = await source.searchPage('一人之下', limit: 1);
    expect(first.items.length, 1);
    final second = await source.searchPage(
      '一人之下',
      cursor: first.nextCursor,
      limit: 1,
    );
    expect(second.items.length, 1);
    expect(second.items.single.id, isNot(first.items.single.id));
    source.dispose();
  });

  test('rank uses site card positions, validates top ten and shares request', () async {
    var calls = 0;
    final source = GuaziSource(
      config,
      client: MockClient((request) async {
        expect(request.url.path, '/top.php');
        calls++;
        return html('''
        <script type="application/ld+json">${jsonEncode({
          'mainEntity': {
            '@type': 'ItemList',
            'itemListElement': [
              for (var i = 1; i <= 10; i++) {'position': i, 'url': '/comic.php?id=$i', 'name': '榜单 $i'},
            ],
          },
        })}</script>
        <section class="mobile-rank-grid">
          ${[for (var i = 1; i <= 30; i++) '<article class="mobile-rank-card"><a class="mobile-rank-cover" href="/comic.php?id=$i"><span class="mobile-rank-no">NO.$i</span><img src="https://cdn.example/$i.jpg"></a><h2><a href="/comic.php?id=$i">榜单 $i</a></h2><p>热血 / 冒险</p></article>'].join()}
        </section>
      ''');
      }),
    );
    try {
      final first = await source.rankPage(limit: 4);
      final second = await source.rankPage(cursor: first.nextCursor, limit: 4);
      final third = await source.rankPage(cursor: second.nextCursor, limit: 4);
      final last = await source.rankPage(cursor: '29', limit: 4);
      expect(first.items.map((item) => item.rank), [1, 2, 3, 4]);
      expect(second.items.map((item) => item.rank), [5, 6, 7, 8]);
      expect(third.items.map((item) => item.rank), [9, 10, 11, 12]);
      expect(third.nextCursor, '12');
      expect(last.items.single.rank, 30);
      expect(last.nextCursor, isNull);
      expect(first.items.first.comic.cover, 'https://cdn.example/1.jpg');
      expect(first.items.first.tags, ['热血', '冒险']);
      expect(first.items.every((item) => item.sourceValue == null), isTrue);
      expect(calls, 1);
    } finally {
      source.dispose();
    }
  });

  test('rank rejects duplicate positions instead of inventing top order', () async {
    final source = GuaziSource(
      config,
      client: MockClient(
        (_) async => html('''
      <script type="application/ld+json">${jsonEncode({
          'mainEntity': {
            '@type': 'ItemList',
            'itemListElement': [
              for (var i = 1; i <= 10; i++) {'position': i, 'url': '/comic.php?id=$i', 'name': '榜单 $i'},
            ],
          },
        })}</script><section class="mobile-rank-grid">
            ${[for (var i = 1; i <= 10; i++) '<article class="mobile-rank-card"><a class="mobile-rank-cover" href="/comic.php?id=$i"><span class="mobile-rank-no">NO.${i == 2 ? 1 : i}</span></a><h2><a>榜单 $i</a></h2></article>'].join()}
          </section>
    '''),
      ),
    );
    try {
      await expectLater(source.rankPage(), throwsA(isA<SourceApiException>()));
    } finally {
      source.dispose();
    }
  });

  test('detail uses ComicStory while chapters use full DOM list', () async {
    final story = jsonEncode({
      '@graph': [
        {
          '@type': 'ComicStory',
          'name': '一人之下',
          'image': 'https://img.guazicdn.com/cover.jpg',
          'description': '  实际简介  ',
          'genre': ['热血'],
        },
      ],
    });
    final source = GuaziSource(
      config,
      client: MockClient(
        (_) async => html(
          '<script type="application/ld+json">$story</script>'
          '<div data-chapter-list><a href="/chapter.php?id=3">第3话</a>'
          '<a href="/chapter.php?id=2">第2话</a>'
          '<a href="/chapter.php?id=1">第1话</a></div>',
        ),
      ),
    );
    const comic = Comic(id: '26470', title: '原题', sourceId: 'user-guazi');
    final detail = await source.detail(comic);
    expect(detail.synopsis, '实际简介');
    expect(detail.tags.single.name, '热血');
    final chapters = await source.chapters(comic);
    expect(chapters.map((item) => item.id), ['1', '2', '3']);
    expect(chapters.map((item) => item.number), [1, 2, 3]);
    source.dispose();
  });

  test('page order, declaration, Referer and retry are checked', () async {
    var requests = 0;
    final source = GuaziSource(
      config,
      client: MockClient((_) async {
        requests++;
        return http.Response('''
        <script type="application/ld+json">{"@graph":[{"@type":"ItemList","numberOfItems":2}]}</script>
        <div class="comic-page-stream" data-reader-images>
          <img class="reading-image" data-page="1" src="https://img.guazicdn.com/1.webp">
          <img class="reading-image" data-page="2" src="https://img.guazicdn.com/2.webp">
        </div>''', 200);
      }),
    );
    const comic = Comic(id: '26470', title: '一人之下', sourceId: 'user-guazi');
    const chapter = Chapter(id: '1977711', title: '第1话', number: 1);
    final pages = await source.pages(comic, chapter);
    expect(pages.length, 2);
    expect(
      pages.first.headers['Referer'],
      'https://www.guazimanhua.com/chapter.php?id=1977711',
    );
    expect(
      (await source.refreshPage(comic, chapter, 1)).location,
      pages.last.location,
    );
    expect(requests, 2);
    source.dispose();
  });

  test('incomplete image sequence fails instead of inventing pages', () async {
    final source = GuaziSource(
      config,
      client: MockClient(
        (_) async => html('''
      <script type="application/ld+json">{"@graph":[{"@type":"ItemList","numberOfItems":2}]}</script>
      <div class="comic-page-stream" data-reader-images>
        <img class="reading-image" data-page="1" src="https://img.guazicdn.com/1.webp">
        <img class="reading-image" data-page="3" src="https://img.guazicdn.com/3.webp">
      </div>'''),
      ),
    );
    const comic = Comic(id: '26470', title: '一人之下', sourceId: 'user-guazi');
    const chapter = Chapter(id: '1977711', title: '第1话', number: 1);
    await expectLater(source.pages(comic, chapter), throwsA(isA<Exception>()));
    source.dispose();
  });

  test('live catalog to full chapter manifest', () async {
    final source = GuaziSource(config);
    try {
      final catalog = await source.catalogPage();
      expect(catalog.items.length, 10);
      expect(catalog.items.first.cover, isNotNull);
      final ranked = await source.rankPage();
      expect(ranked.items.length, 10);
      expect(ranked.items.first.rank, 1);
      expect(ranked.items.first.comic.cover, isNotNull);
      expect(ranked.nextCursor, '10');
      const comic = Comic(id: '26470', title: '一人之下', sourceId: 'user-guazi');
      final detail = await source.detail(comic);
      expect(detail.title, isNotEmpty);
      final chapters = await source.chapters(comic);
      expect(chapters.length, greaterThan(50));
      final chapter = chapters.firstWhere((item) => item.id == '1977711');
      final pages = await source.pages(comic, chapter);
      expect(pages.length, 18);
      expect(pages.first.headers['Referer'], contains('1977711'));
    } finally {
      source.dispose();
    }
  }, skip: Platform.environment['GUAZI_LIVE'] != 'true');
}
