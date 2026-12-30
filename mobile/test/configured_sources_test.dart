import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:paopao_manga/app_database.dart';
import 'package:paopao_manga/configured_sources.dart';
import 'package:paopao_manga/manga.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const zaimanhuaConfig = SourceConfiguration(
  id: 'preset-zaimanhua',
  type: ConfiguredSourceType.zaimanhua,
  baseUrl: 'https://v4api.zaimanhua.com/app/v1',
  displayName: '再漫画',
  enabled: true,
);

http.Response jsonResponse(Object value, {int status = 200}) => http.Response(
  jsonEncode(value),
  status,
  headers: {'content-type': 'application/json'},
);

final onePixelPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAAXNSR0IArs4c6QAAAARnQU1BAACxjwv8YQUAAAAJcEhZcwAADsMAAA7DAcdvqGQAAAATSURBVBhXY/jPwPCfAQ4aGP4DACFyA34LEZb8AAAAAElFTkSuQmCC',
);

MockClient readabilityClient({
  int firstImageStatus = 200,
  bool badImage = false,
  void Function(Uri)? onRequest,
}) {
  var chapterCalls = 0;
  return MockClient((request) async {
    final uri = request.url;
    onRequest?.call(uri);
    if (uri.host == 'images.zaimanhua.com') {
      if (uri.queryParameters['sign'] == '1' && firstImageStatus != 200) {
        return http.Response('', firstImageStatus);
      }
      return http.Response.bytes(
        badImage ? [1, 2, 3] : onePixelPng,
        200,
        headers: {'content-type': 'image/png'},
      );
    }
    if (uri.path.endsWith('/comic/update/list/0/1')) {
      return jsonResponse({
        'data': [
          {'comic_id': 59627, 'title': '样本'},
        ],
      });
    }
    if (uri.path.endsWith('/comic/detail/59627')) {
      return jsonResponse({
        'errno': 0,
        'data': {
          'data': {
            'comic_id': 59627,
            'title': '样本',
            'chapters': [
              {
                'title': '章节',
                'data': [
                  {'chapter_id': 199426, 'chapter_title': '第一章'},
                ],
              },
            ],
          },
        },
      });
    }
    if (uri.path.endsWith('/comic/chapter/59627/199426')) {
      chapterCalls++;
      return jsonResponse({
        'errno': 0,
        'data': {
          'data': {
            'comic_id': 59627,
            'chapter_id': 199426,
            'picnum': 1,
            'canRead': true,
            'page_url_hd': [
              'https://images.zaimanhua.com/1.png?sign=$chapterCalls&t=123',
            ],
          },
        },
      });
    }
    throw StateError('unexpected URL $uri');
  });
}

