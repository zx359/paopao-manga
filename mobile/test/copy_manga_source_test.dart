import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:http/io_client.dart';
import 'package:path/path.dart' as p;
import 'package:paopao_manga/app_database.dart';
import 'package:paopao_manga/configured_sources.dart';
import 'package:paopao_manga/copy_manga_source.dart';
import 'package:paopao_manga/manga.dart';
import 'package:pointycastle/export.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const copyConfig = SourceConfiguration(
  id: 'test-copy-web',
  type: ConfiguredSourceType.copyMangaWeb,
  baseUrl: 'https://www.copy20.com',
  displayName: '拷贝漫画',
  enabled: true,
);
const copyComic = Comic(
  id: 'shining',
  title: 'Shining!',
  sourceId: 'test-copy-web',
);

String encryptJson(Object value, String key, String iv, {bool hex = false}) {
  final plain = utf8.encode(jsonEncode(value));
  final padding = 16 - plain.length % 16;
  final bytes = Uint8List.fromList([
    ...plain,
    ...List.filled(padding, padding),
  ]);
  final output = Uint8List(bytes.length);
  final cipher = CBCBlockCipher(AESEngine())
    ..init(
      true,
      ParametersWithIV(
        KeyParameter(Uint8List.fromList(utf8.encode(key))),
        Uint8List.fromList(utf8.encode(iv)),
      ),
    );
  for (var offset = 0; offset < bytes.length; offset += 16) {
    cipher.processBlock(bytes, offset, output, offset);
  }
  final encoded = hex
      ? output.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join()
      : base64.encode(output);
  return '$iv$encoded';
}

http.Response htmlResponse(String html) => http.Response(
  html,
  200,
  headers: {'content-type': 'text/html; charset=utf-8'},
);

http.Response jsonResponse(Object value) => http.Response(
  jsonEncode(value),
  200,
  headers: {'content-type': 'application/json'},
);

class DirectHotClient extends http.BaseClient {
  DirectHotClient()
    : _inner = IOClient(HttpClient()..findProxy = (_) => 'DIRECT');
  final IOClient _inner;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (request.url.host.startsWith('www.copy')) {
      return Future.value(
        http.StreamedResponse(Stream.value(utf8.encode('unreachable')), 503),
      );
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

void main() {
  setUpAll(sqfliteFfiInit);

  test('SQLite source configuration stays disabled across restart', () async {
    final root = await Directory.systemTemp.createTemp('paopao-copy-config-');
    try {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final databaseRoot = Directory(p.join(root.path, 'db'));
      final comicsRoot = Directory(p.join(root.path, 'comics'));
      var store = await openAppDatabase(
        databaseRoot: databaseRoot,
        comicsRoot: comicsRoot,
        legacyPrefs: prefs,
        factory: databaseFactoryFfi,
      );
      final config = (await store.sourceConfigurations()).firstWhere(
        (item) => item.type == ConfiguredSourceType.copyMangaWeb,
      );
      expect(config.enabled, isTrue);
      await store.setSourceEnabled(config.id, false);
      final source = sourceFromConfiguration(config);
      expect(source, isA<CopyMangaWebSource>());
      source.dispose();
      await store.close();
      store = await openAppDatabase(
        databaseRoot: databaseRoot,
        comicsRoot: comicsRoot,
        legacyPrefs: prefs,
        factory: databaseFactoryFfi,
      );
      final restored = (await store.sourceConfigurations()).firstWhere(
        (item) => item.id == config.id,
      );
      expect(restored.type, ConfiguredSourceType.copyMangaWeb);
      expect(restored.enabled, isFalse);
      await expectLater(
        store.addSourceConfiguration(
          type: ConfiguredSourceType.copyMangaWeb,
          baseUrl: 'https://unverified.example',
          displayName: '未知镜像',
        ),
        throwsFormatException,
      );
      await store.close();
    } finally {
      await root.delete(recursive: true);
    }
  });

  test(
    'validated chapters survive mirror empty response after restart',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'paopao-copy-chapters-',
      );
      try {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final databaseRoot = Directory(p.join(root.path, 'db'));
        final comicsRoot = Directory(p.join(root.path, 'comics'));
        var store = await openAppDatabase(
          databaseRoot: databaseRoot,
          comicsRoot: comicsRoot,
          legacyPrefs: prefs,
          factory: databaseFactoryFfi,
        );
        const primaryKey = '0p0zzpvv.nmn.oop';
        const mirrorKey = 'abcdefghijklmnop';
        const chapterId = '8539b496-03cd-11ec-a6da-024352452ce0';
        final empty = encryptJson(
          {
            'groups': {
              'default': {'count': 0, 'chapters': []},
            },
          },
          primaryKey,
          '0123456789abcdef',
          hex: true,
        );
        final mirrorEmpty = encryptJson(
          {
            'groups': {
              'default': {'count': 0, 'chapters': []},
            },
          },
          mirrorKey,
          '0123456789abcdef',
          hex: true,
        );
        final full = encryptJson(
          {
            'groups': {
              'default': {
                'count': 1,
                'chapters': [
                  {'id': chapterId, 'name': '第1卷'},
                ],
              },
            },
          },
          mirrorKey,
          '0123456789abcdef',
          hex: true,
        );
        MockClient client({required bool available}) =>
            MockClient((request) async {
              if (request.url.path == '/comic/jiqimao') {
                final key = request.url.host == 'www.copy5000.com'
                    ? mirrorKey
                    : primaryKey;
                return htmlResponse('<script>var ccz = \'$key\'</script>');
              }
              return jsonResponse({
                'code': 200,
                'results': request.url.host == 'www.copy5000.com'
                    ? available
                          ? full
                          : mirrorEmpty
                    : empty,
              });
            });
        const comic = Comic(
          id: 'jiqimao',
          title: '哆啦A夢',
          sourceId: 'test-copy-web',
        );
        var source = CopyMangaWebSource(
          copyConfig,
          database: store,
          client: client(available: true),
        );
        expect((await source.chapters(comic)).single.id, chapterId);
        source.dispose();
        await store.close();
        store = await openAppDatabase(
          databaseRoot: databaseRoot,
          comicsRoot: comicsRoot,
          legacyPrefs: prefs,
          factory: databaseFactoryFfi,
        );
        source = CopyMangaWebSource(
          copyConfig,
          database: store,
          client: client(available: false),
        );
        final restored = await source.chapters(comic);
        expect(restored.single.id, chapterId);
        expect(restored.single.number, 1);
        source.dispose();
        await store.close();
      } finally {
        await root.delete(recursive: true);
      }
    },
  );

