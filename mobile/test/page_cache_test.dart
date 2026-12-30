import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:paopao_manga/manga.dart';
import 'package:paopao_manga/page_cache.dart';

const comic = Comic(
  id: 'peppercarrot',
  title: '官方日文样本',
  sourceId: 'peppercarrot-ja',
);
late Uint8List png;

ComicPage page(int number) => ComicPage(
  'https://www.peppercarrot.com/0_sources/ep01_Potion-of-Flight/low-res/ja_Page_P${number.toString().padLeft(2, '0')}.png',
);

http.Response imageResponse() =>
    http.Response.bytes(png, 200, headers: {'content-type': 'image/png'});

void main() {
  setUpAll(() async {
    final image = await createTestImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    png = data!.buffer.asUint8List();
    image.dispose();
  });

  test(
    'only official online pages use the disk cache; local ZIP is unchanged',
    () async {
      final root = await Directory.systemTemp.createTemp('paopao-page-cache-');
      try {
        var calls = 0;
        final cache = OfficialPageCache(
          root,
          client: MockClient((_) async {
            calls++;
            return imageResponse();
          }),
        );
        const local = ComicPage('private/book/00001.png', local: true);
        expect(identical(await cache.resolve(comic, local), local), isTrue);
        const otherComic = Comic(
          id: 'other',
          title: '未接入',
          sourceId: 'unknown',
        );
        final other = page(0);
        expect(
          identical(await cache.resolve(otherComic, other), other),
          isTrue,
        );
        const external = ComicPage(
          'https://example.com/0_sources/ep01_Potion-of-Flight/low-res/ja_Page_P00.png',
        );
        expect(
          identical(await cache.resolve(comic, external), external),
          isTrue,
        );
        expect(calls, 0);
        expect(await root.list().toList(), isEmpty);
        cache.dispose();
      } finally {
        await root.delete(recursive: true);
      }
    },
  );

  test(
    'same URL requests share one download and restart serves offline',
    () async {
      final root = await Directory.systemTemp.createTemp('paopao-page-cache-');
      try {
        var calls = 0;
        final response = Completer<http.Response>();
        final cache = OfficialPageCache(
          root,
          client: MockClient((_) {
            calls++;
            return response.future;
          }),
        );
        final first = cache.resolve(comic, page(0));
        final second = cache.resolve(comic, page(0));
        expect(identical(first, second), isTrue);
        response.complete(imageResponse());
        final cached = await first;
        expect(await second, cached);
        expect(calls, 1);
        expect(cached.local, isTrue);
        expect(await File(cached.location).readAsBytes(), png);
        expect(await cache.usedBytes, png.length);
        cache.dispose();

        final offline = OfficialPageCache(
          root,
          client: MockClient((_) async {
            throw const SocketException('offline');
          }),
        );
        final reopened = await offline.resolve(comic, page(0));
        expect(reopened.local, isTrue);
        expect(await File(reopened.location).readAsBytes(), png);
        offline.dispose();
      } finally {
        await root.delete(recursive: true);
      }
    },
  );

  test(
    'failed response and invalid image leave no cached file, retry recovers',
    () async {
      final root = await Directory.systemTemp.createTemp('paopao-page-cache-');
      try {
        var mode = 0;
        final cache = OfficialPageCache(
          root,
          client: MockClient((_) async {
            mode++;
            if (mode == 1) return http.Response('offline', 503);
            if (mode == 2) {
              return http.Response.bytes(
                [1, 2, 3, 4],
                200,
                headers: {'content-type': 'image/png'},
              );
            }
            return imageResponse();
          }),
        );
        await expectLater(
          cache.resolve(comic, page(0)),
          throwsA(isA<HttpException>()),
        );
        await expectLater(
          cache.resolve(comic, page(0)),
          throwsA(isA<Exception>()),
        );
        expect(await cache.usedBytes, 0);
        expect(
          (await root.list().toList()).whereType<File>().where(
            (file) => file.path.endsWith('.img') || file.path.endsWith('.part'),
          ),
          isEmpty,
        );
        expect((await cache.resolve(comic, page(0))).local, isTrue);
        expect(mode, 3);
        cache.dispose();
      } finally {
        await root.delete(recursive: true);
      }
    },
  );

  test(
    'LRU capacity evicts old pages and invalidate removes one page',
    () async {
      final root = await Directory.systemTemp.createTemp('paopao-page-cache-');
      try {
        var calls = 0;
        final cache = OfficialPageCache(
          root,
          maxBytes: png.length * 2,
          client: MockClient((_) async {
            calls++;
            return imageResponse();
          }),
        );
        await cache.resolve(comic, page(0));
        final second = await cache.resolve(comic, page(1));
        await cache.resolve(
          comic,
          page(0),
        ); // Refresh the first page's LRU position.
        await cache.resolve(comic, page(2));
        expect(await cache.usedBytes, png.length * 2);
        expect(await File(second.location).exists(), isFalse);
        expect(calls, 3);
        await cache.invalidate(comic, page(0));
        expect(await cache.usedBytes, png.length);
        cache.dispose();

        final offline = OfficialPageCache(
          root,
          maxBytes: png.length * 2,
          client: MockClient(
            (_) async => throw const SocketException('offline'),
          ),
        );
        expect((await offline.resolve(comic, page(2))).local, isTrue);
        await expectLater(
          offline.resolve(comic, page(0)),
          throwsA(isA<SocketException>()),
        );
        offline.dispose();
      } finally {
        await root.delete(recursive: true);
      }
    },
  );

  test('prefetch downloads at most two eligible neighbor pages', () async {
    final root = await Directory.systemTemp.createTemp('paopao-page-cache-');
    try {
      final requested = <String>[];
      final cache = OfficialPageCache(
        root,
        client: MockClient((request) async {
          requested.add(request.url.toString());
          return imageResponse();
        }),
      );
      await cache.prefetch(comic, [page(0), page(1), page(2)], limit: 10);
      expect(requested, [page(0).location, page(1).location]);
      expect(await cache.usedBytes, png.length * 2);
      cache.dispose();
    } finally {
      await root.delete(recursive: true);
    }
  });

  test(
    'corrupted cached file is replaced; a stalled request times out cleanly',
    () async {
      final root = await Directory.systemTemp.createTemp('paopao-page-cache-');
      try {
        var calls = 0;
        final cache = OfficialPageCache(
          root,
          client: MockClient((_) async {
            calls++;
            return imageResponse();
          }),
        );
        final cached = await cache.resolve(comic, page(0));
        await File(cached.location).writeAsBytes([1, 2, 3, 4]);
        final repaired = await cache.resolve(comic, page(0));
        expect(await File(repaired.location).readAsBytes(), png);
        expect(calls, 2);
        cache.dispose();

        final stalled = OfficialPageCache(
          root,
          requestTimeout: const Duration(milliseconds: 30),
          client: MockClient((_) => Completer<http.Response>().future),
        );
        await expectLater(
          stalled.resolve(comic, page(1)),
          throwsA(isA<TimeoutException>()),
        );
        expect(await stalled.usedBytes, png.length);
        expect(
          (await root.list().toList()).whereType<File>().where(
            (file) => file.path.endsWith('.part'),
          ),
          isEmpty,
        );
        stalled.dispose();
      } finally {
        await root.delete(recursive: true);
      }
    },
  );

  test('restart offline reads saved chapter metadata and its cached image', () async {
    final root = await Directory.systemTemp.createTemp(
      'paopao-offline-reader-',
    );
    try {
      const chapterId = 'ep01_Potion-of-Flight';
      const chapterUrl =
          'https://www.peppercarrot.com/ja/webcomic/$chapterId.html';
      final metadata = Directory('${root.path}/metadata');
      final imageRoot = Directory('${root.path}/images');
      final onlineSource = PepperCarrotSource(
        metadataRoot: metadata,
        fetchHtml: (url) async => url == PepperCarrotSource.catalog
            ? '<figure class="thumbnail"><figcaption><a href="$chapterUrl">第一章</a></figcaption></figure>'
            : '''
              <div class="translacredit">翻訳: guruguru.</div>
              <div class="webcomic-page"><img src="${page(0).location}"></div>
              <div class="webcomic-page"><img src="${page(1).location}"></div>
            ''',
      );
      final onlineComic = (await onlineSource.comics()).single;
      final onlineChapter = (await onlineSource.chapters(onlineComic)).single;
      final onlinePages = await onlineSource.pages(onlineComic, onlineChapter);
      final onlineCache = OfficialPageCache(
        imageRoot,
        client: MockClient((_) async => imageResponse()),
      );
      await onlineCache.resolve(onlineComic, onlinePages.first);
      onlineCache.dispose();

      final offlineSource = PepperCarrotSource(
        metadataRoot: metadata,
        fetchHtml: (_) async => throw const SocketException('offline'),
      );
      final offlineComic = (await offlineSource.comics()).single;
      final offlineChapter = (await offlineSource.chapters(offlineComic))
          .single;
      final offlinePages = await offlineSource.pages(
        offlineComic,
        offlineChapter,
      );
      final offlineCache = OfficialPageCache(
        imageRoot,
        client: MockClient((_) async => throw const SocketException('offline')),
      );
      final opened = await offlineCache.resolve(
        offlineComic,
        offlinePages.first,
      );
      expect(opened.local, isTrue);
      expect(await File(opened.location).readAsBytes(), png);
      expect(offlineSource.chapterCredits(offlineChapter), '翻訳: guruguru.');
      offlineCache.dispose();
    } finally {
      await root.delete(recursive: true);
    }
  });
}
