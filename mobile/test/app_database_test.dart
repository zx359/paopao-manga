import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:paopao_manga/app_database.dart';
import 'package:paopao_manga/manga.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const firstId = '11111111111111111111111111111111';
const secondId = '22222222222222222222222222222222';

Future<
  ({
    Directory root,
    Directory comics,
    SharedPreferences prefs,
    Map<String, dynamic> expected,
  })
>
seedLegacy() async {
  final root = await Directory.systemTemp.createTemp('paopao-sqlite-upgrade-');
  final archive = ZipDecoder().decodeBytes(
    await File(p.join('..', 'test', 'fixtures', 'legacy-upgrade-seed.zip'))
        .readAsBytes(),
  );
  Map<String, dynamic>? prefs;
  Map<String, dynamic>? expected;
  for (final entry in archive) {
    if (!entry.isFile) continue;
    final data = entry.readBytes()!;
    if (entry.name == 'legacy-shared-preferences.json') {
      prefs = jsonDecode(utf8.decode(data)) as Map<String, dynamic>;
    } else if (entry.name == 'expected.json') {
      expected = jsonDecode(utf8.decode(data)) as Map<String, dynamic>;
    } else if (entry.name.startsWith('local-library/')) {
      final output = File(p.join(root.path, entry.name));
      await output.parent.create(recursive: true);
      await output.writeAsBytes(data);
    }
  }
  SharedPreferences.setMockInitialValues(prefs!.cast<String, Object>());
  return (
    root: root,
    comics: Directory(p.join(root.path, 'local-library')),
    prefs: await SharedPreferences.getInstance(),
    expected: expected!,
  );
}