  test(
    'search splits 12 results into ten and two, then advances by 12',
    () async {
      final offsets = <int>[];
      final source = CopyMangaWebSource(
        copyConfig,
        client: MockClient((request) async {
          expect(request.url.path, '/api/kb/web/searchcl/comics');
          expect(request.url.queryParameters['q'], 'Love');
          expect(request.url.queryParameters['platform'], '2');
          final offset = int.parse(request.url.queryParameters['offset']!);
          offsets.add(offset);
          return jsonResponse({
            'code': 200,
            'results': {
              'offset': offset,
              'limit': 12,
              'total': 14,
              'list': [
                for (var i = 0; i < (offset == 0 ? 12 : 2); i++)
                  {
                    'path_word': 'book${offset + i}',
                    'name': '作品${offset + i}',
                    'cover': 'https://ss.mangafunb.fun/${offset + i}.jpg',
                  },
              ],
            },
          });
        }),
      );
      final first = await source.searchPage('Love');
      expect(first.items.length, 10);
      expect(first.nextCursor, '0:10');
      final second = await source.searchPage('Love', cursor: first.nextCursor);
      expect(second.items.map((comic) => comic.id), ['book10', 'book11']);
      expect(second.nextCursor, '12:0');
      final third = await source.searchPage('Love', cursor: second.nextCursor);
      expect(third.items.map((comic) => comic.id), ['book12', 'book13']);
      expect(third.nextCursor, isNull);
      expect(offsets, [0, 12]);
      source.dispose();
    },
  );

  test(
    'popular top ten uses source rank and available author metadata',
    () async {
      final source = CopyMangaWebSource(
        copyConfig,
        client: MockClient((request) async {
          expect(request.url.queryParameters['ordering'], '-popular');
          final entries = [
            "{'path_word':'first','name':'第一本','cover':'https://ss.mangafunb.fun/a.jpg','author':[{'name':'作者甲'}]}",
            "{'path_word':'second','name':'第二本','cover':'https://ss.mangafunb.fun/b.jpg'}",
          ].join(',');
          return htmlResponse(
            '<div class="exemptComic-box" total="2" '
            'list="[${entries.replaceAll("'", '&#39;')}]" ></div>',
          );
        }),
      );
      final items = await source.popularTopTen();
      expect(items.map((item) => item.rank), [1, 2]);
      expect(items.map((item) => item.comic.id), ['first', 'second']);
      expect(items.first.author, '作者甲');
      expect(items.last.author, isNull);
      expect(items.first.tags, isEmpty);
      expect(items.first.popularity, isNull);
      source.dispose();
    },
  );

  test('search falls back to hot API and keeps simplified query', () async {
    var webAttempts = 0;
    final source = CopyMangaWebSource(
      copyConfig,
      client: MockClient((request) async {
        if (request.url.host == 'www.copy20.com') {
          webAttempts++;
          return http.Response('unreachable', 503);
        }
        expect(request.url.path, '/api/v3/search/comic');
        expect(request.url.queryParameters['q'], '哆啦A梦');
        expect(request.url.queryParameters['free_type'], '1');
        return jsonResponse({
          'code': 200,
          'results': {
            'total': 1,
            'offset': 0,
            'list': [
              {
                'path_word': 'jiqimao',
                'name': '哆啦A夢',
                'cover': 'https://ss.mangafunb.fun/jiqimao.jpg',
              },
            ],
          },
        });
      }),
    );
    final page = await source.searchPage('哆啦A梦');
    expect(webAttempts, 0);
    expect(page.items.single.id, 'jiqimao');
    expect(page.nextCursor, isNull);
    source.dispose();
  });

