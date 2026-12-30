import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:paopao_manga/app_database.dart';
import 'package:paopao_manga/configured_sources.dart';
import 'package:paopao_manga/dm5_protocol.dart';
import 'package:paopao_manga/manga.dart';
import 'package:paopao_manga/online_page_cache.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const config = SourceConfiguration(
  id: 'test-online',
  type: ConfiguredSourceType.jsonFeed,
  baseUrl: 'https://library.example.com/api',
  displayName: '测试来源',
  enabled: true,
);
const comic = Comic(id: 'book', title: '测试书', sourceId: 'test-online');
const chapter = Chapter(id: 'chapter', title: '第一章', number: 1);
ComicPage page(int index, {String sign = 'old'}) => ComicPage.withHeaders(
  'https://images.example.com/$index.webp?sign=$sign&t=123',
  const {'Referer': 'https://library.example.com/book/chapter'},
);

void main() {
  late Uint8List png;
  setUpAll(() async {
    sqfliteFfiInit();
    final image = await createTestImage();
    png = (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
        .asUint8List();
    image.dispose();
  });

  Future<({Directory root, AppDatabase store, JsonFeedSource source})>
  fixture() async {
    SharedPreferences.setMockInitialValues({});
    final root = await Directory.systemTemp.createTemp('paopao-online-cache-');
    final store = await openAppDatabase(
      databaseRoot: Directory(p.join(root.path, 'db')),
      comicsRoot: Directory(p.join(root.path, 'comics')),
      legacyPrefs: await SharedPreferences.getInstance(),
      factory: databaseFactoryFfi,
    );
    return (
      root: root,
      store: store,
      source: JsonFeedSource(
        config,
        client: MockClient(
          (_) async => http.Response('source is not requested by cache', 500),
        ),
      ),
    );
  }

  test('deferred DM5 marker cannot be downloaded or stored as a page', () async {
    final setup = await fixture();
    addTearDown(() async {
      setup.source.dispose();
      await setup.store.close();
      await setup.root.delete(recursive: true);
    });
    var downloads = 0;
    final cacheRoot = Directory(p.join(setup.root.path, 'online'));
    final cache = OnlineChapterPageCache(
      cacheRoot,
      database: setup.store,
      client: MockClient((_) async {
        downloads++;
        return http.Response.bytes(png, 200, headers: {'content-type': 'image/png'});
      }),
    );
    addTearDown(cache.dispose);
    expect(
      () => cache.resolve(
        source: setup.source,
        comic: comic,
        chapter: chapter,
        pageIndex: 1,
        page: const DeferredDm5Page('chapter', 1),
      ),
      throwsFormatException,
    );
    expect(downloads, 0);
    expect(await setup.store.readOnlinePageCacheIndex(cacheRoot), isEmpty);
  });

  test('signed URL rotation hits verified local page after restart', () async {
    final setup = await fixture();
    var requests = 0;
    final cacheRoot = Directory(p.join(setup.root.path, 'online-page-cache'));
    var cache = OnlineChapterPageCache(
      cacheRoot,
      database: setup.store,
      client: MockClient((request) async {
        requests++;
        expect(
          request.headers['Referer'],
          'https://library.example.com/book/chapter',
        );
        return http.Response.bytes(
          png,
          200,
          headers: {'content-type': 'image/webp'},
        );
      }),
    );
    try {
      final first = await cache.resolve(
        source: setup.source,
        comic: comic,
        chapter: chapter,
        pageIndex: 0,
        page: page(0),
      );
      expect(first.local, isTrue);
      expect(await File(first.location).readAsBytes(), png);
      cache.dispose();
      cache = OnlineChapterPageCache(
        cacheRoot,
        database: setup.store,
        client: MockClient(
          (_) async => throw StateError('offline cache must be used'),
        ),
      );
      final restored = await cache.resolve(
        source: setup.source,
        comic: comic,
        chapter: chapter,
        pageIndex: 0,
        page: page(0, sign: 'fresh'),
      );
      expect(restored.local, isTrue);
      expect(restored.location, first.location);
      expect(requests, 1);
      expect((await setup.store.readOnlinePageCacheIndex(cacheRoot)).length, 1);
      await cache.clearOnlineCache();
      expect(await File(restored.location).exists(), isFalse);
      await expectLater(
        cache.resolve(
          source: setup.source,
          comic: comic,
          chapter: chapter,
          pageIndex: 0,
          page: page(0, sign: 'newer'),
        ),
        throwsStateError,
      );
    } finally {
      cache.dispose();
      setup.source.dispose();
      await setup.store.close();
      await setup.root.delete(recursive: true);
    }
  });

  test(
    'prefetch limit two, corrupt bytes redownload, clear removes index',
    () async {
      final setup = await fixture();
      var requests = 0;
      final cacheRoot = Directory(p.join(setup.root.path, 'online-page-cache'));
      final cache = OnlineChapterPageCache(
        cacheRoot,
        database: setup.store,
        maxBytes: png.length * 2,
        client: MockClient((_) async {
          requests++;
          return http.Response.bytes(
            png,
            200,
            headers: {'content-type': 'image/png'},
          );
        }),
      );
      try {
        await cache.prefetch(
          source: setup.source,
          comic: comic,
          chapter: chapter,
          pages: [page(0), page(1), page(2)],
          startIndex: 0,
          limit: 2,
        );
        expect(requests, 2);
        final first = await cache.resolve(
          source: setup.source,
          comic: comic,
          chapter: chapter,
          pageIndex: 0,
          page: page(0),
        );
        await File(first.location).writeAsBytes([1, 2, 3], flush: true);
        final fixed = await cache.resolve(
          source: setup.source,
          comic: comic,
          chapter: chapter,
          pageIndex: 0,
          page: page(0),
        );
        expect(await File(fixed.location).readAsBytes(), png);
        expect(requests, 3);
        await cache.clearOnlineCache();
        expect(await setup.store.readOnlinePageCacheIndex(cacheRoot), isEmpty);
        expect(await File(fixed.location).exists(), isFalse);
      } finally {
        cache.dispose();
        setup.source.dispose();
        await setup.store.close();
        await setup.root.delete(recursive: true);
      }
    },
  );

  test('clear during an in-flight download cannot repopulate cache', () async {
    final setup = await fixture();
    final requested = Completer<void>();
    final response = Completer<http.Response>();
    final cacheRoot = Directory(p.join(setup.root.path, 'online-page-cache'));
    final cache = OnlineChapterPageCache(
      cacheRoot,
      database: setup.store,
      client: MockClient((_) async {
        requested.complete();
        return response.future;
      }),
    );
    try {
      final loading = cache.resolve(
        source: setup.source,
        comic: comic,
        chapter: chapter,
        pageIndex: 0,
        page: page(0),
      );
      await requested.future;
      await cache.clearOnlineCache();
      response.complete(
        http.Response.bytes(png, 200, headers: {'content-type': 'image/png'}),
      );
      await expectLater(loading, throwsStateError);
      expect(await setup.store.readOnlinePageCacheIndex(cacheRoot), isEmpty);
    } finally {
      cache.dispose();
      setup.source.dispose();
      await setup.store.close();
      await setup.root.delete(recursive: true);
    }
  });

  test(
    'fifteen-page chapter bounds prefetch and preserves viewed page',
    () async {
      final setup = await fixture();
      final cacheRoot = Directory(p.join(setup.root.path, 'online-page-cache'));
      final requests = <int>[];
      var active = 0;
      var peakActive = 0;
      final cache = OnlineChapterPageCache(
        cacheRoot,
        database: setup.store,
        maxBytes: png.length * 4,
        client: MockClient((request) async {
          requests.add(
            int.parse(request.url.pathSegments.last.split('.').first),
          );
          active++;
          if (active > peakActive) peakActive = active;
          await Future<void>.delayed(const Duration(milliseconds: 5));
          active--;
          return http.Response.bytes(
            png,
            200,
            headers: {'content-type': 'image/png'},
          );
        }),
      );
      try {
        final viewed = await cache.resolve(
          source: setup.source,
          comic: comic,
          chapter: chapter,
          pageIndex: 0,
          page: page(0),
        );
        await cache.prefetch(
          source: setup.source,
          comic: comic,
          chapter: chapter,
          pages: [for (var index = 0; index < 15; index++) page(index)],
          startIndex: 1,
          limit: 15,
        );
        expect(requests, [0, 1, 2, 3, 4, 5, 6]);
        expect(peakActive, lessThanOrEqualTo(2));
        expect(await cache.usedBytes, lessThanOrEqualTo(png.length * 4));
        expect(await File(viewed.location).exists(), isTrue);
      } finally {
        cache.dispose();
        setup.source.dispose();
        await setup.store.close();
        await setup.root.delete(recursive: true);
      }
    },
  );

  test('fifteen read pages retain latest ten across offline reverse', () async {
    final setup = await fixture();
    final cacheRoot = Directory(p.join(setup.root.path, 'online-page-cache'));
    var requests = 0;
    var cache = OnlineChapterPageCache(
      cacheRoot,
      database: setup.store,
      maxBytes: png.length * 10,
      client: MockClient((_) async {
        requests++;
        return http.Response.bytes(
          png,
          200,
          headers: {'content-type': 'image/png'},
        );
      }),
    );
    try {
      for (var index = 0; index < 15; index++) {
        await cache.resolve(
          source: setup.source,
          comic: comic,
          chapter: chapter,
          pageIndex: index,
          page: page(index),
        );
      }
      expect(requests, 15);
      await cache.prefetch(
        source: setup.source,
        comic: comic,
        chapter: chapter,
        pages: [for (var index = 0; index < 21; index++) page(index)],
        startIndex: 15,
        limit: 6,
      );
      expect(requests, 21);
      cache.dispose();
      cache = OnlineChapterPageCache(
        cacheRoot,
        database: setup.store,
        maxBytes: png.length * 10,
        client: MockClient((_) async => throw StateError('offline request')),
      );
      for (var index = 14; index >= 5; index--) {
        final cached = await cache.resolve(
          source: setup.source,
          comic: comic,
          chapter: chapter,
          pageIndex: index,
          page: page(index, sign: 'rotated'),
        );
        expect(cached.local, isTrue);
      }
      expect(await cache.usedBytes, lessThanOrEqualTo(png.length * 10));
    } finally {
      cache.dispose();
      setup.source.dispose();
      await setup.store.close();
      await setup.root.delete(recursive: true);
    }
  });
}
