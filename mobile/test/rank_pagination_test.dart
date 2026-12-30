import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:paopao_manga/app_database.dart';
import 'package:paopao_manga/configured_sources.dart';
import 'package:paopao_manga/copy_manga_source.dart';
import 'package:paopao_manga/dm5_source.dart';

http.Response jsonReply(Object value) => http.Response(
  jsonEncode(value),
  200,
  headers: {'content-type': 'application/json'},
);

void main() {
  test(
    'Zaimanhua source rank pages 1 through 5 yield fifty unique items',
    () async {
      final requested = <String>[];
      final source = ZaimanhuaSource(
        const SourceConfiguration(
          id: 'preset-zaimanhua',
          type: ConfiguredSourceType.zaimanhua,
          baseUrl: 'https://v4api.zaimanhua.com/app/v1',
          displayName: '再漫画',
          enabled: true,
        ),
        client: MockClient((request) async {
          final page = int.parse(request.url.queryParameters['page']!);
          requested.add('$page');
          expect(request.url.queryParameters['rank_type'], '0');
          return jsonReply({
            'errno': 0,
            'data': [
              for (var i = 0; i < 10; i++)
                {
                  'comic_id': page * 100 + i,
                  'title': '作品$i',
                  'num': 900 - page * 10 - i,
                },
            ],
          });
        }),
      );
      try {
        String? cursor;
        final ranks = <int>[];
        final ids = <String>{};
        do {
          final batch = await source.rankPage(cursor: cursor);
          expect(batch.items.length, lessThanOrEqualTo(10));
          ranks.addAll(batch.items.map((item) => item.rank));
          ids.addAll(batch.items.map((item) => item.comic.id));
          cursor = batch.nextCursor;
        } while (cursor != null);
        expect(ranks, [for (var i = 1; i <= 50; i++) i]);
        expect(ids, hasLength(50));
        expect(requested, ['1', '2', '3', '4', '5']);
      } finally {
        source.dispose();
      }
    },
  );

  test(
    'Copy popularity exposes fifty in batches and keeps optional fields',
    () async {
      var hotRequests = 0;
      final source = CopyMangaWebSource(
        const SourceConfiguration(
          id: 'preset-copymanga-web',
          type: ConfiguredSourceType.copyMangaWeb,
          baseUrl: 'https://www.copy20.com',
          displayName: '拷贝漫画',
          enabled: true,
        ),
        client: MockClient((request) async {
          if (request.url.host == 'www.copy20.com') {
            return http.Response('unavailable', 503);
          }
          hotRequests++;
          expect(request.url.queryParameters['ordering'], '-popular');
          return jsonReply({
            'code': 200,
            'results': {
              'total': 50,
              'offset': 0,
              'list': [
                for (var i = 0; i < 50; i++)
                  {
                    'path_word': 'comic$i',
                    'name': '作品$i',
                    'cover': 'https://ss.mangafunb.fun/$i.jpg',
                    'popular': 500 - i,
                    'author': [
                      {'name': '作者$i'},
                    ],
                    'theme': [
                      {'name': '冒险'},
                    ],
                  },
              ],
            },
          });
        }),
      );
      try {
        String? cursor;
        final ranks = <int>[];
        do {
          final batch = await source.rankPage(cursor: cursor);
          expect(batch.items.length, 10);
          expect(batch.items.first.tags, ['冒险']);
          expect(batch.items.first.author, startsWith('作者'));
          ranks.addAll(batch.items.map((item) => item.rank));
          cursor = batch.nextCursor;
        } while (cursor != null);
        expect(ranks, [for (var i = 1; i <= 50; i++) i]);
        expect(hotRequests, 1);
      } finally {
        source.dispose();
      }
    },
  );

  test('DM5 weekly rank stops at fifty without renumbering', () async {
    var requests = 0;
    final source = Dm5Source(
      const SourceConfiguration(
        id: 'preset-dm5-domestic',
        type: ConfiguredSourceType.dm5Domestic,
        baseUrl: 'https://www.dm5.com',
        displayName: '动漫屋国漫周榜',
        enabled: true,
      ),
      client: MockClient((request) async {
        requests++;
        expect(request.url.queryParameters['t'], '1');
        return http.Response.bytes(
          utf8.encode('''
          <ul class="mh-list top-cat">
          ${[for (var i = 0; i < 75; i++) '<li><div class="mh-item horizontal">'
                '<p class="mh-cover" style="background-image: url(https://mh.cdndm5.com/86/${10000 + i}/cover.jpg)"></p>'
                '<h2 class="title"><a href="/manhua-book$i/">作品$i</a></h2>'
                '</div></li>'].join()}
          </ul>'''),
          200,
        );
      }),
    );
    try {
      String? cursor;
      final ranks = <int>[];
      do {
        final batch = await source.rankPage(cursor: cursor);
        ranks.addAll(batch.items.map((item) => item.rank));
        cursor = batch.nextCursor;
      } while (cursor != null);
      expect(ranks, [for (var i = 1; i <= 50; i++) i]);
      expect(requests, 1);
    } finally {
      source.dispose();
    }
  });
}