void main() {
  setUpAll(sqfliteFfiInit);

  test('online shelf snapshots and chapter order survive restart', () async {
    final root = await Directory.systemTemp.createTemp('paopao-online-shelf-');
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final dbRoot = Directory(p.join(root.path, 'db'));
    Future<AppDatabase> openStore() => openAppDatabase(
      databaseRoot: dbRoot,
      comicsRoot: Directory(p.join(root.path, 'comics')),
      legacyPrefs: prefs,
      factory: databaseFactoryFfi,
    );
    try {
      var store = await openStore();
      final comic = Comic.withCoverHeaders(
        id: 'series-1',
        title: '作品一',
        sourceId: 'preset-copymanga-web',
        cover: 'https://images.example.com/cover.jpg',
        coverHeaders: const {
          'Referer': 'https://www.copy20.com/comic/series-1',
        },
        tags: const [ComicTag(name: '冒险', slug: 'adventure')],
        synopsis: '简介',
      );
      await store.saveOnlineComic(comic);
      await store.saveOnlineComic(
        const Comic(
          id: 'series-1',
          title: '作品一',
          sourceId: 'preset-copymanga-web',
        ),
      );
      await store.setSaved(comic.sourceId, comic.id, true);
      await store.savePosition(
        comic.sourceId,
        comic.id,
        'chapter-5',
        7,
        chapterNumber: 5,
      );
      await store.close();

      store = await openStore();
      final saved = await store.savedOnlineComics();
      expect(saved, hasLength(1));
      expect(saved.single.title, '作品一');
      expect(saved.single.coverHeaders['Referer'], contains('series-1'));
      expect(saved.single.tags.single.name, '冒险');
      final recent = await store.recentOnlineComics();
      expect(recent, hasLength(1));
      expect(recent.single.comic.id, comic.id);
      expect(recent.single.position.chapterNumber, 5);
      expect(recent.single.position.pageIndex, 7);
      await store.setSaved(comic.sourceId, comic.id, false);
      expect(await store.savedOnlineComics(), isEmpty);
      expect(await store.recentOnlineComics(), hasLength(1));
      await store.close();
    } finally {
      await root.delete(recursive: true);
    }
  });

  test(
    'saved shelf pages keep old keys and recover bounded catalog data',
    () async {
      final root = await Directory.systemTemp.createTemp('paopao-saved-pages-');
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      try {
        final store = await openAppDatabase(
          databaseRoot: Directory(p.join(root.path, 'db')),
          comicsRoot: Directory(p.join(root.path, 'comics')),
          legacyPrefs: prefs,
          factory: databaseFactoryFfi,
        );
        for (var index = 0; index < 25; index++) {
          final id = 'book-${index.toString().padLeft(2, '0')}';
          await store.saveOnlineComic(
            Comic(id: id, title: '作品 $index', sourceId: 'preset-zaimanhua'),
          );
          await store.setSaved('preset-zaimanhua', id, true);
        }
        await store.setSaved('preset-zaimanhua', 'old-recover', true);
        await store.setSaved('preset-zaimanhua', 'old-missing', true);
        await store.savePosition(
          'preset-zaimanhua',
          'old-recover',
          'chapter-a',
          2,
        );
        await store.savePosition(
          'preset-zaimanhua',
          'old-missing',
          'chapter-b',
          4,
        );
        await store.writeSourceMetadata(
          'preset-zaimanhua',
          'old-catalog',
          {
            'data': {
              'list': [
                {
                  'id': 'old-recover',
                  'title': '旧作品',
                  'cover': 'https://example.com/old.jpg',
                },
              ],
            },
          },
          expiresAt: DateTime.now()
              .add(const Duration(days: 1))
              .millisecondsSinceEpoch,
        );
        final ids = <String>[];
        String? cursor;
        var sawRecovered = false;
        var sawMissing = false;
        do {
          final page = await store.savedOnlineComicPage(
            cursor: cursor,
            limit: 10,
          );
          expect(page.items.length, lessThanOrEqualTo(10));
          for (final item in page.items) {
            ids.add(item.comic.id);
            if (item.comic.id == 'old-recover') {
              sawRecovered = !item.snapshotMissing && item.comic.title == '旧作品';
            }
            if (item.comic.id == 'old-missing') {
              sawMissing =
                  item.snapshotMissing && item.comic.title.contains('待重新连接');
            }
          }
          cursor = page.nextCursor;
        } while (cursor != null);
        expect(ids.length, 27);
        expect(ids.toSet().length, 27);
        expect(sawRecovered, isTrue);
        expect(sawMissing, isTrue);
        final recent = await store.recentOnlineComics();
        expect(recent.map((entry) => entry.comic.id).toSet(), {
          'old-recover',
          'old-missing',
        });
        expect(
          recent
              .firstWhere((entry) => entry.comic.id == 'old-recover')
              .comic
              .title,
          '旧作品',
        );
        expect(
          recent
              .firstWhere((entry) => entry.comic.id == 'old-missing')
              .comic
              .title,
          contains('待重新连接'),
        );
        await store.close();
      } finally {
        await root.delete(recursive: true);
      }
    },
  );

  test(
    'legacy books, distinct IDs, page bytes and reader data survive restart',
    () async {
      final seed = await seedLegacy();
      try {
        final dbRoot = Directory(p.join(seed.root.path, 'database'));
        final store = await openAppDatabase(
          databaseRoot: dbRoot,
          comicsRoot: seed.comics,
          legacyPrefs: seed.prefs,
          factory: databaseFactoryFfi,
        );
        expect(await store.legacyMigrationComplete, isTrue);
        final books = await store.readLocalLibrary();
        expect(books.length, 2);
        expect(books.map((e) => e['id']).toSet().length, 2);
        expect(books.map((e) => e['title']).toSet().length, 1);
        for (final entry in (seed.expected['page_sha256'] as Map).entries) {
          final file = File(p.join(seed.root.path, entry.key as String));
          expect(await file.exists(), isTrue);
          expect(
            sha256.convert(await file.readAsBytes()).toString(),
            entry.value,
          );
        }
        for (final id in (seed.expected['ids'] as List).cast<String>()) {
          expect(await store.isSaved('local-zip', id), isTrue);
          final position = await store.readPosition('local-zip', id);
          expect(position?.chapterId, 'ch2');
        }
        expect(await store.readPosition('local-zip', firstId), isNotNull);
        expect(await store.readMode('local-zip', firstId), 'rtl');
        expect(await store.readMode('local-zip', secondId), 'vertical');
        expect(await store.readDefaultMode(), 'rtl');
        expect(await store.recentSearches(), hasLength(2));
        await store.savePosition('local-zip', firstId, 'ch1', 1);
        await store.setSaved('local-zip', secondId, false);
        await store.close();

        final reopened = await openAppDatabase(
          databaseRoot: dbRoot,
          comicsRoot: seed.comics,
          legacyPrefs: seed.prefs,
          factory: databaseFactoryFfi,
        );
        expect((await reopened.readLocalLibrary()).length, 2);
        expect(
          (await reopened.readPosition('local-zip', firstId))?.chapterId,
          'ch1',
        );
        expect(await reopened.isSaved('local-zip', secondId), isFalse);
        await reopened.close();
      } finally {
        await seed.root.delete(recursive: true);
      }
    },
  );

  for (final stage in [
    MigrationStage.duringWrite,
    MigrationStage.beforeCommit,
  ]) {
    test('$stage rolls back all legacy rows and retries cleanly', () async {
      final seed = await seedLegacy();
      try {
        final dbRoot = Directory(p.join(seed.root.path, 'database'));
        await expectLater(
          openAppDatabase(
            databaseRoot: dbRoot,
            comicsRoot: seed.comics,
            legacyPrefs: seed.prefs,
            factory: databaseFactoryFfi,
            onMigrationStage: (at) async {
              if (at == stage) throw StateError('injected migration failure');
            },
          ),
          throwsStateError,
        );
        final raw = await databaseFactoryFfi.openDatabase(
          p.join(dbRoot.path, 'paopao.sqlite'),
        );
        expect(await raw.query('local_comics'), isEmpty);
        expect(await raw.query('reading_progress'), isEmpty);
        expect(await raw.query('app_meta'), isEmpty);
        await raw.close();
        final recovered = await openAppDatabase(
          databaseRoot: dbRoot,
          comicsRoot: seed.comics,
          legacyPrefs: seed.prefs,
          factory: databaseFactoryFfi,
        );
        expect((await recovered.readLocalLibrary()).length, 2);
        expect(await recovered.legacyMigrationComplete, isTrue);
        await recovered.close();
      } finally {
        await seed.root.delete(recursive: true);
      }
    });
  }

  test(
    'committed migration stays idempotent after post-commit failure',
    () async {
      final seed = await seedLegacy();
      try {
        final dbRoot = Directory(p.join(seed.root.path, 'database'));
        await expectLater(
          openAppDatabase(
            databaseRoot: dbRoot,
            comicsRoot: seed.comics,
            legacyPrefs: seed.prefs,
            factory: databaseFactoryFfi,
            onMigrationStage: (stage) async {
              if (stage == MigrationStage.afterCommit) throw StateError('stop');
            },
          ),
          throwsStateError,
        );
        final store = await openAppDatabase(
          databaseRoot: dbRoot,
          comicsRoot: seed.comics,
          legacyPrefs: seed.prefs,
          factory: databaseFactoryFfi,
        );
        expect((await store.readLocalLibrary()).length, 2);
        expect(await store.legacyMigrationComplete, isTrue);
        await store.close();
      } finally {
        await seed.root.delete(recursive: true);
      }
    },
  );

  test(
    'unsafe or corrupt legacy library blocks migration without partial data',
    () async {
      final seed = await seedLegacy();
      try {
        final index = File(p.join(seed.comics.path, 'library.json'));
        final books = jsonDecode(await index.readAsString()) as List<dynamic>;
        (books.first as Map<String, dynamic>)['id'] = '..';
        await index.writeAsString(jsonEncode(books));
        await expectLater(
          openAppDatabase(
            databaseRoot: Directory(p.join(seed.root.path, 'database')),
            comicsRoot: seed.comics,
            legacyPrefs: seed.prefs,
            factory: databaseFactoryFfi,
          ),
          throwsFormatException,
        );
        expect(await index.exists(), isTrue);
      } finally {
        await seed.root.delete(recursive: true);
      }
    },
  );

  test(
    'concurrent ZIP imports join migrated SQLite library and JSON fallback',
    () async {
      final seed = await seedLegacy();
      try {
        final store = await openAppDatabase(
          databaseRoot: Directory(p.join(seed.root.path, 'database')),
          comicsRoot: seed.comics,
          legacyPrefs: seed.prefs,
          factory: databaseFactoryFfi,
        );
        final input = File(p.join(seed.root.path, 'new.cbz'));
        final bytes = [0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10, 1, 2, 3, 4];
        final archive = Archive()
          ..add(ArchiveFile.noCompress('page.png', bytes.length, bytes));
        await input.writeAsBytes(ZipEncoder().encodeBytes(archive));
        final source = LocalZipSource(seed.comics, database: store);
        final other = LocalZipSource(seed.comics, database: store);
        final imported = await Future.wait([
          source.importZip(input.path, '同名漫画'),
          other.importZip(input.path, '同名漫画'),
          source.importZip(input.path, '同名漫画'),
          other.importZip(input.path, '同名漫画'),
        ]);
        expect(imported.map((book) => book.id).toSet().length, 4);
        expect(
          imported.map((book) => book.id).toSet(),
          isNot(contains(firstId)),
        );
        expect((await source.comics()).length, 6);
        for (final book in imported) {
          final pages = await source.pages(
            book,
            (await source.chapters(book)).single,
          );
          expect(await File(pages.single.location).exists(), isTrue);
        }
        final fallback = LocalZipSource(seed.comics);
        expect((await fallback.comics()).length, 6);
        await store.close();
      } finally {
        await seed.root.delete(recursive: true);
      }
    },
  );

  test(
    'clearing one or all reading positions keeps books, saved and modes',
    () async {
      final seed = await seedLegacy();
      try {
        final store = await openAppDatabase(
          databaseRoot: Directory(p.join(seed.root.path, 'database')),
          comicsRoot: seed.comics,
          legacyPrefs: seed.prefs,
          factory: databaseFactoryFfi,
        );
        await store.clearProgress('local-zip', firstId);
        expect(await store.readPosition('local-zip', firstId), isNull);
        expect(await store.readPosition('local-zip', secondId), isNotNull);
        expect(
          seed.prefs.getString('paopao:progress:local-zip:$firstId:chapter'),
          isNull,
        );
        await store.clearReadingHistory();
        expect(await store.readPosition('local-zip', secondId), isNull);
        expect(
          seed.prefs.getKeys().where(
            (key) => key.startsWith('paopao:progress:'),
          ),
          isEmpty,
        );
        expect((await store.readLocalLibrary()).length, 2);
        expect(await store.isSaved('local-zip', firstId), isTrue);
        expect(await store.readMode('local-zip', firstId), 'rtl');
        await store.close();
      } finally {
        await seed.root.delete(recursive: true);
      }
    },
  );

  test(
    'source preset and editable JSON feed survive restart and deletion',
    () async {
      final seed = await seedLegacy();
      try {
        final dbRoot = Directory(p.join(seed.root.path, 'database'));
        var store = await openAppDatabase(
          databaseRoot: dbRoot,
          comicsRoot: seed.comics,
          legacyPrefs: seed.prefs,
          factory: databaseFactoryFfi,
        );
        final defaults = await store.sourceConfigurations();
        expect(defaults.length, 5);
        final preset = defaults.firstWhere(
          (config) => config.id == 'preset-zaimanhua',
        );
        expect(preset.id, 'preset-zaimanhua');
        expect(preset.enabled, isTrue);
        expect(
          defaults
              .firstWhere((config) => config.id == 'preset-copymanga-web')
              .enabled,
          isTrue,
        );
        expect(
          defaults.firstWhere((config) => config.id == 'preset-dm5').enabled,
          isTrue,
        );
        expect(
          defaults
              .firstWhere((config) => config.id == 'preset-dm5-domestic')
              .enabled,
          isTrue,
        );
        expect(
          defaults.firstWhere((config) => config.id == 'preset-guazi').enabled,
          isTrue,
        );
        await store.setSourceEnabled(preset.id, true);
        final feed = await store.addSourceConfiguration(
          type: ConfiguredSourceType.jsonFeed,
          baseUrl: 'https://library.example.com/feed/',
          displayName: ' 我的漫画 ',
          enabled: true,
        );
        expect(feed.baseUrl, 'https://library.example.com/feed');
        expect(feed.displayName, '我的漫画');
        await expectLater(
          store.addSourceConfiguration(
            type: ConfiguredSourceType.jsonFeed,
            baseUrl: 'http://library.example.com/feed',
            displayName: '不安全',
          ),
          throwsFormatException,
        );
        await store.close();

        store = await openAppDatabase(
          databaseRoot: dbRoot,
          comicsRoot: seed.comics,
          legacyPrefs: seed.prefs,
          factory: databaseFactoryFfi,
        );
        expect((await store.sourceConfigurations()).length, 6);
        expect(
          (await store.sourceConfigurations())
              .firstWhere((config) => config.id == preset.id)
              .enabled,
          isTrue,
        );
        await store.updateSourceConfiguration(
          SourceConfiguration(
            id: feed.id,
            type: ConfiguredSourceType.jsonFeed,
            baseUrl: 'https://library.example.com/v2',
            displayName: '新版目录',
            enabled: false,
          ),
        );
        expect(
          (await store.sourceConfigurations())
              .firstWhere((config) => config.id == feed.id)
              .displayName,
          '新版目录',
        );
        await store.setStringPreference('source-check:${preset.id}', '预设可阅读');
        await store.setStringPreference('source-check:${feed.id}', '临时来源连接失败');
        await store.setStringPreference('reader:brightness', '0.65');
        await store.deleteSourceConfiguration(feed.id);
        expect(
          await store.readStringPreference('source-check:${feed.id}'),
          isNull,
        );
        expect(
          await store.readStringPreference('source-check:${preset.id}'),
          '预设可阅读',
        );
        expect(await store.readStringPreference('reader:brightness'), '0.65');
        await expectLater(
          store.deleteSourceConfiguration(feed.id),
          throwsStateError,
        );
        await store.deleteSourceConfiguration(preset.id);
        await store.deleteSourceConfiguration('preset-copymanga-web');
        await store.deleteSourceConfiguration('preset-dm5');
        await store.deleteSourceConfiguration('preset-dm5-domestic');
        await store.deleteSourceConfiguration('preset-guazi');
        await store.close();
        store = await openAppDatabase(
          databaseRoot: dbRoot,
          comicsRoot: seed.comics,
          legacyPrefs: seed.prefs,
          factory: databaseFactoryFfi,
        );
        expect(await store.sourceConfigurations(), isEmpty);
        expect(
          await store.readStringPreference('source-check:${feed.id}'),
          isNull,
        );
        expect(
          await store.readStringPreference('source-check:${preset.id}'),
          isNull,
        );
        expect(await store.readStringPreference('reader:brightness'), '0.65');
        await store.close();
      } finally {
        await seed.root.delete(recursive: true);
      }
    },
  );

  test(
    'online defaults enable on new install and preserve later choices',
    () async {
      final seed = await seedLegacy();
      try {
        final dbRoot = Directory(p.join(seed.root.path, 'defaults-db'));
        var store = await openAppDatabase(
          databaseRoot: dbRoot,
          comicsRoot: seed.comics,
          legacyPrefs: seed.prefs,
          factory: databaseFactoryFfi,
        );
        final defaults = await store.sourceConfigurations();
        expect(defaults.map((item) => item.id).toSet(), {
          'preset-zaimanhua',
          'preset-copymanga-web',
          'preset-dm5',
          'preset-dm5-domestic',
          'preset-guazi',
        });
        expect(defaults.every((item) => item.enabled), isTrue);
        await store.setSourceEnabled('preset-copymanga-web', false);
        await store.setSourceEnabled('preset-guazi', false);
        await store.close();
        store = await openAppDatabase(
          databaseRoot: dbRoot,
          comicsRoot: seed.comics,
          legacyPrefs: seed.prefs,
          factory: databaseFactoryFfi,
        );
        expect(
          (await store.sourceConfigurations())
              .firstWhere((item) => item.id == 'preset-copymanga-web')
              .enabled,
          isFalse,
        );
        expect(
          (await store.sourceConfigurations())
              .firstWhere((item) => item.id == 'preset-guazi')
              .enabled,
          isFalse,
        );
        await store.close();
      } finally {
        await seed.root.delete(recursive: true);
      }
    },
  );

  test(
    'theme preference survives legacy migration, switches and restarts',
    () async {
      final seed = await seedLegacy();
      try {
        final dbRoot = Directory(p.join(seed.root.path, 'database'));
        Future<AppDatabase> openStore() => openAppDatabase(
          databaseRoot: dbRoot,
          comicsRoot: seed.comics,
          legacyPrefs: seed.prefs,
          factory: databaseFactoryFfi,
        );

        var store = await openStore();
        expect(await store.readStringPreference('app:theme'), isNull);
        expect((await store.readLocalLibrary()).length, 2);
        await store.setStringPreference('app:theme', 'light');
        await store.close();

        store = await openStore();
        expect(await store.readStringPreference('app:theme'), 'light');
        expect((await store.readLocalLibrary()).length, 2);
        await store.setStringPreference('app:theme', 'dark');
        await store.close();

        store = await openStore();
        expect(await store.readStringPreference('app:theme'), 'dark');
        expect(await store.readMode('local-zip', firstId), 'rtl');
        await store.close();
      } finally {
        await seed.root.delete(recursive: true);
      }
    },
  );

  test(
    'v1 SQLite upgrades source table without touching reader preference',
    () async {
      final root = await Directory.systemTemp.createTemp('paopao-schema-v1-');
      try {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final dbRoot = Directory(p.join(root.path, 'database'));
        await dbRoot.create();
        final raw = await databaseFactoryFfi.openDatabase(
          p.join(dbRoot.path, 'paopao.sqlite'),
          options: OpenDatabaseOptions(
            version: 1,
            onCreate: (db, _) async {
              await db.execute(
                'CREATE TABLE app_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
              );
              await db.execute(
                'CREATE TABLE preferences (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
              );
              await db.insert('app_meta', {
                'key': 'legacy-v1-complete',
                'value': '1',
              });
              await db.insert('preferences', {
                'key': 'default_mode',
                'value': jsonEncode('rtl'),
              });
            },
          ),
        );
        await raw.close();
        final store = await openAppDatabase(
          databaseRoot: dbRoot,
          comicsRoot: Directory(p.join(root.path, 'comics')),
          legacyPrefs: prefs,
          factory: databaseFactoryFfi,
        );
        expect(await store.readDefaultMode(), 'rtl');
        expect(
          (await store.sourceConfigurations())
              .map((config) => config.id)
              .toSet(),
          {
            'preset-zaimanhua',
            'preset-copymanga-web',
            'preset-dm5',
            'preset-dm5-domestic',
            'preset-guazi',
          },
        );
        await store.close();
      } finally {
        await root.delete(recursive: true);
      }
    },
  );

  test('v3 progress upgrades to nullable chapter number', () async {
    final root = await Directory.systemTemp.createTemp('paopao-schema-v3-');
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final dbRoot = Directory(p.join(root.path, 'database'));
    try {
      await dbRoot.create();
      final raw = await databaseFactoryFfi.openDatabase(
        p.join(dbRoot.path, 'paopao.sqlite'),
        options: OpenDatabaseOptions(
          version: 3,
          onCreate: (db, _) async {
            await db.execute(
              'CREATE TABLE app_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
            );
            await db.execute(
              'CREATE TABLE preferences (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
            );
            await db.execute('''CREATE TABLE source_configs (
              id TEXT PRIMARY KEY, type TEXT NOT NULL, base_url TEXT NOT NULL,
              display_name TEXT NOT NULL, enabled INTEGER NOT NULL,
              created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)''');
            await db.execute('''CREATE TABLE reading_progress (
              source_id TEXT NOT NULL, comic_id TEXT NOT NULL,
              chapter_id TEXT NOT NULL, page_index INTEGER NOT NULL,
              updated_at INTEGER NOT NULL,
              PRIMARY KEY (source_id, comic_id))''');
            await db.insert('app_meta', {
              'key': 'legacy-v1-complete',
              'value': '1',
            });
            await db.insert('reading_progress', {
              'source_id': 'preset-copymanga-web',
              'comic_id': 'older',
              'chapter_id': 'chapter-x',
              'page_index': 2,
              'updated_at': 1,
            });
          },
        ),
      );
      await raw.close();
      final store = await openAppDatabase(
        databaseRoot: dbRoot,
        comicsRoot: Directory(p.join(root.path, 'comics')),
        legacyPrefs: prefs,
        factory: databaseFactoryFfi,
      );
      final old = await store.readPosition('preset-copymanga-web', 'older');
      expect(old?.chapterId, 'chapter-x');
      expect(old?.chapterNumber, isNull);
      await store.savePosition(
        'preset-copymanga-web',
        'older',
        'chapter-y',
        4,
        chapterNumber: 6,
      );
      expect(
        (await store.readPosition(
          'preset-copymanga-web',
          'older',
        ))?.chapterNumber,
        6,
      );
      await store.close();
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('legacy official metadata migrates into SQLite and survives offline restart', () async {
    final root = await Directory.systemTemp.createTemp(
      'paopao-official-upgrade-',
    );
    try {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final metadataRoot = Directory(
        p.join(root.path, 'old-official-metadata'),
      );
      final dbRoot = Directory(p.join(root.path, 'database'));
      final comicRoot = Directory(p.join(root.path, 'comics'));
      const chapterId = 'ep01_Potion-of-Flight';
      const chapterUrl =
          'https://www.peppercarrot.com/ja/webcomic/$chapterId.html';
      final legacy = PepperCarrotSource(
        metadataRoot: metadataRoot,
        fetchHtml: (url) async => url == PepperCarrotSource.catalog
            ? '<figure class="thumbnail"><figcaption><a href="$chapterUrl">第一章</a></figcaption></figure>'
            : '''<div class="translacredit">翻訳: guruguru.</div>
              <div class="webcomic-page"><img src="https://www.peppercarrot.com/0_sources/$chapterId/low-res/ja_E01P00.jpg"></div>
              <div class="webcomic-page"><img src="https://www.peppercarrot.com/0_sources/$chapterId/low-res/ja_E01P01.jpg"></div>''',
      );
      final comic = (await legacy.comics()).single;
      final chapter = (await legacy.chapters(comic)).single;
      expect((await legacy.pages(comic, chapter)).length, 2);

      var store = await openAppDatabase(
        databaseRoot: dbRoot,
        comicsRoot: comicRoot,
        legacyPrefs: prefs,
        factory: databaseFactoryFfi,
      );
      final migrating = PepperCarrotSource(
        database: store,
        metadataRoot: metadataRoot,
        fetchHtml: (_) async => throw const SocketException('offline'),
      );
      expect((await migrating.chapters(comic)).single.id, chapterId);
      expect((await migrating.pages(comic, chapter)).length, 2);
      expect(
        await store.readSourceMetadata('peppercarrot-ja', 'catalog'),
        isNotNull,
      );
      expect(
        await store.readSourceMetadata('peppercarrot-ja', 'chapter-$chapterId'),
        isNotNull,
      );
      await store.close();
      await metadataRoot.delete(recursive: true);

      store = await openAppDatabase(
        databaseRoot: dbRoot,
        comicsRoot: comicRoot,
        legacyPrefs: prefs,
        factory: databaseFactoryFfi,
      );
      final reopened = PepperCarrotSource(
        database: store,
        fetchHtml: (_) async => throw const SocketException('offline'),
      );
      final restoredChapter = (await reopened.chapters(comic)).single;
      expect((await reopened.pages(comic, restoredChapter)).length, 2);
      expect(reopened.chapterCredits(restoredChapter), '翻訳: guruguru.');
      await store.close();

      final raw = await databaseFactoryFfi.openDatabase(
        p.join(dbRoot.path, 'paopao.sqlite'),
      );
      await raw.update(
        'source_metadata',
        {'payload': '{broken'},
        where: 'source_id = ? AND metadata_key = ?',
        whereArgs: ['peppercarrot-ja', 'catalog'],
      );
      await raw.close();
      store = await openAppDatabase(
        databaseRoot: dbRoot,
        comicsRoot: comicRoot,
        legacyPrefs: prefs,
        factory: databaseFactoryFfi,
      );
      final damaged = PepperCarrotSource(
        database: store,
        fetchHtml: (_) async => throw const SocketException('offline'),
      );
      await expectLater(
        damaged.chapters(comic),
        throwsA(isA<SocketException>()),
      );
      await store.close();
    } finally {
      await root.delete(recursive: true);
    }
  });
}