  test('hot search rejects malformed node before trying the next', () async {
    final hosts = <String>[];
    final source = CopyMangaWebSource(
      copyConfig,
      client: MockClient((request) async {
        final host = request.url.host;
        if (host == 'www.copy20.com') return http.Response('unreachable', 503);
        hosts.add(host);
        return jsonResponse({
          'code': 200,
          'results': {
            'total': 14,
            'offset': 0,
            'list': [
              for (var i = 0; i < (host == 'mapi.hotmangasf.com' ? 1 : 12); i++)
                {
                  'path_word': 'book$i',
                  'name': '作品$i',
                  'cover': 'https://ss.mangafunb.fun/$i.jpg',
                },
            ],
          },
        });
      }),
    );
    final page = await source.searchPage('哆啦A夢');
    expect(page.items.length, 10);
    expect(page.nextCursor, '0:10');
    expect(hosts, [
      'mapi.hotmangasf.com',
      'mapi.elfgjfghkk.club',
      'mapi.fgjfghkkcenter.club',
    ]);
    source.dispose();
  });

  test(
    'search returns from a healthy node while another node is pending',
    () async {
      final blocked = Completer<http.Response>();
      final source = CopyMangaWebSource(
        copyConfig,
        client: MockClient((request) async {
          if (request.url.host == 'mapi.hotmangasf.com') {
            return blocked.future;
          }
          if (request.url.host == 'mapi.elfgjfghkk.club') {
            return jsonResponse({
              'code': 200,
              'results': {
                'total': 1,
                'offset': 0,
                'list': [
                  {
                    'path_word': 'healthy',
                    'name': '可搜索',
                    'cover': 'https://ss.mangafunb.fun/healthy.jpg',
                  },
                ],
              },
            });
          }
          return http.Response('unavailable', 503);
        }),
      );
      try {
        final page = await source
            .searchPage('可搜索')
            .timeout(const Duration(seconds: 1));
        expect(page.items.single.id, 'healthy');
      } finally {
        blocked.complete(http.Response('unavailable', 503));
        source.dispose();
      }
    },
  );

  test('all hot search business errors remain visible', () async {
    final source = CopyMangaWebSource(
      copyConfig,
      client: MockClient((request) async {
        if (request.url.host == 'www.copy20.com') {
          return http.Response('unreachable', 503);
        }
        return jsonResponse({'code': 210, 'results': null});
      }),
    );
    await expectLater(
      source.searchPage('哆啦A夢'),
      throwsA(
        isA<SourceApiException>().having(
          (error) => error.message,
          'message',
          contains('210'),
        ),
      ),
    );
    source.dispose();
  });

  test(
    'real theme tags and filtered catalog paginate without duplicates',
    () async {
      final offsets = <int>[];
      final source = CopyMangaWebSource(
        copyConfig,
        client: MockClient((request) async {
          final uri = request.url;
          if (uri.path == '/api/v3/h5/filter/comic/tags') {
            return jsonResponse({
              'code': 200,
              'results': {
                'theme': [
                  {'path_word': 'maoxian', 'name': '冒險'},
                  {'path_word': 'qihuan', 'name': '奇幻'},
                ],
              },
            });
          }
          expect(uri.path, '/api/v3/comics');
          expect(uri.queryParameters['theme'], 'maoxian');
          expect(uri.queryParameters['ordering'], '-popular');
          final offset = int.parse(uri.queryParameters['offset']!);
          offsets.add(offset);
          return jsonResponse({
            'code': 200,
            'results': {
              'total': 52,
              'offset': offset,
              'list': [
                for (var i = 0; i < (offset == 0 ? 50 : 2); i++)
                  {
                    'path_word': 'book${offset == 0 ? i : 49 + i}',
                    'name': '作品$i',
                    'cover': 'https://ss.mangafunb.fun/$i.jpg',
                  },
              ],
            },
          });
        }),
      );
      final tags = await source.themes();
      expect(tags.map((tag) => tag.name), ['冒險', '奇幻']);
      expect(tags.first.slug, 'maoxian');
      String? cursor;
      final ids = <String>[];
      do {
        final page = await source.themeCatalogPage('maoxian', cursor: cursor);
        expect(page.items.length, lessThanOrEqualTo(10));
        ids.addAll(page.items.map((item) => item.id));
        cursor = page.nextCursor;
      } while (cursor != null);
      expect(ids.length, 51);
      expect(ids.toSet().length, 51);
      expect(offsets, [0, 50]);
      source.dispose();
    },
  );

  test('unverified Copy publication filter fails before any request', () async {
    var requests = 0;
    final source = CopyMangaWebSource(
      copyConfig,
      client: MockClient((_) async {
        requests++;
        return http.Response('unexpected', 500);
      }),
    );
    await expectLater(
      source.categoryCatalogPage(
        publicationStatus: SourcePublicationStatus.completed,
      ),
      throwsA(isA<SourceApiException>()),
    );
    await expectLater(
      source.themeCatalogPage(
        'maoxian',
        publicationStatus: SourcePublicationStatus.ongoing,
      ),
      throwsA(isA<SourceApiException>()),
    );
    expect(requests, 0);
    source.dispose();
  });

