import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:paopao_manga/app_database.dart';
import 'package:paopao_manga/licensed_excerpt.dart';
import 'package:paopao_manga/manga.dart';
import 'package:paopao_manga/page_cache.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const comic = Comic(
  id: 'peppercarrot',
  title: '官方日文样本',
  sourceId: 'peppercarrot-ja',
);

ComicPage page(int number) => ComicPage(
  'https://www.peppercarrot.com/0_sources/ep01_Potion-of-Flight/low-res/ja_Page_P${number.toString().padLeft(2, '0')}.png',
);

Future<AppDatabase> openStore(Directory temp) => openAppDatabase(
  databaseRoot: Directory(p.join(temp.path, 'database')),
  comicsRoot: Directory(p.join(temp.path, 'comics')),
  factory: databaseFactoryFfi,
);

void main() {
  late Uint8List png;
  setUpAll(() async {
    sqfliteFfiInit();
    SharedPreferences.setMockInitialValues({});
    final image = await createTestImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    png = data!.buffer.asUint8List();
    image.dispose();
  });

  test(
    'old JSON index migrates to SQLite; offline page survives restart',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'paopao-cache-upgrade-',
      );
      try {
        final root = Directory(p.join(temp.path, 'images'));
        await root.create();
        final url = page(1).location;
        final name = '${sha256.convert(utf8.encode(url))}.img';
        await File(p.join(root.path, name)).writeAsBytes(png);
        final jsonIndex = File(p.join(root.path, 'index.json'));
        await jsonIndex.writeAsString(
          jsonEncode({
            'version': 1,
            'entries': {
              url: {
                'size': png.length,
                'sha256': sha256.convert(png).toString(),
                'access': 10,
              },
            },
          }),
        );
        var store = await openStore(temp);
        var cache = OfficialPageCache(
          root,
          database: store,
          client: MockClient(
            (_) async => throw const SocketException('offline'),
          ),
        );
        expect((await cache.resolve(comic, page(1))).local, isTrue);
        expect((await store.readPageCacheIndex(root)).keys, contains(url));
        expect(await jsonIndex.exists(), isTrue);
        cache.dispose();
        await store.close();

        await jsonIndex.writeAsString('{truncated');
        store = await openStore(temp);
        cache = OfficialPageCache(
          root,
          database: store,
          client: MockClient(
            (_) async => throw const SocketException('offline'),
          ),
        );
        expect((await cache.resolve(comic, page(1))).local, isTrue);
        await cache.clearOnlineCache();
        expect(await store.readPageCacheIndex(root), isEmpty);
        expect(await jsonIndex.exists(), isFalse);
        expect(await File(p.join(root.path, name)).exists(), isFalse);
        cache.dispose();
        await store.close();
        final fallback = OfficialPageCache(
          root,
          client: MockClient(
            (_) async => throw const SocketException('offline'),
          ),
        );
        await expectLater(
          fallback.resolve(comic, page(1)),
          throwsA(isA<SocketException>()),
        );
        fallback.dispose();
      } finally {
        await temp.delete(recursive: true);
      }
    },
  );

  test(
    'two SQLite caches sharing a root retain both concurrent pages',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'paopao-cache-sqlite-',
      );
      try {
        final store = await openStore(temp);
        final root = Directory(p.join(temp.path, 'images'));
        final client = MockClient(
          (_) async => http.Response.bytes(
            png,
            200,
            headers: {'content-type': 'image/png'},
          ),
        );
        final a = OfficialPageCache(root, database: store, client: client);
        final b = OfficialPageCache(root, database: store, client: client);
        final results = await Future.wait([
          a.resolve(comic, page(1)),
          b.resolve(comic, page(2)),
        ]);
        expect(results.every((result) => result.local), isTrue);
        expect((await store.readPageCacheIndex(root)).keys.toSet(), {
          page(1).location,
          page(2).location,
        });
        a.dispose();
        b.dispose();
        await store.close();

        final reopened = await openStore(temp);
        final offline = OfficialPageCache(
          root,
          database: reopened,
          client: MockClient(
            (_) async => throw const SocketException('offline'),
          ),
        );
        expect((await offline.resolve(comic, page(1))).local, isTrue);
        expect((await offline.resolve(comic, page(2))).local, isTrue);
        offline.dispose();
        await reopened.close();
      } finally {
        await temp.delete(recursive: true);
      }
    },
  );

  test(
    'corrupt legacy index is ignored and online page repopulates SQLite',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'paopao-cache-corrupt-',
      );
      try {
        final root = Directory(p.join(temp.path, 'images'));
        await root.create();
        await File(p.join(root.path, 'index.json')).writeAsString('{truncated');
        final store = await openStore(temp);
        final cache = OfficialPageCache(
          root,
          database: store,
          client: MockClient(
            (_) async => http.Response.bytes(
              png,
              200,
              headers: {'content-type': 'image/png'},
            ),
          ),
        );
        expect((await cache.resolve(comic, page(1))).local, isTrue);
        expect(
          (await store.readPageCacheIndex(root)).keys,
          contains(page(1).location),
        );
        cache.dispose();
        await store.close();
      } finally {
        await temp.delete(recursive: true);
      }
    },
  );

  test(
    'invalid SQLite index replacement rolls back previous cached page',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'paopao-cache-rollback-',
      );
      try {
        final store = await openStore(temp);
        final root = Directory(p.join(temp.path, 'images'));
        final record = PageCacheRecord(1, List.filled(64, 'a').join(), 1);
        await store.replacePageCacheIndex(root, {page(1).location: record});
        await expectLater(
          store.replacePageCacheIndex(root, {
            page(2).location: record,
            'https://example.com/bad.png': record,
          }),
          throwsFormatException,
        );
        expect((await store.readPageCacheIndex(root)).keys.toSet(), {
          page(1).location,
        });
        await store.close();
      } finally {
        await temp.delete(recursive: true);
      }
    },
  );

  test('held excerpt URL cannot enter SQLite cache index', () async {
    final temp = await Directory.systemTemp.createTemp('paopao-excerpt-held-');
    try {
      final store = await openStore(temp);
      final root = Directory(p.join(temp.path, 'images'));
      await expectLater(
        store.replacePageCacheIndex(root, {
          approvedExcerptPages.first.url: PageCacheRecord(
            approvedExcerptPages.first.bytes,
            approvedExcerptPages.first.sha256,
            1,
          ),
        }),
        throwsFormatException,
      );
      expect(await store.readPageCacheIndex(root), isEmpty);
      await store.close();
    } finally {
      await temp.delete(recursive: true);
    }
  });

  test(
    'clear online cache keeps local ZIP file, saved comic and progress',
    () async {
      final temp = await Directory.systemTemp.createTemp('paopao-cache-clear-');
      try {
        final store = await openStore(temp);
        final root = Directory(p.join(temp.path, 'images'));
        final local = File(p.join(temp.path, 'comics', 'private', '00001.png'));
        await local.parent.create(recursive: true);
        await local.writeAsBytes(png);
        await store.setSaved('local-zip', 'private', true);
        await store.savePosition('local-zip', 'private', 'ch1', 1);
        final cache = OfficialPageCache(
          root,
          database: store,
          client: MockClient(
            (_) async => http.Response.bytes(
              png,
              200,
              headers: {'content-type': 'image/png'},
            ),
          ),
        );
        final first = await cache.resolve(comic, page(1));
        final second = await cache.resolve(comic, page(2));
        expect(await cache.usedBytes, png.length * 2);
        await cache.clearOnlineCache();
        expect(await cache.usedBytes, 0);
        expect(await File(first.location).exists(), isFalse);
        expect(await File(second.location).exists(), isFalse);
        expect(await store.readPageCacheIndex(root), isEmpty);
        expect(await local.exists(), isTrue);
        expect(await store.isSaved('local-zip', 'private'), isTrue);
        expect(await store.readPosition('local-zip', 'private'), isNotNull);
        cache.dispose();
        await store.close();
      } finally {
        await temp.delete(recursive: true);
      }
    },
  );

  test(
    'clear prevents an in-flight download from restoring the old page',
    () async {
      final temp = await Directory.systemTemp.createTemp('paopao-clear-race-');
      try {
        final store = await openStore(temp);
        final root = Directory(p.join(temp.path, 'images'));
        final started = Completer<void>();
        final reply = Completer<http.Response>();
        final cache = OfficialPageCache(
          root,
          database: store,
          client: MockClient((_) {
            started.complete();
            return reply.future;
          }),
        );
        final loading = cache.resolve(comic, page(1));
        await started.future;
        await cache.clearOnlineCache();
        reply.complete(
          http.Response.bytes(png, 200, headers: {'content-type': 'image/png'}),
        );
        await expectLater(loading, throwsStateError);
        expect(await cache.usedBytes, 0);
        expect(await store.readPageCacheIndex(root), isEmpty);
        cache.dispose();
        await store.close();
      } finally {
        await temp.delete(recursive: true);
      }
    },
  );
}
