import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:paopao_manga/app_database.dart';
import 'package:paopao_manga/configured_sources.dart';
import 'package:paopao_manga/dm5_source.dart';
import 'package:paopao_manga/dm5_protocol.dart';
import 'package:paopao_manga/manga.dart';

class ControlledDm5Source extends Dm5Source {
  ControlledDm5Source()
    : super(
        const SourceConfiguration(
          id: 'preset-dm5-domestic',
          type: ConfiguredSourceType.dm5Domestic,
          baseUrl: 'https://www.dm5.com',
          displayName: '动漫屋国漫周榜',
          enabled: true,
        ),
      );

  final requests = <String>[];
  final pending = <String, Completer<ComicReadability>>{};
  var active = 0;
  var peak = 0;

  @override
  Future<ComicReadability> comicReadability(Comic comic) {
    requests.add(comic.id);
    active++;
    if (active > peak) peak = active;
    final completer = Completer<ComicReadability>();
    pending[comic.id] = completer;
    return completer.future.whenComplete(() => active--);
  }
}

String packed(int page) {
  final symbols = List<String>.filled(31, '');
  symbols[1] = 'pix';
  symbols[2] = 'var';
  symbols[3] = 'pvalue';
  symbols[4] = 'https';
  symbols[5] = 'cdndm5';
  symbols[6] = '86';
  symbols[7] = '85170';
  symbols[8] = '1509061';
  symbols[9] = '${page}_fixed';
  symbols[10] = 'key';
  final payload =
      '2 1="4://x.5.com/6/7/8";2 a="0123456789abcdef";'
      '2 3=["/9.jpg"];';
  return "eval(function(p,a,c,k,e,d){}('$payload',31,31,'${symbols.join('|')}'.split('|'),0,{}))";
}