  test('filtered catalog failure retries the same cursor', () async {
    var failPage = true;
    final offsets = <String>[];
    final source = CopyMangaWebSource(
      copyConfig,
      client: MockClient((request) async {
        if (request.url.path == '/api/v3/h5/filter/comic/tags') {
          return jsonResponse({
            'code': 200,
            'results': {
              'theme': [
                {'path_word': 'maoxian', 'name': '冒險'},
              ],
            },
          });
        }
        offsets.add(request.url.queryParameters['offset']!);
        if (failPage) return http.Response('unavailable', 503);
        return jsonResponse({
          'code': 200,
          'results': {
            'total': 1,
            'offset': 0,
            'list': [
              {
                'path_word': 'book1',
                'name': '第一本',
                'cover': 'https://ss.mangafunb.fun/1.jpg',
              },
            ],
          },
        });
      }),
    );
    await expectLater(
      source.themeCatalogPage('maoxian'),
      throwsA(isA<Exception>()),
    );
    failPage = false;
    final recovered = await source.themeCatalogPage('maoxian');
    expect(recovered.items.single.id, 'book1');
    expect(recovered.nextCursor, isNull);
    expect(offsets, ['0', '0', '0', '0']);
    source.dispose();
  });

  test(
    'unfiltered category catalog uses popular order in batches of ten',
    () async {
      final offsets = <int>[];
      final source = CopyMangaWebSource(
        copyConfig,
        client: MockClient((request) async {
          expect(request.url.host, startsWith('mapi.'));
          expect(request.url.path, '/api/v3/comics');
          expect(request.url.queryParameters['ordering'], '-popular');
          expect(request.url.queryParameters.containsKey('theme'), isFalse);
          final offset = int.parse(request.url.queryParameters['offset']!);
          offsets.add(offset);
          return jsonResponse({
            'code': 200,
            'results': {
              'total': 52,
              'offset': offset,
              'list': [
                for (var i = 0; i < (offset == 0 ? 50 : 2); i++)
                  {
                    'path_word': 'book${offset == 0 ? i : 49 + i}',
                    'name': '作品$i',
                    'cover': 'https://ss.mangafunb.fun/$i.jpg',
                  },
              ],
            },
          });
        }),
      );
      String? cursor;
      final ids = <String>[];
      do {
        final page = await source.categoryCatalogPage(cursor: cursor);
        expect(page.items.length, lessThanOrEqualTo(10));
        ids.addAll(page.items.map((comic) => comic.id));
        cursor = page.nextCursor;
      } while (cursor != null);
      expect(ids.length, 51);
      expect(ids.toSet().length, 51);
      expect(offsets, [0, 50]);
      source.dispose();
    },
  );

  test('popular falls back to hot API without using recent ordering', () async {
    final source = CopyMangaWebSource(
      copyConfig,
      client: MockClient((request) async {
        if (request.url.host == 'www.copy20.com') {
          return http.Response('unreachable', 503);
        }
        expect(request.url.queryParameters['ordering'], '-popular');
        return jsonResponse({
          'code': 200,
          'results': {
            'total': 1,
            'offset': 0,
            'list': [
              {
                'path_word': 'first',
                'name': '第一本',
                'cover': 'https://ss.mangafunb.fun/a.jpg',
                'popular': 42,
                'theme': [
                  {'name': '冒险'},
                ],
                'author': [
                  {'name': '作者甲'},
                ],
              },
            ],
          },
        });
      }),
    );
    final items = await source.popularTopTen();
    expect(items.single.popularity, 42);
    expect(items.single.tags, ['冒险']);
    expect(items.single.rank, 1);
    source.dispose();
  });

  test('popular theme coverage counts source chart comics', () async {
    final source = CopyMangaWebSource(
      copyConfig,
      client: MockClient((request) async {
        if (request.url.host == 'www.copy20.com') {
          return http.Response('unreachable', 503);
        }
        if (request.url.path == '/api/v3/comics') {
          return jsonResponse({
            'code': 200,
            'results': {
              'total': 2,
              'offset': 0,
              'list': [
                for (final id in ['first', 'second'])
                  {
                    'path_word': id,
                    'name': id,
                    'cover': 'https://ss.mangafunb.fun/$id.jpg',
                  },
              ],
            },
          });
        }
        final id = request.url.pathSegments.last;
        return jsonResponse({
          'code': 200,
          'results': {
            'comic': {
              'path_word': id,
              'theme': [
                {'path_word': 'maoxian', 'name': '冒險'},
                if (id == 'first') {'path_word': 'qihuan', 'name': '奇幻'},
              ],
            },
          },
        });
      }),
    );
    final counts = await source.popularThemeCoverage();
    expect(counts['maoxian'], 2);
    expect(counts['qihuan'], 1);
    source.dispose();
  });

  test('hot detail exposes only supplied theme names and slugs', () async {
    final source = CopyMangaWebSource(
      copyConfig,
      client: MockClient((request) async {
        if (request.url.host == 'www.copy20.com') {
          return http.Response('unreachable', 503);
        }
        return jsonResponse({
          'code': 200,
          'results': {
            'comic': {
              'path_word': 'shining',
              'name': 'Shining!',
              'cover': 'https://ss.mangafunb.fun/cover.jpg',
              'theme': [
                {'path_word': 'maoxian', 'name': '冒險'},
                {'path_word': 'qihuan', 'name': '奇幻'},
              ],
            },
          },
        });
      }),
    );
    final detail = await source.detail(copyComic);
    expect(detail.tags.map((tag) => tag.name), ['冒險', '奇幻']);
    expect(detail.tags.map((tag) => tag.slug), ['maoxian', 'qihuan']);
    source.dispose();
  });