void main() {
  setUpAll(sqfliteFfiInit);
  test(
    'local theme selections outrank chart coverage and survive restart',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'paopao-theme-choice-',
      );
      try {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final dbRoot = Directory(p.join(root.path, 'db'));
        final comicsRoot = Directory(p.join(root.path, 'comics'));
        var store = await openAppDatabase(
          databaseRoot: dbRoot,
          comicsRoot: comicsRoot,
          legacyPrefs: prefs,
          factory: databaseFactoryFfi,
        );
        const tags = ['a', 'b', 'c'];
        var sorted = await orderSourceThemes(
          tags,
          sourceId: 'source-1',
          slugOf: (tag) => tag,
          database: store,
          chartCoverage: {'b': 2, 'c': 1},
        );
        expect(sorted, ['b', 'c', 'a']);
        await store.recordThemeSelection('source-1', 'c');
        await store.recordThemeSelection('source-1', 'c');
        expect(await store.themeSelectionCount('source-1', 'c'), 2);
        expect(await store.themeSelectionCount('source-2', 'c'), 0);
        await store.close();
        store = await openAppDatabase(
          databaseRoot: dbRoot,
          comicsRoot: comicsRoot,
          legacyPrefs: prefs,
          factory: databaseFactoryFfi,
        );
        sorted = await orderSourceThemes(
          tags,
          sourceId: 'source-1',
          slugOf: (tag) => tag,
          database: store,
          chartCoverage: {'b': 2, 'c': 1},
        );
        expect(sorted, ['c', 'b', 'a']);
        await store.close();
      } finally {
        await root.delete(recursive: true);
      }
    },
  );
  test(
    'Zaimanhua comic chart keeps source order and rejects duplicate IDs',
    () async {
      var duplicate = false;
      final source = ZaimanhuaSource(
        zaimanhuaConfig,
        client: MockClient((request) async {
          expect(request.url.path, '/app/v1/comic/rank/list');
          expect(request.url.queryParameters['rank_type'], '0');
          expect(request.url.queryParameters['by_time'], '0');
          return jsonResponse({
            'errno': 0,
            'data': [
              {'comic_id': 1, 'title': '作品甲', 'num': 515},
              {'comic_id': duplicate ? 1 : 2, 'title': '作品乙', 'num': 300},
            ],
          });
        }),
      );
      final chart = await source.comicRankTopTen();
      expect(chart.map((item) => item.comic.id), ['1', '2']);
      expect(chart.map((item) => item.rank), [1, 2]);
      expect(chart.first.sourceValue, 515);
      duplicate = true;
      await expectLater(
        source.comicRankTopTen(),
        throwsA(isA<SourceApiException>()),
      );
      source.dispose();
    },
  );
  test(
    'daily chart theme coverage counts distinct comics, not people',
    () async {
      final source = ZaimanhuaSource(
        zaimanhuaConfig,
        client: MockClient(
          (_) async => jsonResponse({
            'errno': 0,
            'data': [
              {'comic_id': 1, 'title': '甲', 'types': '冒险/奇幻'},
              {'comic_id': 2, 'title': '乙', 'types': '冒险/爱情'},
            ],
          }),
        ),
      );
      final counts = await source.dailyChartThemeCoverage();
      expect(counts[4], 2);
      expect(counts[5848], 1);
      expect(counts[8], 1);
      source.dispose();
    },
  );
  test('discovery excludes local, official sample and disabled source', () {
    const local = Comic(id: 'test', title: 'TEST 1-1', sourceId: 'local-zip');
    const sample = Comic(
      id: 'sample',
      title: 'Pepper',
      sourceId: 'peppercarrot-ja',
    );
    const online = Comic(
      id: '59627',
      title: '在线作品',
      sourceId: 'preset-zaimanhua',
    );
    const disabled = Comic(id: 'x', title: '旧源', sourceId: 'disabled-source');
    const disabledConfig = SourceConfiguration(
      id: 'disabled-source',
      type: ConfiguredSourceType.jsonFeed,
      baseUrl: 'https://example.com',
      displayName: '旧源',
      enabled: false,
    );
    expect(
      discoverableOnlineComics(
        [local, sample, online, online, disabled],
        [zaimanhuaConfig, disabledConfig],
      ),
      [online],
    );
  });
  test(
    'verified Zaimanhua theme paginates and maps real filter records',
    () async {
      final pages = <int>[];
      final source = ZaimanhuaSource(
        zaimanhuaConfig,
        client: MockClient((request) async {
          expect(request.url.path, '/app/v1/comic/filter/list');
          expect(request.url.queryParameters['theme'], '4');
          final page = int.parse(request.url.queryParameters['page']!);
          expect(request.url.queryParameters['sortType'], '1');
          pages.add(page);
          return jsonResponse({
            'errno': 0,
            'data': {
              'totalNum': 22,
              'comicList': [
                for (var i = 0; i < (page == 1 ? 20 : 2); i++)
                  {
                    'id': page == 1 ? i + 1 : 21 + i,
                    'name': '作品${page == 1 ? i + 1 : 21 + i}',
                    'cover': 'https://images.zaimanhua.com/$i.jpg',
                  },
              ],
            },
          });
        }),
      );
      expect(ZaimanhuaSource.verifiedThemes.length, 43);
      expect(
        ZaimanhuaSource.verifiedThemes.map((tag) => tag.name),
        containsAll(['冒险', '奇幻', '职场']),
      );
      String? cursor;
      final ids = <String>[];
      do {
        final batch = await source.themeCatalogPage(4, cursor: cursor);
        expect(batch.items.length, lessThanOrEqualTo(10));
        ids.addAll(batch.items.map((comic) => comic.id));
        cursor = batch.nextCursor;
      } while (cursor != null);
      expect(ids.length, 22);
      expect(ids.toSet().length, 22);
      expect(pages, [1, 2]);
      await expectLater(source.themeCatalogPage(999), throwsFormatException);
      await expectLater(
        source.themeCatalogPage(4, sort: SourceCategorySort.sourcePopular),
        throwsA(isA<SourceApiException>()),
      );
      source.dispose();
    },
  );
  test(
    'Zaimanhua publication filter scans source pages and keeps cursor',
    () async {
      final pages = <int>[];
      final source = ZaimanhuaSource(
        zaimanhuaConfig,
        client: MockClient((request) async {
          expect(request.url.queryParameters['status'], '0');
          final page = int.parse(request.url.queryParameters['page']!);
          pages.add(page);
          return jsonResponse({
            'errno': 0,
            'data': {
              'totalNum': 40,
              'comicList': [
                for (var i = 0; i < 20; i++)
                  {
                    'id': (page - 1) * 20 + i + 1,
                    'name': '作品${(page - 1) * 20 + i + 1}',
                    'status': i % 4 == 0 ? '已完结' : '连载中',
                    'cover': 'https://images.zaimanhua.com/$i.jpg',
                  },
              ],
            },
          });
        }),
      );
      final completed = await source.themeCatalogPage(
        4,
        publicationStatus: SourcePublicationStatus.completed,
      );
      expect(completed.items.map((comic) => comic.id), [
        '1',
        '5',
        '9',
        '13',
        '17',
        '21',
        '25',
        '29',
        '33',
        '37',
      ]);
      expect(completed.nextCursor, isNull);
      expect(pages, [1, 2]);
      final first = await source.themeCatalogPage(
        4,
        limit: 4,
        publicationStatus: SourcePublicationStatus.ongoing,
      );
      expect(first.items, hasLength(4));
      final second = await source.themeCatalogPage(
        4,
        cursor: first.nextCursor,
        limit: 4,
        publicationStatus: SourcePublicationStatus.ongoing,
      );
      expect(
        second.items
            .map((comic) => comic.id)
            .toSet()
            .intersection(first.items.map((comic) => comic.id).toSet()),
        isEmpty,
      );
      await expectLater(
        source.themeCatalogPage(
          4,
          cursor: first.nextCursor,
          publicationStatus: SourcePublicationStatus.completed,
        ),
        throwsFormatException,
      );
      source.dispose();
    },
  );
  test('Zaimanhua unthemed publication page uses full update feed', () async {
    final source = ZaimanhuaSource(
      zaimanhuaConfig,
      client: MockClient((request) async {
        final page = int.parse(request.url.pathSegments.last);
        return jsonResponse({
          'errno': 0,
          'data': [
            if (page == 1)
              for (var i = 0; i < 20; i++)
                {
                  'comic_id': i + 1,
                  'id': 0,
                  'title': '作品${i + 1}',
                  'status': i.isEven ? '连载中' : '已完结',
                },
          ],
        });
      }),
    );
    final first = await source.publicationCatalogPage(
      publicationStatus: SourcePublicationStatus.completed,
      limit: 6,
    );
    expect(first.items.map((comic) => comic.id), [
      '2',
      '4',
      '6',
      '8',
      '10',
      '12',
    ]);
    final second = await source.publicationCatalogPage(
      publicationStatus: SourcePublicationStatus.completed,
      cursor: first.nextCursor,
      limit: 6,
    );
    expect(second.items.map((comic) => comic.id), ['14', '16', '18', '20']);
    expect(second.nextCursor, isNull);
    source.dispose();
  });
  test(
    'catalog splits 20 server records into two stable batches of 10',
    () async {
      final requested = <String>[];
      final client = MockClient((request) async {
        requested.add(request.url.path);
        if (request.url.path.endsWith('/1')) {
          return jsonResponse({
            'data': [
              for (var i = 0; i < 20; i++)
                {
                  'comic_id': i == 0 ? 59627 : i + 100,
                  'id': 0,
                  'title': '作品$i',
                  'cover': 'https://example.com/$i.jpg',
                },
            ],
          });
        }
        return jsonResponse({'data': []});
      });
      final source = ZaimanhuaSource(zaimanhuaConfig, client: client);
      final first = await source.catalogPage();
      expect(first.items.length, 10);
      expect(first.items.first.id, '59627');
      expect(first.nextCursor, '1:10');
      final second = await source.catalogPage(cursor: first.nextCursor);
      expect(second.items.length, 10);
      expect(second.nextCursor, '2:0');
      expect(
        second.items
            .map((book) => book.id)
            .toSet()
            .intersection(first.items.map((book) => book.id).toSet()),
        isEmpty,
      );
      final end = await source.catalogPage(cursor: second.nextCursor);
      expect(end.items, isEmpty);
      expect(end.nextCursor, isNull);
      expect(requested.where((path) => path.endsWith('/1')).length, 1);
      source.dispose();
    },
  );

  test('search maps fallback id, detail groups chapters, pages refresh sign', () async {
    var chapterCalls = 0;
    final client = MockClient((request) async {
      final uri = request.url;
      if (uri.path.endsWith('/search/index')) {
        expect(uri.queryParameters['keyword'], '童话般的你');
        expect(uri.queryParameters['size'], '20');
        return jsonResponse({
          'errno': 0,
          'data': {
            'list': [
              {'id': 59627, 'comic_id': 0, 'title': '童话般的你开始了恋爱猛攻'},
            ],
            'page': 1,
            'size': 20,
            'total': 1,
          },
        });
      }
      if (uri.path.endsWith('/comic/detail/59627')) {
        expect(uri.queryParameters['channel'], 'android');
        return jsonResponse({
          'errno': 0,
          'data': {
            'data': {
              'id': 59627,
              'title': '童话般的你开始了恋爱猛攻',
              'cover': 'https://example.com/cover.jpg',
              'description': '  官方作品简介。  ',
              'types': '爱情/奇幻/爱情',
              'chapters': [
                {
                  'title': '连载',
                  'data': [
                    {'chapter_id': 199426, 'chapter_title': '我家的圣诞小姐'},
                  ],
                },
                {
                  'title': '其它',
                  'data': [
                    {'chapter_id': 199425, 'chapter_title': '另一章'},
                  ],
                },
              ],
            },
          },
        });
      }
      if (uri.path.endsWith('/comic/chapter/59627/199426')) {
        chapterCalls++;
        return jsonResponse({
          'errno': 0,
          'data': {
            'data': {
              'comic_id': 59627,
              'chapter_id': 199426,
              'title': '我家的圣诞小姐',
              'picnum': 2,
              'canRead': true,
              'page_url_hd': [
                'https://images.zaimanhua.com/a/1.jpg?sign=$chapterCalls&t=123',
                'https://images.zaimanhua.com/a/2.jpg?sign=$chapterCalls&t=123',
              ],
              'page_url': [
                'https://images.zaimanhua.com/fallback.jpg?sign=x&t=123',
              ],
            },
          },
        });
      }
      throw StateError('unexpected URL $uri');
    });
    final source = ZaimanhuaSource(zaimanhuaConfig, client: client);
    final search = await source.searchPage('童话般的你');
    final comic = search.items.single;
    expect(comic.id, '59627');
    expect(comic.sourceId, zaimanhuaConfig.id);
    final detail = await source.detail(comic);
    expect(detail.cover, 'https://example.com/cover.jpg');
    expect(detail.synopsis, '官方作品简介。');
    expect(detail.tags.map((tag) => tag.name), ['爱情', '奇幻']);
    final chapters = await source.chapters(comic);
    expect(chapters.map((c) => c.id), ['199426', '199425']);
    expect(chapters.map((c) => c.number), [1, 2]);
    final pages = await source.pages(comic, chapters.first);
    expect(pages.length, 2);
    expect(pages.every((page) => !page.local), isTrue);
    expect(pages.first.location, contains('sign=1'));
    final refreshed = await source.refreshPage(comic, chapters.first, 0);
    expect(refreshed.location, contains('sign=2'));
    expect(chapterCalls, 2);
    source.dispose();
  });

  test(
    'chapter_order sorts within each group and keeps extra titles',
    () async {
      const comic = Comic(
        id: '59627',
        title: '样本',
        sourceId: 'preset-zaimanhua',
      );
      final source = ZaimanhuaSource(
        zaimanhuaConfig,
        client: MockClient((request) async {
          expect(request.url.path, endsWith('/comic/detail/59627'));
          return jsonResponse({
            'errno': 0,
            'data': {
              'data': {
                'id': 59627,
                'title': '样本',
                'chapters': [
                  {
                    'title': '连载',
                    'data': [
                      {
                        'chapter_id': 5,
                        'chapter_title': '25话',
                        'chapter_order': 270,
                      },
                      {
                        'chapter_id': 2,
                        'chapter_title': '七夕短篇',
                        'chapter_order': 250,
                      },
                      {
                        'chapter_id': 9,
                        'chapter_title': '24话',
                        'chapter_order': 240,
                      },
                      {
                        'chapter_id': 1,
                        'chapter_title': '夏日短篇',
                        'chapter_order': 260,
                      },
                      {
                        'chapter_id': 7,
                        'chapter_title': '1话',
                        'chapter_order': 10,
                      },
                    ],
                  },
                  {
                    'title': '其它汉化版',
                    'data': [
                      {
                        'chapter_id': 10,
                        'chapter_title': '重要通知',
                        'chapter_order': 650,
                      },
                      {
                        'chapter_id': 3,
                        'chapter_title': '38话',
                        'chapter_order': 460,
                      },
                    ],
                  },
                ],
              },
            },
          });
        }),
      );
      final chapters = await source.chapters(comic);
      expect(chapters.map((chapter) => chapter.id), [
        '7',
        '9',
        '2',
        '1',
        '5',
        '3',
        '10',
      ]);
      expect(chapters.map((chapter) => chapter.title), [
        '1话',
        '24话',
        '七夕短篇',
        '夏日短篇',
        '25话',
        '38话',
        '重要通知',
      ]);
      expect(chapters.map((chapter) => chapter.number), [1, 2, 3, 4, 5, 6, 7]);
      source.dispose();
    },
  );

  test(
    'missing or duplicate chapter_order preserves that group API order',
    () async {
      const comic = Comic(
        id: '59627',
        title: '样本',
        sourceId: 'preset-zaimanhua',
      );
      final source = ZaimanhuaSource(
        zaimanhuaConfig,
        client: MockClient(
          (_) async => jsonResponse({
            'errno': 0,
            'data': {
              'data': {
                'id': 59627,
                'title': '样本',
                'chapters': [
                  {
                    'title': '缺失',
                    'data': [
                      {
                        'chapter_id': 3,
                        'chapter_title': '第三章',
                        'chapter_order': 30,
                      },
                      {'chapter_id': 1, 'chapter_title': '第一章'},
                      {
                        'chapter_id': 2,
                        'chapter_title': '第二章',
                        'chapter_order': 20,
                      },
                    ],
                  },
                  {
                    'title': '重复',
                    'data': [
                      {
                        'chapter_id': 8,
                        'chapter_title': '后章',
                        'chapter_order': 80,
                      },
                      {
                        'chapter_id': 6,
                        'chapter_title': '前章',
                        'chapter_order': 80,
                      },
                    ],
                  },
                  {
                    'title': '有效',
                    'data': [
                      {
                        'chapter_id': 10,
                        'chapter_title': '新章',
                        'chapter_order': 100,
                      },
                      {
                        'chapter_id': 9,
                        'chapter_title': '旧章',
                        'chapter_order': 90,
                      },
                    ],
                  },
                ],
              },
            },
          }),
        ),
      );
      final chapters = await source.chapters(comic);
      expect(chapters.map((chapter) => chapter.id), [
        '3',
        '1',
        '2',
        '8',
        '6',
        '9',
        '10',
      ]);
      expect(chapters.map((chapter) => chapter.number), [1, 2, 3, 4, 5, 6, 7]);
      source.dispose();
    },
  );

  test(
    '75200 duplicate order does not leave all chapters newest first',
    () async {
      const comic = Comic(
        id: '75200',
        title: '魔王城的厨师',
        sourceId: 'preset-zaimanhua',
      );
      final source = ZaimanhuaSource(
        zaimanhuaConfig,
        client: MockClient(
          (_) async => jsonResponse({
            'errno': 0,
            'data': {
              'data': {
                'id': 75200,
                'title': '魔王城的厨师',
                'chapters': [
                  {
                    'title': '连载',
                    'data': [
                      {
                        'chapter_id': 173762,
                        'chapter_title': '18话',
                        'chapter_order': 240,
                      },
                      {
                        'chapter_id': 165055,
                        'chapter_title': '番外附录',
                        'chapter_order': 120,
                      },
                      {
                        'chapter_id': 160093,
                        'chapter_title': '10话',
                        'chapter_order': 120,
                      },
                      {
                        'chapter_id': 154518,
                        'chapter_title': '2话',
                        'chapter_order': 20,
                      },
                      {
                        'chapter_id': 154517,
                        'chapter_title': '1话',
                        'chapter_order': 10,
                      },
                    ],
                  },
                ],
              },
            },
          }),
        ),
      );
      final chapters = await source.chapters(comic);
      expect(chapters.map((chapter) => chapter.title), [
        '1话',
        '2话',
        '番外附录',
        '10话',
        '18话',
      ]);
      expect(chapters.map((chapter) => chapter.number), [1, 2, 3, 4, 5]);
      source.dispose();
    },
  );

  test('75200 detail maps structured types to visible tags', () async {
    const comic = Comic(
      id: '75200',
      title: '魔王城的厨师',
      sourceId: 'preset-zaimanhua',
    );
    final source = ZaimanhuaSource(
      zaimanhuaConfig,
      client: MockClient(
        (_) async => jsonResponse({
          'errno': 0,
          'data': {
            'data': {
              'id': 75200,
              'title': '魔王城的厨师',
              'types': [
                {'tag_id': 8, 'tag_name': '爱情'},
                {'tag_id': 3327, 'tag_name': '美食'},
                {'tag_id': 5806, 'tag_name': '魔幻'},
                {'tag_id': 7568, 'tag_name': '搞笑'},
              ],
            },
          },
        }),
      ),
    );
    final detail = await source.detail(comic);
    expect(detail.tags.map((tag) => tag.name), ['爱情', '美食', '魔幻', '搞笑']);
    source.dispose();
  });

  test(
    '72693 screenshot order places extras using sparse chapter_order',
    () async {
      const comic = Comic(
        id: '72693',
        title: '蘑巫·杂事记',
        sourceId: 'preset-zaimanhua',
      );
      final storyOrder = <(int, String, int)>[
        (146888, '第01话·工作~', 1),
        (146889, '2话', 2),
        (146890, '3话', 3),
        (146891, '4话', 4),
        (146892, '5话', 5),
        (146893, '附加篇·01', 6),
        (146894, '6话', 7),
        (148431, '7话', 8),
        (153190, '附加篇：02', 10),
        (162719, '8话', 12),
        (166748, '9话', 13),
        (168790, '10话', 14),
        (172828, '11话', 15),
        (175461, '附加篇·03', 16),
        (178537, '12话', 17),
        (184171, '13话', 18),
        (196806, '14话', 19),
      ];
      final source = ZaimanhuaSource(
        zaimanhuaConfig,
        client: MockClient((request) async {
          expect(request.url.path, endsWith('/comic/detail/72693'));
          return jsonResponse({
            'errno': 0,
            'data': {
              'data': {
                'id': 72693,
                'title': comic.title,
                'chapters': [
                  {
                    'title': '连载',
                    'data': [
                      for (final chapter in storyOrder.reversed)
                        {
                          'chapter_id': chapter.$1,
                          'chapter_title': chapter.$2,
                          'chapter_order': chapter.$3,
                        },
                    ],
                  },
                ],
              },
            },
          });
        }),
      );
      final chapters = await source.chapters(comic);
      expect(chapters.map((chapter) => chapter.id), [
        for (final entry in storyOrder) '${entry.$1}',
      ]);
      expect(chapters.take(10).map((chapter) => chapter.title), [
        for (final entry in storyOrder.take(10)) entry.$2,
      ]);
      expect(chapters[13].title, '附加篇·03');
      expect(chapters.map((chapter) => chapter.number), [
        for (var index = 1; index <= 17; index++) index,
      ]);
      source.dispose();
    },
  );

  test('search consumes two stable batches from one server response', () async {
    var requests = 0;
    final source = ZaimanhuaSource(
      zaimanhuaConfig,
      client: MockClient((request) async {
        requests++;
        expect(request.url.path, endsWith('/search/index'));
        return jsonResponse({
          'errno': 0,
          'data': {
            'list': [
              for (var i = 1; i <= 20; i++) {'comic_id': i, 'title': '漫画$i'},
            ],
            'page': 1,
            'size': 20,
            'total': 20,
          },
        });
      }),
    );
    final first = await source.searchPage('漫画');
    final second = await source.searchPage('漫画', cursor: first.nextCursor);
    expect(first.items.length, 10);
    expect(second.items.length, 10);
    expect(second.nextCursor, isNull);
    expect(
      first.items
          .map((book) => book.id)
          .toSet()
          .intersection(second.items.map((book) => book.id).toSet()),
      isEmpty,
    );
    expect(requests, 1);
    source.dispose();
  });

  test(
    'business errno and incomplete signed chapter give visible errors',
    () async {
      final client = MockClient((request) async {
        if (request.url.path.contains('/detail/')) {
          return jsonResponse({'errno': 2, 'errmsg': '漫画不存在', 'data': {}});
        }
        return jsonResponse({'errno': 3, 'errmsg': '章节不存在', 'data': {}});
      });
      final source = ZaimanhuaSource(zaimanhuaConfig, client: client);
      const comic = Comic(
        id: '59627',
        title: '样本',
        sourceId: 'preset-zaimanhua',
      );
      const chapter = Chapter(id: '199426', title: '章节', number: 1);
      await expectLater(
        source.chapters(comic),
        throwsA(
          isA<SourceApiException>().having(
            (e) => e.message,
            'message',
            contains('漫画不存在'),
          ),
        ),
      );
      await expectLater(
        source.pages(comic, chapter),
        throwsA(
          isA<SourceApiException>().having(
            (e) => e.message,
            'message',
            contains('章节不存在'),
          ),
        ),
      );
      source.dispose();

      final bad = ZaimanhuaSource(
        zaimanhuaConfig,
        client: MockClient(
          (_) async => jsonResponse({
            'errno': 0,
            'data': {
              'data': {
                'comic_id': 59627,
                'chapter_id': 199426,
                'picnum': 2,
                'canRead': true,
                'page_url_hd': [
                  'https://images.zaimanhua.com/1.jpg?sign=x&t=1',
                ],
              },
            },
          }),
        ),
      );
      await expectLater(
        bad.pages(comic, chapter),
        throwsA(isA<SourceApiException>()),
      );
      bad.dispose();
    },
  );

  test(
    'connection check GETs and decodes a page, then reports HTTP failure',
    () async {
      final requests = <Uri>[];
      final okay = await checkSourceConnection(
        zaimanhuaConfig,
        client: readabilityClient(onRequest: requests.add),
      );
      expect(okay.connected, isTrue);
      expect(okay.message, contains('页图'));
      expect(requests.any((uri) => uri.host == 'images.zaimanhua.com'), isTrue);
      final failed = await checkSourceConnection(
        zaimanhuaConfig,
        client: MockClient((_) async => http.Response('down', 503)),
      );
      expect(failed.connected, isFalse);
      expect(failed.message, contains('503'));
    },
  );
  test('connection check times out instead of holding the spinner', () async {
    final pending = Completer<http.Response>();
    final result = await checkSourceConnection(
      zaimanhuaConfig,
      client: MockClient((_) => pending.future),
      maxDuration: const Duration(milliseconds: 20),
    );
    expect(result.connected, isFalse);
    expect(result.message, contains('超时'));
  });

  test('readability check refreshes an expired signed URL once', () async {
    final requests = <Uri>[];
    final result = await checkSourceConnection(
      zaimanhuaConfig,
      client: readabilityClient(firstImageStatus: 403, onRequest: requests.add),
    );
    expect(result.connected, isTrue);
    final images = requests
        .where((uri) => uri.host == 'images.zaimanhua.com')
        .toList();
    expect(images.map((uri) => uri.queryParameters['sign']), ['1', '2']);
    expect(
      requests
          .where((uri) => uri.path.endsWith('/comic/chapter/59627/199426'))
          .length,
      2,
    );
  });

  test(
    'readability check rejects undecodable image without caching it',
    () async {
      final requests = <Uri>[];
      final result = await checkSourceConnection(
        zaimanhuaConfig,
        client: readabilityClient(badImage: true, onRequest: requests.add),
      );
      expect(result.connected, isFalse);
      expect(result.message, contains('无法完整解码'));
      expect(
        requests.where((uri) => uri.host == 'images.zaimanhua.com').length,
        2,
      );
    },
  );

  test(
    'catalog and detail persist in SQLite but signed chapter URLs do not',
    () async {
      final root = await Directory.systemTemp.createTemp('paopao-source-meta-');
      try {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final databaseRoot = Directory(p.join(root.path, 'database'));
        final comicsRoot = Directory(p.join(root.path, 'comics'));
        var store = await openAppDatabase(
          databaseRoot: databaseRoot,
          comicsRoot: comicsRoot,
          legacyPrefs: prefs,
          factory: databaseFactoryFfi,
        );
        final online = ZaimanhuaSource(
          zaimanhuaConfig,
          database: store,
          client: readabilityClient(),
        );
        final comic = (await online.catalogPage()).items.single;
        expect((await online.chapters(comic)).single.id, '199426');
        const chapter = Chapter(id: '199426', title: '第一章', number: 1);
        expect((await online.pages(comic, chapter)).length, 1);
        online.dispose();
        await store.close();

        store = await openAppDatabase(
          databaseRoot: databaseRoot,
          comicsRoot: comicsRoot,
          legacyPrefs: prefs,
          factory: databaseFactoryFfi,
        );
        final offline = ZaimanhuaSource(
          zaimanhuaConfig,
          database: store,
          client: MockClient(
            (_) async => throw const SocketException('offline'),
          ),
        );
        final restored = (await offline.catalogPage()).items.single;
        expect(restored.id, comic.id);
        expect((await offline.chapters(restored)).single.id, '199426');
        await expectLater(
          offline.pages(restored, chapter),
          throwsA(isA<SocketException>()),
        );
        offline.dispose();
        await store.close();
      } finally {
        await root.delete(recursive: true);
      }
    },
  );

  test(
    'JSON feed protocol reads catalog/detail/pages and ignores script text',
    () async {
      const config = SourceConfiguration(
        id: 'user-feed',
        type: ConfiguredSourceType.jsonFeed,
        baseUrl: 'https://library.example.com/api',
        displayName: '我的来源',
        enabled: true,
      );
      final requests = <String>[];
      final client = MockClient((request) async {
        requests.add(request.url.toString());
        if (request.url.path.endsWith('/catalog')) {
          expect(request.url.queryParameters['limit'], '10');
          return jsonResponse({
            'schemaVersion': 1,
            'items': [
              {
                'id': 'book1',
                'title': '一本书',
                'coverUrl': 'https://library.example.com/cover.jpg',
                '@js': 'throw new Error("never execute")',
              },
            ],
            'nextCursor': null,
          });
        }
        if (request.url.path.endsWith('/comics/book1')) {
          return jsonResponse({
            'schemaVersion': 1,
            'id': 'book1',
            'title': '一本书',
            'chapters': [
              {'id': 'ch1', 'title': '第一章'},
            ],
          });
        }
        return jsonResponse({
          'schemaVersion': 1,
          'comicId': 'book1',
          'chapterId': 'ch1',
          'pages': [
            {'url': 'https://library.example.com/1.jpg'},
            {'url': 'https://library.example.com/2.jpg'},
          ],
        });
      });
      final source = JsonFeedSource(config, client: client);
      final comic = (await source.comics()).single;
      expect((await source.detail(comic)).id, 'book1');
      final chapter = (await source.chapters(comic)).single;
      expect((await source.pages(comic, chapter)).length, 2);
      expect(requests.length, 4);
      source.dispose();
    },
  );

  test(
    'candidate checks decode a real page, isolate failures and reuse success',
    () async {
      const config = SourceConfiguration(
        id: 'user-feed',
        type: ConfiguredSourceType.jsonFeed,
        baseUrl: 'https://library.example.com/api',
        displayName: '我的来源',
        enabled: true,
      );
      var imageGets = 0;
      final source = JsonFeedSource(
        config,
        client: MockClient((request) async {
          final path = request.url.path;
          if (path.endsWith('/comics/good') || path.endsWith('/comics/bad')) {
            final id = path.split('/').last;
            return jsonResponse({
              'schemaVersion': 1,
              'id': id,
              'title': id,
              'chapters': [
                {'id': 'ch1', 'title': '第一章'},
              ],
            });
          }
          if (path.endsWith('/chapters/ch1')) {
            final id = path.contains('/good/') ? 'good' : 'bad';
            return jsonResponse({
              'schemaVersion': 1,
              'comicId': id,
              'chapterId': 'ch1',
              'pages': [
                {'url': 'https://library.example.com/$id.png'},
              ],
            });
          }
          if (path.endsWith('/good.png') || path.endsWith('/bad.png')) {
            imageGets++;
            return http.Response.bytes(
              path.endsWith('/good.png') ? onePixelPng : [1, 2, 3],
              200,
              headers: {'content-type': 'image/png'},
            );
          }
          throw StateError('unexpected URL ${request.url}');
        }),
      );
      const good = Comic(id: 'good', title: '好书', sourceId: 'user-feed');
      const bad = Comic(id: 'bad', title: '坏图', sourceId: 'user-feed');
      final events = <String>[];
      final first = await source.confirmedReadableComics(
        [bad, good],
        onChecked: (comic, status) => events.add('${comic.id}:${status.name}'),
      );
      expect(first.map((comic) => comic.id), ['good']);
      expect(events, contains('good:readable'));
      expect(events, contains('bad:unknown'));
      expect(imageGets, 2);
      expect((await source.confirmedReadableComics([good])).single.id, 'good');
      expect(imageGets, 2);
      source.dispose();
    },
  );

  test('live catalog to chapter and both signed images decode', () async {
    final source = ZaimanhuaSource(zaimanhuaConfig);
    final client = http.Client();
    try {
      final readability = await source.fullReadabilityCheck();
      expect(readability.connected, isTrue, reason: readability.message);
      final catalog = await source.catalogPage();
      final search = await source.searchPage('童话般的你开始了恋爱猛攻');
      final comic = search.items.firstWhere((comic) => comic.id == '59627');
      expect(catalog.items, isNotEmpty);
      final detail = await source.detail(comic);
      expect(detail.id, comic.id);
      final chapters = await source.chapters(comic);
      expect(chapters.length, 74);
      expect(chapters.take(10).map((chapter) => chapter.id), [
        '114732',
        '114733',
        '115263',
        '115352',
        '115764',
        '116987',
        '117572',
        '118013',
        '118768',
        '119273',
      ]);
      expect(chapters.skip(70).map((chapter) => chapter.id), [
        '173541',
        '173542',
        '173593',
        '185326',
      ]);
      expect(chapters.map((chapter) => chapter.number), [
        for (var index = 1; index <= 74; index++) index,
      ]);
      const screenshotComic = Comic(
        id: '72693',
        title: '蘑巫·杂事记',
        sourceId: 'preset-zaimanhua',
      );
      final screenshotChapters = await source.chapters(screenshotComic);
      expect(screenshotChapters.length, 17);
      const chefComic = Comic(
        id: '75200',
        title: '魔王城的厨师',
        sourceId: 'preset-zaimanhua',
      );
      final chefChapters = await source.chapters(chefComic);
      final chefDetail = await source.detail(chefComic);
      expect(chefDetail.tags.map((tag) => tag.name), ['爱情', '美食', '魔幻', '搞笑']);
      expect(chefChapters.length, 36);
      expect(chefChapters.first.title, '1话');
      expect(chefChapters[1].title, '2话');
      expect(chefChapters[10].title, '02卷附录');
      expect(chefChapters[11].title, '二卷附录');
      expect(chefChapters[12].title, '10话');
      expect(chefChapters[34].title, '23.1话');
      expect(chefChapters.last.title, '1卷');
      expect(screenshotChapters.take(10).map((chapter) => chapter.id), [
        '146888',
        '146889',
        '146890',
        '146891',
        '146892',
        '146893',
        '146894',
        '148431',
        '153190',
        '162719',
      ]);
      expect(screenshotChapters.take(10).map((chapter) => chapter.title), [
        '第01话·工作~',
        '2话',
        '3话',
        '4话',
        '5话',
        '附加篇·01',
        '6话',
        '7话',
        '附加篇：02',
        '8话',
      ]);
      expect(screenshotChapters.skip(13).map((chapter) => chapter.id), [
        '175461',
        '178537',
        '184171',
        '196806',
      ]);
      expect(screenshotChapters.map((chapter) => chapter.number), [
        for (var index = 1; index <= 17; index++) index,
      ]);
      expect(screenshotChapters[13].id, '175461');
      expect(screenshotChapters[13].title, '附加篇·03');
      expect(screenshotChapters.last.id, '196806');
      final chapter = chapters.firstWhere((chapter) => chapter.id == '199426');
      final pages = await source.pages(comic, chapter);
      expect(pages.length, 2);
      for (final page in pages) {
        final response = await client
            .get(Uri.parse(page.location))
            .timeout(const Duration(seconds: 30));
        expect(response.statusCode, 200);
        expect(response.headers['content-type'], startsWith('image/jpeg'));
        expect(response.bodyBytes, isNotEmpty);
        final buffer = await ui.ImmutableBuffer.fromUint8List(
          response.bodyBytes,
        );
        final descriptor = await ui.ImageDescriptor.encoded(buffer);
        try {
          expect(descriptor.width, greaterThan(0));
          expect(descriptor.height, greaterThan(0));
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
    } finally {
      source.dispose();
      client.close();
    }
  }, skip: !const bool.fromEnvironment('ZAIMANHUA_LIVE'));
}