void main() {
  setUpAll(sqfliteFfiInit);

  test('193-page chapter resolves the first image before later page requests', () async {
    final requests = <String>[];
    final protocol = Dm5Prototype(
      client: MockClient((request) async {
        final path = request.url.path;
        requests.add(path);
        if (path == '/m1509061/' ||
            RegExp(r'^/m1509061-p\d+/$').hasMatch(path)) {
          return http.Response(
            'DM5_MID=85170; DM5_CID=1509061; DM5_IMAGE_COUNT=193; '
            'DM5_VIEWSIGN="0123456789abcdef"; '
            'DM5_VIEWSIGN_DT="2026-12-29 09:30:00";',
            200,
          );
        }
        if (path == '/m1509061/chapterfun.ashx') {
          return http.Response(
            packed(int.parse(request.url.queryParameters['page']!)),
            200,
          );
        }
        throw StateError('Unexpected request ${request.url}');
      }),
      sourceId: 'dm5-test',
    );
    try {
      const comic = Comic(
        id: '85170',
        title: '测试漫画',
        sourceId: 'dm5-test',
      );
      const chapter = Chapter(id: '1509061', title: '第一话', number: 1);
      final pages = await protocol.pages(comic, chapter);
      expect(pages, hasLength(193));
      expect(requests, ['/m1509061/', '/m1509061/chapterfun.ashx']);
      expect(pages.first.location, contains('/1_fixed.jpg'));
      expect(pages[1], isA<DeferredDm5Page>());
      expect((pages[1] as DeferredDm5Page).pageIndex, 1);
      final next = await protocol.refreshPage(comic, chapter, 1);
      expect(next.location, contains('/2_fixed.jpg'));
      expect(requests, [
        '/m1509061/',
        '/m1509061/chapterfun.ashx',
        '/m1509061-p2/',
        '/m1509061/chapterfun.ashx',
      ]);
    } finally {
      protocol.dispose();
    }
  });

  test('a deferred page failure can retry the same page without refetching all pages', () async {
    var secondAttempts = 0;
    final protocol = Dm5Prototype(
      client: MockClient((request) async {
        final path = request.url.path;
        if (path == '/m1509061-p2/' && secondAttempts++ == 0) {
          return http.Response('temporarily unavailable', 503);
        }
        if (path == '/m1509061/' || path == '/m1509061-p2/') {
          return http.Response(
            'DM5_MID=85170; DM5_CID=1509061; DM5_IMAGE_COUNT=2; '
            'DM5_VIEWSIGN="0123456789abcdef"; '
            'DM5_VIEWSIGN_DT="2026-12-29 09:30:00";',
            200,
          );
        }
        if (path == '/m1509061/chapterfun.ashx') {
          return http.Response(
            packed(int.parse(request.url.queryParameters['page']!)),
            200,
          );
        }
        throw StateError('Unexpected request ${request.url}');
      }),
      sourceId: 'dm5-test',
    );
    try {
      const comic = Comic(id: '85170', title: '测试', sourceId: 'dm5-test');
      const chapter = Chapter(id: '1509061', title: '第一话', number: 1);
      final listed = await protocol.pages(comic, chapter);
      expect(listed.last, isA<DeferredDm5Page>());
      await expectLater(protocol.refreshPage(comic, chapter, 1), throwsFormatException);
      final recovered = await protocol.refreshPage(comic, chapter, 1);
      expect(recovered.location, contains('/2_fixed.jpg'));
      expect(secondAttempts, 2);
    } finally {
      protocol.dispose();
    }
  });

  test(
    'readability checks at most three, emits in order and isolates failure',
    () async {
      final source = ControlledDm5Source();
      final candidates = [
        for (var i = 0; i < 12; i++)
          Comic(id: '$i', title: 'Comic $i', sourceId: source.id),
        const Comic(id: 'other', title: 'Other', sourceId: 'other-source'),
        Comic(id: '0', title: 'Duplicate', sourceId: source.id),
      ];
      final checked = <String>[];
      final result = source.confirmedReadableComics(
        candidates,
        onChecked: (comic, status) => checked.add('${comic.id}:${status.name}'),
      );
      try {
        expect(source.requests, ['0', '1', '2']);
        expect(source.peak, 3);
        source.pending['2']!.complete(ComicReadability.readable);
        await Future<void>.delayed(Duration.zero);
        expect(checked, isEmpty);
        expect(source.requests, ['0', '1', '2', '3']);
      source.pending['1']!.completeError(Exception('bad page'));
        await Future<void>.delayed(Duration.zero);
        expect(checked, isEmpty);
        source.pending['0']!.complete(ComicReadability.readable);
        await Future<void>.delayed(Duration.zero);
        expect(checked, ['0:readable', '1:unknown', '2:readable']);
        for (var i = 3; i < 10; i++) {
          source.pending['$i']!.complete(ComicReadability.readable);
          await Future<void>.delayed(Duration.zero);
        }
        expect((await result).map((comic) => comic.id), [
          '0',
          '2',
          '3',
          '4',
          '5',
          '6',
          '7',
          '8',
          '9',
        ]);
        expect(source.requests, hasLength(10));
        expect(source.peak, 3);
        expect(checked, [
          '0:readable',
          '1:unknown',
          '2:readable',
          for (var i = 3; i < 10; i++) '$i:readable',
        ]);
      } finally {
        source.dispose();
      }
    },
  );

  test(
    'DM5 preset starts enabled and explicit source choice survives restart',
    () async {
      final root = await Directory.systemTemp.createTemp('dm5-source-db-');
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      Future<AppDatabase> openStore() => openAppDatabase(
        databaseRoot: Directory(p.join(root.path, 'db')),
        comicsRoot: Directory(p.join(root.path, 'comics')),
        legacyPrefs: prefs,
        factory: databaseFactoryFfi,
      );
      try {
        var store = await openStore();
        var configs = await store.sourceConfigurations();
        final dm5 = configs.singleWhere((item) => item.id == 'preset-dm5');
        expect(dm5.type, ConfiguredSourceType.dm5);
        expect(dm5.baseUrl, 'https://www.dm5.com');
        expect(dm5.enabled, isTrue);
        await store.updateSourceConfiguration(
          SourceConfiguration(
            id: dm5.id,
            type: dm5.type,
            baseUrl: dm5.baseUrl,
            displayName: '我的动漫目录',
            enabled: false,
          ),
        );
        await store.close();
        store = await openStore();
        configs = await store.sourceConfigurations();
        expect(
          configs.singleWhere((item) => item.id == 'preset-dm5').enabled,
          isFalse,
        );
        expect(
          configs.singleWhere((item) => item.id == 'preset-dm5').displayName,
          '我的动漫目录',
        );
        expect(
          configs
              .singleWhere((item) => item.id == 'preset-dm5-domestic')
              .enabled,
          isTrue,
        );
        await store.setSourceEnabled(dm5.id, true);
        await store.close();
        store = await openStore();
        expect(
          (await store.sourceConfigurations())
              .singleWhere((item) => item.id == 'preset-dm5')
              .enabled,
          isTrue,
        );
        await store.close();
      } finally {
        await root.delete(recursive: true);
      }
    },
  );

  test('source factory paginates catalog, full read check decodes first image', () async {
    final pngImage = await createTestImage();
    final png = (await pngImage.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
    pngImage.dispose();
    final requests = <String>[];
    final client = MockClient((request) async {
      requests.add(request.url.toString());
      final path = request.url.path;
      if (path == '/manhua-rank/') {
        return http.Response(
          '''<ul class="mh-list top-cat">
          ${[for (var i = 0; i < 12; i++) '<li><div class="mh-item horizontal"><p class="mh-cover" '
                'style="background-image: url(https://mh.cdndm5.com/86/${85170 + i}/cover.jpg)"></p>'
                '<h2 class="title"><a href="/manhua-book$i/">作品$i</a></h2></div></li>'].join()}
          </ul>''',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }
      if (path == '/manhua-jpkr/') {
        return http.Response(
          '''<ul class="mh-list col7">
          ${[for (var i = 0; i < 12; i++) '<li><div class="mh-item mh-card-wrap"><p class="mh-cover" '
                'style="background-image: url(https://mh.cdndm5.com/86/${85170 + i}/cover.jpg)"></p>'
                '<h2 class="title"><a href="/manhua-book$i/">作品$i</a></h2></div></li>'].join()}
          </ul>''',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }
      if (path == '/manhua-book0/') {
        return http.Response(
          '''DM5_COMIC_MID=85170;
          <a class="chapter-item" href="/m1509061/" title="第1话">开始阅读</a>
          <div id="chapterlistload"><ul class="detail-list-select">
            <li><a href="/m1509062/">第2话</a></li>
            <li><a href="/m1509061/">第1话</a></li>
          </ul></div>''',
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      }
      if (path == '/m1509061/' || path == '/m1509061-p2/') {
        return http.Response('''DM5_MID=85170; DM5_CID=1509061;
          DM5_IMAGE_COUNT=2; DM5_VIEWSIGN="0123456789abcdef";
          DM5_VIEWSIGN_DT="2026-12-29 09:30:00";''', 200);
      }
      if (path == '/m1509061/chapterfun.ashx') {
        expect(request.headers['Referer'], contains('m1509061'));
        return http.Response(
          packed(int.parse(request.url.queryParameters['page']!)),
          200,
        );
      }
      if (request.url.host == 'x.cdndm5.com') {
        expect(request.headers['Referer'], contains('m1509061'));
        return http.Response.bytes(
          png,
          200,
          headers: {'content-type': 'image/png'},
        );
      }
      return http.Response('unavailable', 503);
    });
    const config = SourceConfiguration(
      id: 'preset-dm5',
      type: ConfiguredSourceType.dm5,
      baseUrl: 'https://www.dm5.com',
      displayName: 'DM5 日漫榜（实验）',
      enabled: true,
    );
    final source = sourceFromConfiguration(config, client: client) as Dm5Source;
    try {
      final first = await source.catalogPage();
      expect(first.items, hasLength(10));
      expect(first.nextCursor, '1:10');
      final second = await source.catalogPage(cursor: first.nextCursor);
      expect(second.items, hasLength(2));
      expect(second.nextCursor, isNull);
      final top = await source.rankPage();
      expect(top.items, hasLength(10));
      expect(top.items.first.rank, 1);
      expect(top.nextCursor, '10');
      final chapters = await source.chapters(first.items.first);
      expect(chapters.map((item) => item.id), ['1509061', '1509062']);
      final chapterPages = await source.pages(first.items.first, chapters.first);
      expect(chapterPages, hasLength(2));
      expect(chapterPages.first.location, contains('/1_fixed.jpg'));
      expect(chapterPages.last, isA<DeferredDm5Page>());
      final secondPage = await source.refreshPage(
        first.items.first,
        chapters.first,
        1,
      );
      expect(secondPage.location, contains('/2_fixed.jpg'));
      final result = await source.fullReadabilityCheck();
      expect(result.connected, isTrue);
      expect(
        requests.any((value) => value.contains('chapterfun.ashx')),
        isTrue,
      );
      expect(requests.any((value) => value.contains('x.cdndm5.com')), isTrue);
    } finally {
      source.dispose();
    }
  });

  test('a failed chart request can be retried on the same source', () async {
    var attempts = 0;
    final client = MockClient((request) async {
      attempts++;
      if (attempts == 1) return http.Response('temporary failure', 503);
      return http.Response.bytes(
        utf8.encode(
          '''<ul class="mh-list top-cat"><li><div class="mh-item horizontal">
        <p class="mh-cover" style="background-image: url(https://mh.cdndm5.com/86/85170/cover.jpg)"></p>
        <h2 class="title"><a href="/manhua-book0/">作品</a></h2>
        </div></li></ul>''',
        ),
        200,
      );
    });
    const config = SourceConfiguration(
      id: 'preset-dm5',
      type: ConfiguredSourceType.dm5,
      baseUrl: 'https://www.dm5.com',
      displayName: '动漫屋',
      enabled: true,
    );
    final source = sourceFromConfiguration(config, client: client) as Dm5Source;
    try {
      await expectLater(source.rankPage(), throwsFormatException);
      expect((await source.rankPage()).items, hasLength(1));
      expect(attempts, 2);
    } finally {
      source.dispose();
    }
  });

  test('domestic and Japanese weekly charts stay separate', () async {
    final chartTypes = <String>[];
    final client = MockClient((request) async {
      chartTypes.add(request.url.queryParameters['t'] ?? '');
      final domestic = request.url.queryParameters['t'] == '1';
      final id = domestic ? '33771' : '85170';
      final title = domestic ? '妖神记' : '日漫样本';
      return http.Response.bytes(
        utf8.encode(
          '''<ul class="mh-list top-cat"><li><div class="mh-item horizontal">
        <p class="mh-cover" style="background-image: url(https://mh.cdndm5.com/86/$id/cover.jpg)"></p>
        <h2 class="title"><a href="/manhua-chart$id/">$title</a></h2>
        </div></li></ul>''',
        ),
        200,
      );
    });
    final domestic = sourceFromConfiguration(
      const SourceConfiguration(
        id: 'preset-dm5-domestic',
        type: ConfiguredSourceType.dm5Domestic,
        baseUrl: 'https://www.dm5.com',
        displayName: '动漫屋国漫周榜',
        enabled: true,
      ),
      client: client,
    );
    final japanese = sourceFromConfiguration(
      const SourceConfiguration(
        id: 'preset-dm5',
        type: ConfiguredSourceType.dm5,
        baseUrl: 'https://www.dm5.com',
        displayName: '动漫屋日漫周榜',
        enabled: true,
      ),
      client: client,
    );
    try {
      final domesticComic = (await domestic.rankPage()).items.single.comic;
      final japaneseComic = (await japanese.rankPage()).items.single.comic;
      expect(domesticComic.title, '妖神记');
      expect(domesticComic.sourceId, 'preset-dm5-domestic');
      expect(japaneseComic.sourceId, 'preset-dm5');
      expect(chartTypes, ['1', '2']);
    } finally {
      domestic.dispose();
      japanese.dispose();
    }
  });

  test('domestic directory advances website pages in batches of ten', () async {
    final paths = <String>[];
    final client = MockClient((request) async {
      paths.add(request.url.path);
      final second = request.url.path == '/manhua-china-p2/';
      final start = second ? 70 : 0;
      final count = second ? 3 : 70;
      return http.Response.bytes(
        utf8.encode('''
        ${second ? '' : '<div class="page-pagination"><a href="/manhua-china-p2/">2</a></div>'}
        <ul class="mh-list col7">
        ${[for (var i = start; i < start + count; i++) '<li><div class="mh-item mh-card-wrap">'
              '<p class="mh-cover" style="background-image: url(https://mh.cdndm5.com/86/${10000 + i}/cover.jpg)"></p>'
              '<h2 class="title"><a href="/manhua-domestic$i/">国漫$i</a></h2>'
              '</div></li>'].join()}
        </ul>'''),
        200,
      );
    });
    final source = sourceFromConfiguration(
      const SourceConfiguration(
        id: 'preset-dm5-domestic',
        type: ConfiguredSourceType.dm5Domestic,
        baseUrl: 'https://www.dm5.com',
        displayName: '动漫屋国漫周榜',
        enabled: true,
      ),
      client: client,
    );
    try {
      String? cursor;
      final seen = <String>[];
      do {
        final batch = await source.catalogPage(cursor: cursor);
        expect(batch.items.length, lessThanOrEqualTo(10));
        seen.addAll(batch.items.map((item) => item.id));
        cursor = batch.nextCursor;
      } while (cursor != null);
      expect(seen, hasLength(73));
      expect(seen.toSet(), hasLength(73));
      expect(paths, ['/manhua-china/', '/manhua-china-p2/']);
    } finally {
      source.dispose();
    }
  });

  test(
    'live domestic chart first work opens its first chapter and decodes page',
    () async {
      const config = SourceConfiguration(
        id: 'preset-dm5-domestic',
        type: ConfiguredSourceType.dm5Domestic,
        baseUrl: 'https://www.dm5.com',
        displayName: '动漫屋国漫周榜',
        enabled: true,
      );
      final source = Dm5Prototype(sourceId: config.id, chartType: 1);
      try {
        final first = (await source.comics()).first;
        expect(first.title, '妖神记');
        final chapters = await source.chapters(first);
        expect(chapters, isNotEmpty);
        expect(chapters.first.id, '426475');
        final page = await source.refreshPage(first, chapters.first, 0);
        await source.verifyImage(page);
      } finally {
        source.dispose();
      }
    },
    skip: !const bool.fromEnvironment('DM5_DOMESTIC_LIVE'),
  );

  test('live DM5 regional directory reaches its second web page', () async {
    final source = Dm5Source(
      const SourceConfiguration(
        id: 'preset-dm5-domestic',
        type: ConfiguredSourceType.dm5Domestic,
        baseUrl: 'https://www.dm5.com',
        displayName: '动漫屋国漫周榜',
        enabled: true,
      ),
    );
    try {
      String? cursor;
      final ids = <String>{};
      for (var batch = 0; batch < 8; batch++) {
        final page = await source.catalogPage(cursor: cursor);
        expect(page.items.length, lessThanOrEqualTo(10));
        ids.addAll(page.items.map((item) => item.id));
        cursor = page.nextCursor;
      }
      expect(ids.length, greaterThan(70));
    } finally {
      source.dispose();
    }
  }, skip: !const bool.fromEnvironment('DM5_DIRECTORY_LIVE'));
}