  test(
    'catalog skips overlap across server pages without ending early',
    () async {
      final requested = <int>[];
      final source = CopyMangaWebSource(
        copyConfig,
        client: MockClient((request) async {
          final offset = int.parse(request.url.queryParameters['offset']!);
          requested.add(offset);
          final start = offset == 50 ? 47 : offset;
          final length = offset >= 100 ? 0 : 50;
          final entries = [
            for (var i = 0; i < length; i++)
              "{'path_word':'item${start + i}','name':'漫画${start + i}',"
                  "'cover':'https://ss.mangafunb.fun/cover/${start + i}.jpg'}",
          ].join(',');
          return htmlResponse(
            '<div class="exemptComic-box" total="100" '
            'list="[${entries.replaceAll("'", '&#39;')}]" ></div>',
          );
        }),
      );
      String? cursor;
      final ids = <String>[];
      do {
        final page = await source.catalogPage(cursor: cursor);
        ids.addAll(page.items.map((comic) => comic.id));
        cursor = page.nextCursor;
      } while (cursor != null);
      expect(ids, [for (var i = 0; i < 97; i++) 'item$i']);
      expect(requested, [0, 50, 100]);
      source.dispose();
    },
  );

  test(
    '50 web records split into five batches, then a short final page',
    () async {
      final requests = <int>[];
      final source = CopyMangaWebSource(
        copyConfig,
        client: MockClient((request) async {
          final offset = int.parse(request.url.queryParameters['offset']!);
          requests.add(offset);
          expect(request.url.path, '/comics');
          expect(request.url.queryParameters['limit'], '50');
          final length = offset == 0 ? 50 : 2;
          final entries = [
            for (var i = 0; i < length; i++)
              "{'path_word':'item${offset + i}','name':'漫画${offset + i}',"
                  "'cover':'https://ss.mangafunb.fun/cover/${offset + i}.jpg',"
                  "'status':None,'author':[{'name':'O\\'Neil'}]}",
          ].join(',');
          return htmlResponse(
            '<div class="exemptComic-box" total="52" '
            'list="[${entries.replaceAll("'", '&#39;')}]" ></div>',
          );
        }),
      );
      String? cursor;
      final ids = <String>[];
      do {
        final page = await source.catalogPage(cursor: cursor);
        expect(page.items.length, lessThanOrEqualTo(10));
        ids.addAll(page.items.map((comic) => comic.id));
        cursor = page.nextCursor;
      } while (cursor != null);
      expect(ids, [for (var i = 0; i < 52; i++) 'item$i']);
      expect(requests, [0, 50]);
      source.dispose();
    },
  );

  test(
    'detail parses title/cover and empty chapter groups report failure',
    () async {
      const key = '0p0zzpvv.nmn.oop';
      final empty = encryptJson(
        {
          'groups': {
            'default': {'count': 0, 'chapters': []},
          },
        },
        key,
        '0123456789abcdef',
        hex: true,
      );
      final requests = <Uri>[];
      final source = CopyMangaWebSource(
        copyConfig,
        client: MockClient((request) async {
          requests.add(request.url);
          if (request.url.path == '/comic/shining') {
            return htmlResponse(
              '<img data-src="https://ss.mangafunb.fun/s/shining/cover.jpg">'
              '<h6 title="Shining!"></h6>'
              '<p class="intro">  网页实际简介。  </p>'
              '<script>var ccz = \'$key\'</script>',
            );
          }
          if (request.url.host.startsWith('mapi.')) {
            return jsonResponse({
              'code': 200,
              'results': {
                'comic': {'path_word': 'shining'},
                'groups': <String, Object>{},
              },
            });
          }
          return jsonResponse({'code': 200, 'results': empty});
        }),
      );
      final detail = await source.detail(copyComic);
      expect(detail.title, 'Shining!');
      expect(detail.cover, 'https://ss.mangafunb.fun/s/shining/cover.jpg');
      expect(detail.synopsis, '网页实际简介。');
      expect(
        detail.coverHeaders['Referer'],
        'https://www.copy20.com/comic/shining',
      );
      await expectLater(
        source.chapters(copyComic),
        throwsA(
          isA<SourceApiException>().having(
            (error) => error.message,
            'message',
            contains('空组'),
          ),
        ),
      );
      expect(requests.map((uri) => uri.host), [
        'www.copy20.com',
        'mapi.hotmangasf.com',
        'mapi.elfgjfghkk.club',
        'mapi.fgjfghkkcenter.club',
        'www.copy20.com',
        'www.copy20.com',
        'www.copy5000.com',
        'www.copy5000.com',
        'mapi.hotmangasf.com',
        'mapi.elfgjfghkk.club',
        'mapi.fgjfghkkcenter.club',
      ]);
      source.dispose();
    },
  );

  test('business code 210 stops mirror retry and stays visible', () async {
    var mirrorCalls = 0;
    final source = CopyMangaWebSource(
      copyConfig,
      client: MockClient((request) async {
        if (request.url.host == 'www.copy5000.com') mirrorCalls++;
        if (request.url.path == '/comic/shining') {
          return htmlResponse(
            '<script>var ccz = \'0p0zzpvv.nmn.oop\'</script>',
          );
        }
        return jsonResponse({'code': 210, 'message': 'restricted'});
      }),
    );
    await expectLater(
      source.chapters(copyComic),
      throwsA(
        isA<SourceApiException>().having(
          (error) => error.message,
          'message',
          contains('210'),
        ),
      ),
    );
    expect(mirrorCalls, 0);
    source.dispose();
  });

  test('empty web chapters use validated hot node and refresh page URLs', () async {
    const chapterId = '8539b496-03cd-11ec-a6da-024352452ce0';
    const comic = Comic(
      id: 'jiqimao',
      title: '哆啦A夢',
      sourceId: 'test-copy-web',
    );
    const key = '0p0zzpvv.nmn.oop';
    final empty = encryptJson(
      {
        'groups': {
          'default': {'count': 0, 'chapters': []},
        },
      },
      key,
      '0123456789abcdef',
      hex: true,
    );
    var pageRequests = 0;
    final source = CopyMangaWebSource(
      copyConfig,
      client: MockClient((request) async {
        final uri = request.url;
        if (uri.host.startsWith('www.copy')) {
          if (uri.path == '/comic/jiqimao') {
            return htmlResponse("<script>var ccz = '$key'</script>");
          }
          if (uri.path.endsWith('/chapters')) {
            return jsonResponse({'code': 200, 'results': empty});
          }
          return htmlResponse('<html>missing contentKey</html>');
        }
        if (uri.host == 'mapi.hotmangasf.com') {
          return jsonResponse({
            'code': 200,
            'results': {
              'comic': {'path_word': 'wrong'},
              'groups': {},
            },
          });
        }
        if (uri.path == '/api/v3/comic2/jiqimao') {
          return jsonResponse({
            'code': 200,
            'results': {
              'comic': {'path_word': 'jiqimao'},
              'groups': {
                'default': {'path_word': 'default', 'count': 1},
              },
            },
          });
        }
        if (uri.path.endsWith('/group/default/chapters')) {
          expect(uri.queryParameters['offset'], '0');
          return jsonResponse({
            'code': 200,
            'results': {
              'total': 1,
              'offset': 0,
              'list': [
                {
                  'uuid': chapterId,
                  'name': '第1卷',
                  'index': 0,
                  'comic_path_word': 'jiqimao',
                  'group_path_word': 'default',
                },
              ],
            },
          });
        }
        if (uri.path.endsWith('/chapter/$chapterId')) {
          pageRequests++;
          return jsonResponse({
            'code': 200,
            'results': {
              'comic': {'path_word': 'jiqimao'},
              'chapter': {
                'uuid': chapterId,
                'size': 1,
                'contents': [
                  {
                    'url':
                        'https://ss.mangafunb.fun/page.jpg?sign=$pageRequests',
                  },
                ],
              },
            },
          });
        }
        throw StateError('unexpected $uri');
      }),
    );
    final chapters = await source.chapters(comic);
    expect(chapters.single.id, chapterId);
    final first = await source.pages(comic, chapters.single);
    final refreshed = await source.refreshPage(comic, chapters.single, 0);
    expect(first.single.location, contains('sign=1'));
    expect(refreshed.location, contains('sign=2'));
    expect(pageRequests, 2);
    source.dispose();
  });

  test('hot page rejects mismatched size and business code', () async {
    const chapter = Chapter(id: 'abc', title: 'test', number: 1);
    final requests = <Uri>[];
    final source = CopyMangaWebSource(
      copyConfig,
      client: MockClient((request) async {
        requests.add(request.url);
        if (request.url.host == 'www.copy20.com') {
          return htmlResponse('<html>no contentKey</html>');
        }
        if (request.url.host == 'mapi.hotmangasf.com') {
          return jsonResponse({
            'code': 200,
            'results': {
              'comic': {'path_word': 'shining'},
              'chapter': {
                'uuid': 'abc',
                'size': 2,
                'contents': [
                  {'url': 'https://ss.mangafunb.fun/a.jpg'},
                ],
              },
            },
          });
        }
        return jsonResponse({'code': 210, 'results': {}});
      }),
    );
    await expectLater(
      source.pages(copyComic, chapter),
      throwsA(
        isA<SourceApiException>().having(
          (e) => e.message,
          'message',
          contains('210'),
        ),
      ),
    );
    expect(
      requests.where((uri) => uri.host == 'mapi.fgjfghkkcenter.club'),
      isEmpty,
    );
    source.dispose();
  });

  test(
    'hot catalog splits fifty into ten and deduplicates next page',
    () async {
      final requested = <int>[];
      final source = CopyMangaWebSource(
        copyConfig,
        client: MockClient((request) async {
          if (request.url.host.startsWith('www.copy')) {
            return http.Response('unreachable', 503);
          }
          final offset = int.parse(request.url.queryParameters['offset']!);
          requested.add(offset);
          return jsonResponse({
            'code': 200,
            'results': {
              'total': 52,
              'offset': offset,
              'list': [
                for (var i = 0; i < (offset == 0 ? 50 : 2); i++)
                  {
                    'path_word': 'book${offset == 0 ? i : 49 + i}',
                    'name': '漫画$i',
                    'cover': 'https://ss.mangafunb.fun/$i.jpg',
                  },
              ],
            },
          });
        }),
      );
      String? cursor;
      final ids = <String>[];
      do {
        final page = await source.catalogPage(cursor: cursor);
        expect(page.items.length, lessThanOrEqualTo(10));
        ids.addAll(page.items.map((comic) => comic.id));
        cursor = page.nextCursor;
      } while (cursor != null);
      expect(ids.length, 51);
      expect(ids.toSet().length, 51);
      expect(requested, [0, 50]);
      source.dispose();
    },
  );

  test('invalid hot catalog fails without inventing comics', () async {
    final source = CopyMangaWebSource(
      copyConfig,
      client: MockClient((request) async {
        if (request.url.host.startsWith('www.copy')) {
          return http.Response('unreachable', 503);
        }
        return jsonResponse({
          'code': 200,
          'results': {
            'total': 2,
            'offset': 0,
            'list': [
              {
                'path_word': 'same',
                'name': 'A',
                'cover': 'https://ss.mangafunb.fun/a.jpg',
              },
              {
                'path_word': 'same',
                'name': 'B',
                'cover': 'https://ss.mangafunb.fun/b.jpg',
              },
            ],
          },
        });
      }),
    );
    await expectLater(source.catalogPage(), throwsA(isA<SourceApiException>()));
    source.dispose();
  });

  test(
    'mirror nonempty chapter group and reader pages preserve order and Referer',
    () async {
      const key = '0p0zzpvv.nmn.oop';
      const mirrorKey = 'abcdefghijklmnop';
      const cct = 'abcdefghijklmnop';
      const chapterId = '8539b496-03cd-11ec-a6da-024352452ce0';
      const chapterUrl =
          'https://www.copy20.com/comic/shining/chapter/$chapterId';
      final empty = encryptJson(
        {
          'groups': {
            'default': {'count': 0, 'chapters': []},
          },
        },
        key,
        '0123456789abcdef',
        hex: true,
      );
      final full = encryptJson(
        {
          'groups': {
            'default': {
              'count': 2,
              'chapters': [
                {'id': chapterId, 'name': '第1卷'},
                {'id': '88b9ae6e-03cd-11ec-a6da-024352452ce0', 'name': '第2卷'},
              ],
            },
          },
        },
        mirrorKey,
        '0123456789abcdef',
        hex: true,
      );
      var readerCalls = 0;
      final source = CopyMangaWebSource(
        copyConfig,
        client: MockClient((request) async {
          if (request.url.path == '/comic/shining') {
            final currentKey = request.url.host == 'www.copy5000.com'
                ? mirrorKey
                : key;
            return htmlResponse(
              '<h6 title="Shining!"></h6>'
              '<img data-src="https://ss.mangafunb.fun/cover.jpg">'
              '<script>var ccz = \'$currentKey\'</script>',
            );
          }
          if (request.url.path.endsWith('/chapters')) {
            return jsonResponse({
              'code': 200,
              'results': request.url.host == 'www.copy5000.com' ? full : empty,
            });
          }
          if (request.url.path.endsWith('/chapter/$chapterId')) {
            readerCalls++;
            final encrypted = encryptJson(
              [
                {'url': 'https://ss.mangafunb.fun/1.jpg'},
                {'url': 'https://ss.mangafunb.fun/2.jpg'},
              ],
              cct,
              'fedcba9876543210',
            );
            return htmlResponse(
              '<script>var cct = \'$cct\'; '
              'var contentKey = \'$encrypted\';</script>',
            );
          }
          throw StateError('unexpected request ${request.url}');
        }),
      );
      final chapters = await source.chapters(copyComic);
      expect(chapters.map((chapter) => chapter.title), ['第1卷', '第2卷']);
      expect(chapters.map((chapter) => chapter.number), [1, 2]);
      final pages = await source.pages(copyComic, chapters.first);
      expect(pages.map((page) => page.location), [
        'https://ss.mangafunb.fun/1.jpg',
        'https://ss.mangafunb.fun/2.jpg',
      ]);
      expect(
        pages.every((page) => page.headers['Referer'] == chapterUrl),
        isTrue,
      );
      final headers = {'Referer': chapterUrl};
      final frozen = ComicPage.withHeaders(pages.first.location, headers);
      headers['Referer'] = 'changed';
      expect(frozen.headers['Referer'], chapterUrl);
      expect(
        () => frozen.headers['Referer'] = 'changed',
        throwsUnsupportedError,
      );
      final refreshed = await source.refreshPage(copyComic, chapters.first, 1);
      expect(refreshed.location, pages.last.location);
      expect(readerCalls, 2);
      final coverHeaders = {'Referer': 'https://www.copy20.com/comic/shining'};
      final covered = Comic.withCoverHeaders(
        id: 'shining',
        title: 'Shining!',
        sourceId: copyConfig.id,
        cover: 'https://ss.mangafunb.fun/cover.jpg',
        coverHeaders: coverHeaders,
      );
      coverHeaders['Referer'] = 'changed';
      expect(
        covered.coverHeaders['Referer'],
        'https://www.copy20.com/comic/shining',
      );
      expect(
        () => covered.coverHeaders['Referer'] = 'changed',
        throwsUnsupportedError,
      );
      source.dispose();
    },
  );

  test('live catalog, detail and known reader page decode', () async {
    final proxy = Platform.environment['COPYMANGA_TEST_PROXY'];
    final httpClient = HttpClient()
      ..findProxy = proxy == null
          ? HttpClient.findProxyFromEnvironment
          : (_) => 'PROXY $proxy';
    final client = IOClient(httpClient);
    final source = CopyMangaWebSource(copyConfig, client: client);
    try {
      final first = await source.catalogPage();
      expect(first.items.length, 10);
      expect(first.nextCursor, '0:10');
      expect(
        first.items.first.coverHeaders['Referer'],
        'https://www.copy20.com/comic/${first.items.first.id}',
      );
      final second = await source.catalogPage(cursor: first.nextCursor);
      expect(second.items.length, 10);
      final search = await source.searchPage('Shining');
      expect(search.items.first.id, 'shining');
      final detail = await source.detail(copyComic);
      expect(detail.title, 'Shining!');
      final coverResponse = await client.get(
        Uri.parse(detail.cover!),
        headers: detail.coverHeaders,
      );
      expect(coverResponse.statusCode, 200);
      final coverBuffer = await ui.ImmutableBuffer.fromUint8List(
        coverResponse.bodyBytes,
      );
      final coverDescriptor = await ui.ImageDescriptor.encoded(coverBuffer);
      try {
        expect(coverDescriptor.width, greaterThan(0));
        expect(coverDescriptor.height, greaterThan(0));
        final coverCodec = await coverDescriptor.instantiateCodec();
        try {
          final coverFrame = await coverCodec.getNextFrame();
          coverFrame.image.dispose();
        } finally {
          coverCodec.dispose();
        }
      } finally {
        coverDescriptor.dispose();
        coverBuffer.dispose();
      }
      const chapter = Chapter(
        id: '1081623e-0e4a-11f0-93d1-fa163e02432f',
        title: '开始阅读章',
        number: 1,
      );
      final pages = await source.pages(copyComic, chapter);
      expect(pages.length, 51);
      final response = await client.get(
        Uri.parse(pages.first.location),
        headers: pages.first.headers,
      );
      expect(response.statusCode, 200);
      expect(response.headers['content-type'], startsWith('image/jpeg'));
      final buffer = await ui.ImmutableBuffer.fromUint8List(response.bodyBytes);
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      try {
        final codec = await descriptor.instantiateCodec();
        try {
          final frame = await codec.getNextFrame();
          frame.image.dispose();
        } finally {
          codec.dispose();
        }
      } finally {
        descriptor.dispose();
        buffer.dispose();
      }
    } finally {
      source.dispose();
      client.close();
    }
  }, skip: !const bool.fromEnvironment('COPYMANGA_LIVE'));

  test('Dart DIRECT hot search accepts simplified and traditional', () async {
    final client = DirectHotClient();
    final source = CopyMangaWebSource(copyConfig, client: client);
    try {
      final simple = await source.searchPage('哆啦A梦');
      final traditional = await source.searchPage('哆啦A夢');
      expect(simple.items, isNotEmpty);
      expect(
        simple.items.map((item) => item.id),
        traditional.items.map((item) => item.id),
      );
      expect(simple.items.any((item) => item.id == 'jiqimao'), isTrue);
    } finally {
      source.dispose();
      client.close();
    }
  }, skip: !const bool.fromEnvironment('COPYMANGA_SEARCH_LIVE'));

  test(
    'direct hot catalog to complete short chapter decode',
    () async {
      final client = DirectHotClient();
      final source = CopyMangaWebSource(copyConfig, client: client);
      try {
        final catalog = await source.catalogPage();
        expect(catalog.items, isNotEmpty);
        for (final listed in catalog.items) {
          try {
            final comic = await source.detail(listed);
            final chapters = await source.chapters(comic);
            for (final chapter in chapters.take(3)) {
              final pages = await source.pages(comic, chapter);
              if (pages.isEmpty || pages.length > 8) continue;
              for (final page in pages) {
                final response = await client
                    .get(Uri.parse(page.location), headers: page.headers)
                    .timeout(const Duration(seconds: 15));
                expect(response.statusCode, 200);
                final buffer = await ui.ImmutableBuffer.fromUint8List(
                  response.bodyBytes,
                );
                final descriptor = await ui.ImageDescriptor.encoded(buffer);
                try {
                  final codec = await descriptor.instantiateCodec();
                  try {
                    final frame = await codec.getNextFrame();
                    frame.image.dispose();
                  } finally {
                    codec.dispose();
                  }
                } finally {
                  descriptor.dispose();
                  buffer.dispose();
                }
              }
              // ignore: avoid_print
              print(
                'DIRECT_HOT_COMPLETE ${comic.id} ${chapter.id} ${pages.length}/${pages.length}',
              );
              return;
            }
          } on Exception {
            // Try another real catalog item; a partial result is not success.
          }
        }
        fail(
          'No complete chapter of at most eight pages decoded from the catalog',
        );
      } finally {
        source.dispose();
        client.close();
      }
    },
    skip: !const bool.fromEnvironment('COPY_HOT_LIVE'),
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
