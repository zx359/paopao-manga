import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import 'manga.dart';

const appSchemaVersion = 4;

enum ConfiguredSourceType {
  jsonFeed,
  zaimanhua,
  copyMangaWeb,
  dm5,
  dm5Domestic,
  guazi,
}

class SourceConfiguration {
  const SourceConfiguration({
    required this.id,
    required this.type,
    required this.baseUrl,
    required this.displayName,
    required this.enabled,
  });

  final String id;
  final ConfiguredSourceType type;
  final String baseUrl;
  final String displayName;
  final bool enabled;

  bool get isPreset =>
      id == 'preset-zaimanhua' ||
      id == 'preset-copymanga-web' ||
      id == 'preset-dm5' ||
      id == 'preset-dm5-domestic' ||
      id == 'preset-guazi';
}

enum MigrationStage {
  afterSchema,
  afterLegacyRead,
  duringWrite,
  beforeCommit,
  afterCommit,
}

typedef MigrationHook = Future<void> Function(MigrationStage stage);

class ReaderPosition {
  const ReaderPosition(
    this.chapterId,
    this.pageIndex,
    this.updatedAt, {
    this.chapterNumber,
  });
  final String chapterId;
  final int pageIndex;
  final int updatedAt;
  final int? chapterNumber;
}

class PageCacheRecord {
  const PageCacheRecord(this.byteSize, this.sha256, this.lastAccess);

  final int byteSize;
  final String sha256;
  final int lastAccess;
}

class SavedOnlineComicItem {
  const SavedOnlineComicItem(this.comic, this.savedAt, this.snapshotMissing);
  final Comic comic;
  final int savedAt;
  final bool snapshotMissing;
}

class SavedOnlineComicPage {
  const SavedOnlineComicPage(this.items, this.nextCursor);
  final List<SavedOnlineComicItem> items;
  final String? nextCursor;
}

/// Opens one SQLite database for the app. Tests may inject all three sources
/// and a desktop DatabaseFactory; production uses app-private directories.
Future<AppDatabase> openAppDatabase({
  Directory? databaseRoot,
  Directory? comicsRoot,
  SharedPreferences? legacyPrefs,
  DatabaseFactory? factory,
  MigrationHook? onMigrationStage,
}) async {
  final dbRoot =
      databaseRoot ??
      Directory(
        p.join((await getApplicationSupportDirectory()).path, 'paopao-data'),
      );
  final localRoot =
      comicsRoot ??
      Directory(
        p.join((await getApplicationDocumentsDirectory()).path, 'comics'),
      );
  final prefs = legacyPrefs ?? await SharedPreferences.getInstance();
  await dbRoot.create(recursive: true);
  final database = await (factory ?? databaseFactory).openDatabase(
    p.join(dbRoot.path, 'paopao.sqlite'),
    options: OpenDatabaseOptions(
      version: appSchemaVersion,
      onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
      onCreate: _createSchema,
      onUpgrade: _upgradeSchema,
    ),
  );
  final store = AppDatabase._(database, localRoot, prefs);
  try {
    await onMigrationStage?.call(MigrationStage.afterSchema);
    await store._migrateLegacy(prefs, onMigrationStage);
    await store._ensureSourcePreset();
    await store._ensureDm5Preset();
    await store._ensureDm5DomesticPreset();
    await store._ensureGuaziPreset();
    return store;
  } catch (_) {
    await database.close();
    rethrow;
  }
}

Future<AppDatabase> openReaderStore({
  Directory? databaseRoot,
  Directory? comicsRoot,
  SharedPreferences? legacyPrefs,
  DatabaseFactory? factory,
  MigrationHook? onMigrationStage,
}) => openAppDatabase(
  databaseRoot: databaseRoot,
  comicsRoot: comicsRoot,
  legacyPrefs: legacyPrefs,
  factory: factory,
  onMigrationStage: onMigrationStage,
);

Future<void> _createSchema(Database db, int version) async {
  await db.execute('''CREATE TABLE app_meta (
    key TEXT PRIMARY KEY, value TEXT NOT NULL)''');
  await db.execute('''CREATE TABLE local_comics (
    id TEXT PRIMARY KEY, title TEXT NOT NULL, imported_at INTEGER NOT NULL)''');
  await db.execute('''CREATE TABLE local_chapters (
    comic_id TEXT NOT NULL, id TEXT NOT NULL, title TEXT NOT NULL,
    position INTEGER NOT NULL,
    PRIMARY KEY (comic_id, id),
    FOREIGN KEY (comic_id) REFERENCES local_comics(id) ON DELETE CASCADE)''');
  await db.execute('''CREATE TABLE local_pages (
    comic_id TEXT NOT NULL, chapter_id TEXT NOT NULL, page_index INTEGER NOT NULL,
    file_name TEXT NOT NULL, byte_size INTEGER NOT NULL, sha256 TEXT NOT NULL,
    PRIMARY KEY (comic_id, chapter_id, page_index),
    FOREIGN KEY (comic_id, chapter_id) REFERENCES local_chapters(comic_id, id)
      ON DELETE CASCADE)''');
  await db.execute('''CREATE TABLE saved_comics (
    source_id TEXT NOT NULL, comic_id TEXT NOT NULL, saved_at INTEGER NOT NULL,
    PRIMARY KEY (source_id, comic_id))''');
  await db.execute('''CREATE TABLE reading_progress (
    source_id TEXT NOT NULL, comic_id TEXT NOT NULL, chapter_id TEXT NOT NULL,
    page_index INTEGER NOT NULL, updated_at INTEGER NOT NULL,
    PRIMARY KEY (source_id, comic_id))''');
  await db.execute('''CREATE TABLE search_history (
    query TEXT PRIMARY KEY, recent_order INTEGER NOT NULL)''');
  await db.execute('''CREATE TABLE preferences (
    key TEXT PRIMARY KEY, value TEXT NOT NULL)''');
  await db.execute('''CREATE TABLE page_cache (
    cache_root TEXT NOT NULL, url TEXT NOT NULL, file_name TEXT NOT NULL,
    byte_size INTEGER NOT NULL, sha256 TEXT NOT NULL, last_access INTEGER NOT NULL,
    PRIMARY KEY (cache_root, url))''');
  await _createSourceConfigTable(db);
  await _createSourceMetadataTable(db);
  await _createOnlineComicsTable(db);
  await db.execute(
    'ALTER TABLE reading_progress ADD COLUMN chapter_number INTEGER',
  );
}

Future<void> _upgradeSchema(Database db, int oldVersion, int newVersion) async {
  if (oldVersion < 2) await _createSourceConfigTable(db);
  if (oldVersion < 3) await _createSourceMetadataTable(db);
  if (oldVersion < 4) {
    await _createOnlineComicsTable(db);
    final progressTable = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'reading_progress'",
    );
    if (progressTable.isNotEmpty) {
      await db.execute(
        'ALTER TABLE reading_progress ADD COLUMN chapter_number INTEGER',
      );
    }
  }
}

Future<void> _createOnlineComicsTable(DatabaseExecutor db) async {
  await db.execute('''CREATE TABLE online_comics (
    source_id TEXT NOT NULL, comic_id TEXT NOT NULL, title TEXT NOT NULL,
    cover TEXT, cover_headers TEXT NOT NULL, tags TEXT NOT NULL,
    synopsis TEXT NOT NULL, updated_at INTEGER NOT NULL,
    PRIMARY KEY (source_id, comic_id))''');
}

Future<void> _createSourceMetadataTable(DatabaseExecutor db) async {
  await db.execute('''CREATE TABLE source_metadata (
    source_id TEXT NOT NULL, metadata_key TEXT NOT NULL,
    payload TEXT NOT NULL, expires_at INTEGER NOT NULL,
    PRIMARY KEY (source_id, metadata_key))''');
}

Future<void> _createSourceConfigTable(DatabaseExecutor db) async {
  await db.execute('''CREATE TABLE source_configs (
    id TEXT PRIMARY KEY, type TEXT NOT NULL, base_url TEXT NOT NULL,
    display_name TEXT NOT NULL, enabled INTEGER NOT NULL CHECK (enabled IN (0, 1)),
    created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
    UNIQUE(type, base_url))''');
}

class AppDatabase {
  AppDatabase._(this._db, this.comicsRoot, this._legacyPrefs);

  final Database _db;
  final Directory comicsRoot;
  final SharedPreferences _legacyPrefs;
  static const _migrationKey = 'legacy-v1-complete';
  static const _sourcePresetKey = 'source-preset-v1-seeded';
  static const _onlineDefaultsKey = 'online-defaults-v2-seeded';
  static const _dm5PresetKey = 'dm5-preset-v1-seeded';
  static const _dm5DomesticPresetKey = 'dm5-domestic-preset-v1-seeded';
  static const _guaziPresetKey = 'guazi-preset-v1-seeded';

  Future<Map<String, dynamic>?> readSourceMetadata(
    String sourceId,
    String key, {
    int? nowMillis,
  }) async {
    final rows = await _db.query(
      'source_metadata',
      columns: ['payload', 'expires_at'],
      where: 'source_id = ? AND metadata_key = ?',
      whereArgs: [sourceId, key],
      limit: 1,
    );
    if (rows.isEmpty ||
        (rows.single['expires_at'] as int) <=
            (nowMillis ?? DateTime.now().millisecondsSinceEpoch)) {
      return null;
    }
    try {
      final decoded = jsonDecode(rows.single['payload'] as String);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  Future<void> writeSourceMetadata(
    String sourceId,
    String key,
    Map<String, dynamic> payload, {
    required int expiresAt,
  }) async {
    await _db.transaction((txn) async {
      await txn.insert('source_metadata', {
        'source_id': sourceId,
        'metadata_key': key,
        'payload': jsonEncode(payload),
        'expires_at': expiresAt,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await txn.delete(
        'source_metadata',
        where: 'expires_at <= ?',
        whereArgs: [DateTime.now().millisecondsSinceEpoch],
      );
      await txn.rawDelete(
        '''DELETE FROM source_metadata
        WHERE source_id = ? AND metadata_key NOT IN (
          SELECT metadata_key FROM source_metadata WHERE source_id = ?
          ORDER BY expires_at DESC, metadata_key DESC LIMIT 500
        )''',
        [sourceId, sourceId],
      );
    });
  }

  Future<void> _ensureSourcePreset() async {
    await _db.transaction((txn) async {
      final v1Seeded = (await txn.query(
        'app_meta',
        where: 'key = ?',
        whereArgs: [_sourcePresetKey],
        limit: 1,
      )).isNotEmpty;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (!v1Seeded) {
        await txn.insert('source_configs', {
          'id': 'preset-zaimanhua',
          'type': ConfiguredSourceType.zaimanhua.name,
          'base_url': 'https://v4api.zaimanhua.com/app/v1',
          'display_name': '再漫画',
          'enabled': 1,
          'created_at': now,
          'updated_at': now,
        });
        await txn.insert('app_meta', {'key': _sourcePresetKey, 'value': '1'});
      }
      if ((await txn.query(
        'app_meta',
        where: 'key = ?',
        whereArgs: [_onlineDefaultsKey],
        limit: 1,
      )).isNotEmpty) {
        return;
      }
      if (v1Seeded) {
        // Only an untouched v1 default is upgraded. A changed timestamp means
        // the reader chose a source state, which must survive this migration.
        await txn.rawUpdate(
          '''UPDATE source_configs SET enabled = 1,
          updated_at = ? WHERE id = 'preset-zaimanhua' AND enabled = 0
          AND created_at = updated_at''',
          [now],
        );
      }
      final existingCopy = await txn.query(
        'source_configs',
        where: 'type = ?',
        whereArgs: [ConfiguredSourceType.copyMangaWeb.name],
        limit: 1,
      );
      if (existingCopy.isEmpty) {
        await txn.insert('source_configs', {
          'id': 'preset-copymanga-web',
          'type': ConfiguredSourceType.copyMangaWeb.name,
          'base_url': 'https://www.copy20.com',
          'display_name': '拷贝漫画',
          'enabled': 1,
          'created_at': now,
          'updated_at': now,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await txn.insert('app_meta', {'key': _onlineDefaultsKey, 'value': '1'});
    });
  }

  Future<void> _ensureDm5Preset() async {
    await _db.transaction((txn) async {
      if ((await txn.query(
        'app_meta',
        where: 'key = ?',
        whereArgs: [_dm5PresetKey],
        limit: 1,
      )).isNotEmpty) {
        return;
      }
      final existing = await txn.query(
        'source_configs',
        where: 'type = ?',
        whereArgs: [ConfiguredSourceType.dm5.name],
        limit: 1,
      );
      if (existing.isEmpty) {
        final now = DateTime.now().millisecondsSinceEpoch;
        await txn.insert('source_configs', {
          'id': 'preset-dm5',
          'type': ConfiguredSourceType.dm5.name,
          'base_url': 'https://www.dm5.com',
          'display_name': '动漫屋',
          'enabled': 1,
          'created_at': now,
          'updated_at': now,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await txn.insert('app_meta', {'key': _dm5PresetKey, 'value': '1'});
    });
  }

  Future<void> _ensureDm5DomesticPreset() async {
    await _db.transaction((txn) async {
      if ((await txn.query(
        'app_meta',
        where: 'key = ?',
        whereArgs: [_dm5DomesticPresetKey],
        limit: 1,
      )).isNotEmpty) {
        return;
      }
      final existing = await txn.query(
        'source_configs',
        where: 'type = ?',
        whereArgs: [ConfiguredSourceType.dm5Domestic.name],
        limit: 1,
      );
      if (existing.isEmpty) {
        final now = DateTime.now().millisecondsSinceEpoch;
        await txn.insert('source_configs', {
          'id': 'preset-dm5-domestic',
          'type': ConfiguredSourceType.dm5Domestic.name,
          'base_url': 'https://www.dm5.com',
          'display_name': '动漫屋国漫周榜',
          'enabled': 1,
          'created_at': now,
          'updated_at': now,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await txn.insert('app_meta', {
        'key': _dm5DomesticPresetKey,
        'value': '1',
      });
    });
  }

  Future<void> _ensureGuaziPreset() async {
    await _db.transaction((txn) async {
      if ((await txn.query(
        'app_meta',
        where: 'key = ?',
        whereArgs: [_guaziPresetKey],
        limit: 1,
      )).isNotEmpty) {
        return;
      }
      final existing = await txn.query(
        'source_configs',
        where: 'type = ?',
        whereArgs: [ConfiguredSourceType.guazi.name],
        limit: 1,
      );
      if (existing.isEmpty) {
        final now = DateTime.now().millisecondsSinceEpoch;
        await txn.insert('source_configs', {
          'id': 'preset-guazi',
          'type': ConfiguredSourceType.guazi.name,
          'base_url': 'https://www.guazimanhua.com',
          'display_name': '瓜子漫画',
          'enabled': 1,
          'created_at': now,
          'updated_at': now,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await txn.insert('app_meta', {'key': _guaziPresetKey, 'value': '1'});
    });
  }

  static String _validatedBaseUrl(ConfiguredSourceType type, String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const FormatException('来源地址必须是 HTTPS URL');
    }
    final normalized = uri.toString().replaceFirst(RegExp(r'/+$'), '');
    if (type == ConfiguredSourceType.copyMangaWeb &&
        normalized != 'https://www.copy20.com') {
      throw const FormatException('拷贝漫画网页适配器仅支持已核对的地址');
    }
    if (type == ConfiguredSourceType.zaimanhua &&
        normalized != 'https://v4api.zaimanhua.com/app/v1') {
      throw const FormatException('再漫画适配器仅支持已验证的 API 地址');
    }
    if ((type == ConfiguredSourceType.dm5 ||
            type == ConfiguredSourceType.dm5Domestic) &&
        normalized != 'https://www.dm5.com') {
      throw const FormatException('动漫屋适配器仅支持已核对的官网地址');
    }
    if (type == ConfiguredSourceType.guazi &&
        normalized != 'https://www.guazimanhua.com') {
      throw const FormatException('瓜子适配器仅支持已核对的官网地址');
    }
    return normalized;
  }

  static String _validatedDisplayName(String value) {
    final name = value.trim();
    if (name.isEmpty || name.length > 80) {
      throw const FormatException('来源名称需为 1 至 80 字');
    }
    return name;
  }

  Future<List<SourceConfiguration>> sourceConfigurations() async {
    final rows = await _db.query(
      'source_configs',
      orderBy: 'created_at ASC, id ASC',
    );
    return [
      for (final row in rows)
        SourceConfiguration(
          id: row['id'] as String,
          type: ConfiguredSourceType.values.byName(row['type'] as String),
          baseUrl: row['base_url'] as String,
          displayName: row['display_name'] as String,
          enabled: (row['enabled'] as int) == 1,
        ),
    ];
  }

  Future<SourceConfiguration> addSourceConfiguration({
    required ConfiguredSourceType type,
    required String baseUrl,
    required String displayName,
    bool enabled = false,
  }) async {
    final url = _validatedBaseUrl(type, baseUrl);
    final name = _validatedDisplayName(displayName);
    final random = Random.secure();
    final id =
        'user-${List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.insert('source_configs', {
      'id': id,
      'type': type.name,
      'base_url': url,
      'display_name': name,
      'enabled': enabled ? 1 : 0,
      'created_at': now,
      'updated_at': now,
    });
    return SourceConfiguration(
      id: id,
      type: type,
      baseUrl: url,
      displayName: name,
      enabled: enabled,
    );
  }

  Future<void> updateSourceConfiguration(SourceConfiguration config) async {
    if (!RegExp(r'^[a-z0-9][a-z0-9-]{0,63}$').hasMatch(config.id)) {
      throw const FormatException('来源 ID 无效');
    }
    final url = _validatedBaseUrl(config.type, config.baseUrl);
    final name = _validatedDisplayName(config.displayName);
    final count = await _db.update(
      'source_configs',
      {
        'type': config.type.name,
        'base_url': url,
        'display_name': name,
        'enabled': config.enabled ? 1 : 0,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [config.id],
    );
    if (count != 1) throw StateError('来源配置不存在');
  }

  Future<void> setSourceEnabled(String id, bool enabled) async {
    final count = await _db.update(
      'source_configs',
      {
        'enabled': enabled ? 1 : 0,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    if (count != 1) throw StateError('来源配置不存在');
  }

  Future<void> deleteSourceConfiguration(String id) async {
    await _db.transaction((txn) async {
      final count = await txn.delete(
        'source_configs',
        where: 'id = ?',
        whereArgs: [id],
      );
      if (count != 1) throw StateError('来源配置不存在');
      await txn.delete(
        'preferences',
        where: 'key = ?',
        whereArgs: ['source-check:$id'],
      );
    });
  }

  Future<void> close() => _db.close();

  Future<bool> get legacyMigrationComplete async => (await _db.query(
    'app_meta',
    where: 'key = ?',
    whereArgs: [_migrationKey],
    limit: 1,
  )).isNotEmpty;

  Future<void> _migrateLegacy(
    SharedPreferences prefs,
    MigrationHook? hook,
  ) async {
    if (await legacyMigrationComplete) return;
    final books = await _readLegacyLibrary(comicsRoot);
    final saved = prefs.getStringList('paopao:saved') ?? const <String>[];
    final searches = prefs.getStringList('paopao:searches') ?? const <String>[];
    final modes = <({String sourceId, String comicId, String mode})>[];
    final progress =
        <
          ({
            String sourceId,
            String comicId,
            String chapterId,
            int pageIndex,
            int updatedAt,
          })
        >[];
    for (final key in prefs.getKeys()) {
      if (key.startsWith('paopao:mode:')) {
        final identity = _parseIdentity(key.substring('paopao:mode:'.length));
        final mode = prefs.getString(key);
        if (identity != null && mode != null) {
          modes.add((sourceId: identity.$1, comicId: identity.$2, mode: mode));
        }
      }
      if (key.startsWith('paopao:progress:') && key.endsWith(':chapter')) {
        final identity = _parseIdentity(
          key.substring(
            'paopao:progress:'.length,
            key.length - ':chapter'.length,
          ),
        );
        final chapterId = prefs.getString(key);
        if (identity != null && chapterId != null && chapterId.isNotEmpty) {
          final prefix = 'paopao:progress:${identity.$1}:${identity.$2}';
          progress.add((
            sourceId: identity.$1,
            comicId: identity.$2,
            chapterId: chapterId,
            pageIndex: prefs.getInt('$prefix:page') ?? 0,
            updatedAt: prefs.getInt('$prefix:time') ?? 0,
          ));
        }
      }
    }
    await hook?.call(MigrationStage.afterLegacyRead);
    await _db.transaction((txn) async {
      // A second opener may have committed while this opener read legacy data.
      if ((await txn.query(
        'app_meta',
        where: 'key = ?',
        whereArgs: [_migrationKey],
        limit: 1,
      )).isNotEmpty) {
        return;
      }
      for (final book in books) {
        await _insertLocalBook(txn, book);
      }
      await hook?.call(MigrationStage.duringWrite);
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final key in saved.toSet()) {
        final identity = _parseIdentity(key);
        if (identity == null) continue;
        await txn.insert('saved_comics', {
          'source_id': identity.$1,
          'comic_id': identity.$2,
          'saved_at': now,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      for (final item in progress) {
        await txn.insert('reading_progress', {
          'source_id': item.sourceId,
          'comic_id': item.comicId,
          'chapter_id': item.chapterId,
          'page_index': item.pageIndex,
          'updated_at': item.updatedAt,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      for (final item in modes) {
        await txn.insert('preferences', {
          'key': 'mode:${item.sourceId}:${item.comicId}',
          'value': jsonEncode(item.mode),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      final defaultMode =
          prefs.getString('paopao:default-mode') ??
          ((prefs.getBool('vertical') ?? false) ? 'vertical' : 'ltr');
      await txn.insert('preferences', {
        'key': 'default_mode',
        'value': jsonEncode(defaultMode),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      for (var i = 0; i < searches.length; i++) {
        if (searches[i].trim().isEmpty) continue;
        await txn.insert('search_history', {
          'query': searches[i],
          'recent_order': i,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await hook?.call(MigrationStage.beforeCommit);
      await txn.insert('app_meta', {'key': _migrationKey, 'value': '1'});
    });
    await hook?.call(MigrationStage.afterCommit);
  }

  static (String, String)? _parseIdentity(String value) {
    final colon = value.indexOf(':');
    if (colon <= 0 || colon == value.length - 1) return null;
    return (value.substring(0, colon), value.substring(colon + 1));
  }

  Future<ReaderPosition?> readPosition(String sourceId, String comicId) async {
    final rows = await _db.query(
      'reading_progress',
      where: 'source_id = ? AND comic_id = ?',
      whereArgs: [sourceId, comicId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    return ReaderPosition(
      row['chapter_id'] as String,
      row['page_index'] as int,
      row['updated_at'] as int,
      chapterNumber: row['chapter_number'] as int?,
    );
  }

  Future<void> savePosition(
    String sourceId,
    String comicId,
    String chapterId,
    int pageIndex, {
    int? chapterNumber,
  }) async {
    if (sourceId.isEmpty ||
        comicId.isEmpty ||
        chapterId.isEmpty ||
        pageIndex < 0 ||
        (chapterNumber != null && chapterNumber <= 0)) {
      throw ArgumentError('无效阅读进度');
    }
    await _db.insert('reading_progress', {
      'source_id': sourceId,
      'comic_id': comicId,
      'chapter_id': chapterId,
      'page_index': pageIndex,
      'updated_at': DateTime.now().millisecondsSinceEpoch,
      'chapter_number': chapterNumber,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> saveOnlineComic(Comic comic) async {
    if (comic.sourceId.isEmpty ||
        comic.id.isEmpty ||
        comic.title.isEmpty ||
        comic.sourceId == 'local-zip') {
      throw ArgumentError('无效在线作品');
    }
    await _db.transaction((txn) async {
      final old = await txn.query(
        'online_comics',
        where: 'source_id = ? AND comic_id = ?',
        whereArgs: [comic.sourceId, comic.id],
        limit: 1,
      );
      final previous = old.isEmpty ? null : _onlineComicFromRow(old.single);
      final cover = comic.cover?.isNotEmpty == true
          ? comic.cover
          : previous?.cover;
      final headers = comic.coverHeaders.isNotEmpty
          ? comic.coverHeaders
          : previous?.coverHeaders ?? const <String, String>{};
      final tags = comic.tags.isNotEmpty ? comic.tags : previous?.tags ?? [];
      final synopsis = comic.synopsis.isNotEmpty
          ? comic.synopsis
          : previous?.synopsis ?? '';
      await txn.insert('online_comics', {
        'source_id': comic.sourceId,
        'comic_id': comic.id,
        'title': comic.title,
        'cover': cover,
        'cover_headers': jsonEncode(headers),
        'tags': jsonEncode([
          for (final tag in tags) {'name': tag.name, 'slug': tag.slug},
        ]),
        'synopsis': synopsis,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  Comic _onlineComicFromRow(Map<String, Object?> row) {
    final rawHeaders = jsonDecode(row['cover_headers'] as String);
    final rawTags = jsonDecode(row['tags'] as String);
    final headers = <String, String>{};
    if (rawHeaders is Map) {
      for (final entry in rawHeaders.entries) {
        if (entry.key is String && entry.value is String) {
          headers[entry.key as String] = entry.value as String;
        }
      }
    }
    final tags = <ComicTag>[];
    if (rawTags is List) {
      for (final item in rawTags) {
        if (item is Map && item['name'] is String) {
          tags.add(
            ComicTag(
              name: item['name'] as String,
              slug: item['slug'] is String ? item['slug'] as String : null,
            ),
          );
        }
      }
    }
    return Comic.withCoverHeaders(
      id: row['comic_id'] as String,
      title: row['title'] as String,
      sourceId: row['source_id'] as String,
      cover: row['cover'] as String?,
      coverHeaders: headers,
      tags: tags,
      synopsis: row['synopsis'] as String,
    );
  }

  Future<List<Comic>> savedOnlineComics() async {
    final rows = await _db.rawQuery('''
      SELECT s.source_id, s.comic_id, o.title, o.cover, o.cover_headers,
        o.tags, o.synopsis FROM saved_comics AS s
      LEFT JOIN online_comics AS o ON o.source_id=s.source_id AND o.comic_id=s.comic_id
      WHERE s.source_id <> 'local-zip'
      ORDER BY s.saved_at DESC, s.source_id, s.comic_id''');
    return [for (final row in rows) _comicOrPlaceholder(row)];
  }

  Comic _comicOrPlaceholder(Map<String, Object?> row) => row['title'] == null
      ? Comic(
          id: row['comic_id'] as String,
          sourceId: row['source_id'] as String,
          title: '待重新连接 · ${row['comic_id']}',
        )
      : _onlineComicFromRow(row);

  Future<SavedOnlineComicPage> savedOnlineComicPage({
    String? cursor,
    int limit = 20,
  }) async {
    if (limit < 1 || limit > 50) throw RangeError.range(limit, 1, 50);
    (int, String, String)? after;
    if (cursor != null) {
      try {
        final decoded = jsonDecode(
          utf8.decode(base64Url.decode(base64Url.normalize(cursor))),
        );
        if (decoded is! List ||
            decoded.length != 3 ||
            decoded[0] is! int ||
            decoded[1] is! String ||
            decoded[2] is! String) {
          throw const FormatException('无效书架游标');
        }
        after = (decoded[0] as int, decoded[1] as String, decoded[2] as String);
      } on Exception {
        throw const FormatException('无效书架游标');
      }
    }
    final rows = await _db.rawQuery(
      '''
      SELECT s.source_id, s.comic_id, s.saved_at, o.title, o.cover,
        o.cover_headers, o.tags, o.synopsis
      FROM saved_comics AS s LEFT JOIN online_comics AS o
        ON o.source_id=s.source_id AND o.comic_id=s.comic_id
      WHERE s.source_id <> 'local-zip'
        AND (? IS NULL OR s.saved_at < ?
          OR (s.saved_at = ? AND s.source_id > ?)
          OR (s.saved_at = ? AND s.source_id = ? AND s.comic_id > ?))
      ORDER BY s.saved_at DESC, s.source_id, s.comic_id LIMIT ?''',
      [
        after?.$1,
        after?.$1,
        after?.$1,
        after?.$2,
        after?.$1,
        after?.$2,
        after?.$3,
        limit + 1,
      ],
    );
    final visible = rows.take(limit).toList();
    for (final row in visible.where((row) => row['title'] == null)) {
      final recovered = await _recoverOnlineComicFromMetadata(
        row['source_id'] as String,
        row['comic_id'] as String,
      );
      if (recovered != null) await saveOnlineComic(recovered);
    }
    final refreshed = <SavedOnlineComicItem>[];
    for (final row in visible) {
      final sourceId = row['source_id'] as String;
      final comicId = row['comic_id'] as String;
      final snapshot = row['title'] == null
          ? (await _db.query(
              'online_comics',
              where: 'source_id = ? AND comic_id = ?',
              whereArgs: [sourceId, comicId],
              limit: 1,
            )).firstOrNull
          : row;
      refreshed.add(
        SavedOnlineComicItem(
          _comicOrPlaceholder(snapshot ?? row),
          row['saved_at'] as int,
          snapshot == null,
        ),
      );
    }
    final last = visible.lastOrNull;
    final next = rows.length > limit && last != null
        ? base64Url.encode(
            utf8.encode(
              jsonEncode([
                last['saved_at'],
                last['source_id'],
                last['comic_id'],
              ]),
            ),
          )
        : null;
    return SavedOnlineComicPage(List.unmodifiable(refreshed), next);
  }

  Future<Comic?> _recoverOnlineComicFromMetadata(
    String sourceId,
    String comicId,
  ) async {
    if (sourceId == 'peppercarrot-ja' && comicId == 'peppercarrot') {
      return (await PepperCarrotSource().comics()).single;
    }
    final configs = await _db.query(
      'source_configs',
      columns: ['type'],
      where: 'id = ?',
      whereArgs: [sourceId],
      limit: 1,
    );
    final isCopy = configs.firstOrNull?['type'] == 'copyMangaWeb';
    final rows = await _db.query(
      'source_metadata',
      columns: ['payload'],
      where: 'source_id = ?',
      whereArgs: [sourceId],
      orderBy: 'expires_at DESC, metadata_key DESC',
      limit: 100,
    );
    var inspected = 0;
    Comic? found;
    void scan(Object? value, int depth) {
      if (found != null || depth > 6 || inspected++ > 5000) return;
      if (value is List) {
        for (final item in value) {
          scan(item, depth + 1);
          if (found != null) return;
        }
      } else if (value is Map) {
        final id =
            value['path_word'] ??
            ((value['comic_id'] is int && (value['comic_id'] as int) > 0)
                ? value['comic_id']
                : value['id']);
        final title = value['title'] ?? value['name'];
        if ('$id' == comicId && title is String && title.trim().isNotEmpty) {
          final rawCover = value['cover'];
          final cover =
              rawCover is String && Uri.tryParse(rawCover)?.scheme == 'https'
              ? rawCover
              : null;
          final headers = <String, String>{};
          if (cover != null && isCopy) {
            headers['Referer'] = 'https://www.copy20.com/comic/$comicId';
          }
          found = Comic.withCoverHeaders(
            id: comicId,
            title: title.trim(),
            sourceId: sourceId,
            cover: cover,
            coverHeaders: headers,
          );
          return;
        }
        for (final nested in value.values) {
          scan(nested, depth + 1);
          if (found != null) return;
        }
      }
    }

    for (final row in rows) {
      try {
        scan(jsonDecode(row['payload'] as String), 0);
      } on FormatException {
        // A damaged old metadata row cannot remove the saved comic key.
      }
      if (found != null || inspected > 5000) break;
    }
    return found;
  }

  Future<List<({Comic comic, ReaderPosition position})>>
  recentOnlineComics() async {
    final rows = await _db.rawQuery('''
      SELECT r.source_id, r.comic_id, o.title, o.cover, o.cover_headers,
        o.tags, o.synopsis, r.chapter_id, r.chapter_number, r.page_index,
        r.updated_at AS progress_at
      FROM reading_progress AS r
      LEFT JOIN online_comics AS o
        ON o.source_id=r.source_id AND o.comic_id=r.comic_id
      WHERE r.source_id <> 'local-zip'
      ORDER BY r.updated_at DESC, r.source_id, r.comic_id''');
    final result = <({Comic comic, ReaderPosition position})>[];
    for (final row in rows) {
      Comic? snapshot;
      if (row['title'] == null) {
        try {
          snapshot = await _recoverOnlineComicFromMetadata(
            row['source_id'] as String,
            row['comic_id'] as String,
          );
          if (snapshot != null) await saveOnlineComic(snapshot);
        } on Exception {
          // Progress remains visible even when old metadata is damaged.
        }
      }
      snapshot ??= _comicOrPlaceholder(row);
      result.add((
        comic: snapshot,
        position: ReaderPosition(
          row['chapter_id'] as String,
          row['page_index'] as int,
          row['progress_at'] as int,
          chapterNumber: row['chapter_number'] as int?,
        ),
      ));
    }
    return result;
  }

  Future<void> clearProgress(String sourceId, String comicId) async {
    final prefix = 'paopao:progress:$sourceId:$comicId';
    for (final suffix in ['chapter', 'page', 'time']) {
      await _legacyPrefs.remove('$prefix:$suffix');
    }
    await _db.transaction((txn) async {
      await txn.delete(
        'reading_progress',
        where: 'source_id = ? AND comic_id = ?',
        whereArgs: [sourceId, comicId],
      );
    });
  }

  Future<void> clearReadingHistory() async {
    for (final key in _legacyPrefs.getKeys().where(
      (key) => key.startsWith('paopao:progress:'),
    )) {
      await _legacyPrefs.remove(key);
    }
    await _db.transaction((txn) async {
      await txn.delete('reading_progress');
    });
  }

  Future<String?> readMode(String sourceId, String comicId) =>
      readStringPreference('mode:$sourceId:$comicId');
  Future<void> saveMode(String sourceId, String comicId, String mode) =>
      setStringPreference('mode:$sourceId:$comicId', mode);
  Future<String> readDefaultMode() async =>
      await readStringPreference('default_mode') ?? 'ltr';
  Future<void> saveDefaultMode(String mode) =>
      setStringPreference('default_mode', mode);

  Future<String?> readStringPreference(String key) async {
    final rows = await _db.query(
      'preferences',
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final value = jsonDecode(rows.single['value'] as String);
    return value is String ? value : null;
  }

  Future<void> setStringPreference(String key, String value) async {
    await _db.insert('preferences', {
      'key': key,
      'value': jsonEncode(value),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  static String _themeSelectionKey(String sourceId, String themeSlug) {
    if (sourceId.isEmpty ||
        sourceId.length > 120 ||
        themeSlug.isEmpty ||
        themeSlug.length > 120) {
      throw const FormatException('来源或题材 ID 无效');
    }
    return 'theme-selection:${Uri.encodeComponent(sourceId)}:${Uri.encodeComponent(themeSlug)}';
  }

  Future<int> themeSelectionCount(String sourceId, String themeSlug) async {
    final key = _themeSelectionKey(sourceId, themeSlug);
    final rows = await _db.query(
      'preferences',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) return 0;
    try {
      final value = jsonDecode(rows.single['value'] as String);
      return value is int && value >= 0 ? value : 0;
    } on FormatException {
      return 0;
    }
  }

  /// Atomic, device-only selection count. No cross-user metric is inferred.
  Future<void> recordThemeSelection(String sourceId, String themeSlug) async {
    final key = _themeSelectionKey(sourceId, themeSlug);
    await _db.transaction((txn) async {
      final rows = await txn.query(
        'preferences',
        columns: ['value'],
        where: 'key = ?',
        whereArgs: [key],
        limit: 1,
      );
      var count = 0;
      if (rows.isNotEmpty) {
        try {
          final value = jsonDecode(rows.single['value'] as String);
          if (value is int && value >= 0) count = value;
        } on FormatException {
          // A corrupt preference is treated as no prior selections.
        }
      }
      await txn.insert('preferences', {
        'key': key,
        'value': jsonEncode(count + 1),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  Future<List<String>> savedComicKeys() async {
    final rows = await _db.query('saved_comics', orderBy: 'saved_at DESC');
    return [for (final row in rows) '${row['source_id']}:${row['comic_id']}'];
  }

  Future<bool> isSaved(String sourceId, String comicId) async =>
      (await _db.query(
        'saved_comics',
        where: 'source_id = ? AND comic_id = ?',
        whereArgs: [sourceId, comicId],
        limit: 1,
      )).isNotEmpty;

  Future<void> setSaved(String sourceId, String comicId, bool saved) async {
    if (saved) {
      await _db.insert('saved_comics', {
        'source_id': sourceId,
        'comic_id': comicId,
        'saved_at': DateTime.now().millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    } else {
      await _db.delete(
        'saved_comics',
        where: 'source_id = ? AND comic_id = ?',
        whereArgs: [sourceId, comicId],
      );
    }
  }

  Future<List<String>> recentSearches() async {
    final rows = await _db.query(
      'search_history',
      orderBy: 'recent_order ASC',
      limit: 8,
    );
    return [for (final row in rows) row['query'] as String];
  }

  Future<void> addSearch(String query) async {
    final text = query.trim();
    if (text.isEmpty) return;
    await _db.transaction((txn) async {
      final existing = await txn.query(
        'search_history',
        orderBy: 'recent_order ASC',
      );
      final values = [
        text,
        for (final row in existing)
          if (row['query'] != text) row['query'] as String,
      ].take(8).toList();
      await txn.delete('search_history');
      for (var i = 0; i < values.length; i++) {
        await txn.insert('search_history', {
          'query': values[i],
          'recent_order': i,
        });
      }
    });
  }

  Future<void> clearSearchHistory() =>
      _db.delete('search_history').then((_) {});

  static String _cacheRootKey(Directory root) {
    final path = p.normalize(root.absolute.path);
    return Platform.isWindows ? path.toLowerCase() : path;
  }

  static bool _officialCacheUrl(String url) {
    final uri = Uri.tryParse(url);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host == 'www.peppercarrot.com' &&
        !uri.hasQuery &&
        !uri.hasFragment &&
        RegExp(
          r'^/0_sources/ep\d+_[A-Za-z0-9-]+/low-res/ja_[^/]+\.(?:jpe?g|png|gif|webp)$',
          caseSensitive: false,
        ).hasMatch(uri.path);
  }

  /// Imports valid entries from the old JSON index once. The JSON file and
  /// images remain available if opening SQLite fails on a later launch.
  Future<void> migratePageCacheIndex(Directory root) async {
    final key = _cacheRootKey(root);
    final marker = 'page-cache-v1:$key';
    if ((await _db.query(
      'app_meta',
      where: 'key = ?',
      whereArgs: [marker],
      limit: 1,
    )).isNotEmpty) {
      return;
    }
    final entries = <String, PageCacheRecord>{};
    final index = File(p.join(root.path, 'index.json'));
    if (await index.exists()) {
      try {
        final raw = jsonDecode(await index.readAsString());
        if (raw is! Map<String, dynamic> ||
            raw['version'] != 1 ||
            raw['entries'] is! Map<String, dynamic>) {
          throw const FormatException('旧页缓存索引损坏');
        }
        for (final item in (raw['entries'] as Map<String, dynamic>).entries) {
          final value = item.value;
          if (!_officialCacheUrl(item.key) || value is! Map<String, dynamic>) {
            continue;
          }
          final size = value['size'];
          final digest = value['sha256'];
          final access = value['access'];
          if (size is! int ||
              size <= 0 ||
              digest is! String ||
              !RegExp(r'^[0-9a-f]{64}$').hasMatch(digest) ||
              access is! int ||
              access < 0) {
            continue;
          }
          final name = '${sha256.convert(utf8.encode(item.key))}.img';
          final file = File(p.join(root.path, name));
          if (!await file.exists() || await file.length() != size) continue;
          if ((await sha256.bind(file.openRead()).first).toString() != digest) {
            continue;
          }
          entries[item.key] = PageCacheRecord(size, digest, access);
        }
      } on FormatException {
        // The online cache is disposable. Keep the old file for rollback,
        // and allow fresh pages to populate SQLite.
      }
    }
    await _db.transaction((txn) async {
      if ((await txn.query(
        'app_meta',
        where: 'key = ?',
        whereArgs: [marker],
        limit: 1,
      )).isNotEmpty) {
        return;
      }
      for (final item in entries.entries) {
        await txn.insert('page_cache', {
          'cache_root': key,
          'url': item.key,
          'file_name': '${sha256.convert(utf8.encode(item.key))}.img',
          'byte_size': item.value.byteSize,
          'sha256': item.value.sha256,
          'last_access': item.value.lastAccess,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await txn.insert('app_meta', {'key': marker, 'value': '1'});
    });
  }

  Future<Map<String, PageCacheRecord>> readPageCacheIndex(
    Directory root,
  ) async {
    await migratePageCacheIndex(root);
    final rows = await _db.query(
      'page_cache',
      where: 'cache_root = ?',
      whereArgs: [_cacheRootKey(root)],
    );
    return {
      for (final row in rows)
        row['url'] as String: PageCacheRecord(
          row['byte_size'] as int,
          row['sha256'] as String,
          row['last_access'] as int,
        ),
    };
  }

  Future<void> replacePageCacheIndex(
    Directory root,
    Map<String, PageCacheRecord> entries,
  ) async {
    await migratePageCacheIndex(root);
    final key = _cacheRootKey(root);
    await _db.transaction((txn) async {
      await txn.delete('page_cache', where: 'cache_root = ?', whereArgs: [key]);
      for (final item in entries.entries) {
        if (!_officialCacheUrl(item.key) ||
            item.value.byteSize <= 0 ||
            !RegExp(r'^[0-9a-f]{64}$').hasMatch(item.value.sha256)) {
          throw const FormatException('页缓存索引记录无效');
        }
        await txn.insert('page_cache', {
          'cache_root': key,
          'url': item.key,
          'file_name': '${sha256.convert(utf8.encode(item.key))}.img',
          'byte_size': item.value.byteSize,
          'sha256': item.value.sha256,
          'last_access': item.value.lastAccess,
        });
      }
    });
  }

  /// Stable page identities for configured online sources live in a separate
  /// cache root from Pepper&Carrot's URL-keyed index.
  Future<Map<String, PageCacheRecord>> readOnlinePageCacheIndex(
    Directory root,
  ) async {
    final rows = await _db.query(
      'page_cache',
      where: 'cache_root = ?',
      whereArgs: [_cacheRootKey(root)],
    );
    return {
      for (final row in rows)
        row['url'] as String: PageCacheRecord(
          row['byte_size'] as int,
          row['sha256'] as String,
          row['last_access'] as int,
        ),
    };
  }

  Future<void> replaceOnlinePageCacheIndex(
    Directory root,
    Map<String, PageCacheRecord> entries,
  ) async {
    final key = _cacheRootKey(root);
    await _db.transaction((txn) async {
      await txn.delete('page_cache', where: 'cache_root = ?', whereArgs: [key]);
      for (final item in entries.entries) {
        if (!item.key.startsWith('online-page:') ||
            item.key.length > 400 ||
            item.value.byteSize <= 0 ||
            !RegExp(r'^[0-9a-f]{64}$').hasMatch(item.value.sha256)) {
          throw const FormatException('在线页缓存索引记录无效');
        }
        await txn.insert('page_cache', {
          'cache_root': key,
          'url': item.key,
          'file_name': '${sha256.convert(utf8.encode(item.key))}.img',
          'byte_size': item.value.byteSize,
          'sha256': item.value.sha256,
          'last_access': item.value.lastAccess,
        });
      }
    });
  }

  /// JSON-shaped records let LocalZipSource keep its existing Comic/Chapter API.
  Future<List<Map<String, dynamic>>> readLocalLibrary() async {
    final comics = await _db.query(
      'local_comics',
      orderBy: 'imported_at ASC, id ASC',
    );
    final result = <Map<String, dynamic>>[];
    for (final comic in comics) {
      final comicId = comic['id'] as String;
      final chapters = await _db.query(
        'local_chapters',
        where: 'comic_id = ?',
        whereArgs: [comicId],
        orderBy: 'position ASC',
      );
      result.add({
        'id': comicId,
        'title': comic['title'],
        'chapters': [
          for (final chapter in chapters)
            {
              'id': chapter['id'],
              'title': chapter['title'],
              'pages': [
                for (final page in await _db.query(
                  'local_pages',
                  columns: ['file_name'],
                  where: 'comic_id = ? AND chapter_id = ?',
                  whereArgs: [comicId, chapter['id']],
                  orderBy: 'page_index ASC',
                ))
                  page['file_name'] as String,
              ],
            },
        ],
      });
    }
    return result;
  }

  Future<void> addLocalComic(Map<String, dynamic> book) async {
    final validated = await _validateBook(book, comicsRoot);
    await _db.transaction((txn) async => _insertLocalBook(txn, validated));
  }

  static Future<void> _insertLocalBook(Transaction txn, _LocalBook book) async {
    await txn.insert('local_comics', {
      'id': book.id,
      'title': book.title,
      'imported_at': DateTime.now().millisecondsSinceEpoch,
    });
    for (
      var chapterIndex = 0;
      chapterIndex < book.chapters.length;
      chapterIndex++
    ) {
      final chapter = book.chapters[chapterIndex];
      await txn.insert('local_chapters', {
        'comic_id': book.id,
        'id': chapter.id,
        'title': chapter.title,
        'position': chapterIndex + 1,
      });
      for (var pageIndex = 0; pageIndex < chapter.pages.length; pageIndex++) {
        final page = chapter.pages[pageIndex];
        await txn.insert('local_pages', {
          'comic_id': book.id,
          'chapter_id': chapter.id,
          'page_index': pageIndex,
          'file_name': page.name,
          'byte_size': page.size,
          'sha256': page.digest,
        });
      }
    }
  }
}

class _LocalBook {
  const _LocalBook(this.id, this.title, this.chapters);
  final String id;
  final String title;
  final List<_LocalChapter> chapters;
}

class _LocalChapter {
  const _LocalChapter(this.id, this.title, this.pages);
  final String id;
  final String title;
  final List<_LocalPage> pages;
}

class _LocalPage {
  const _LocalPage(this.name, this.size, this.digest);
  final String name;
  final int size;
  final String digest;
}

Future<List<_LocalBook>> _readLegacyLibrary(Directory root) async {
  final index = File(p.join(root.path, 'library.json'));
  if (!await index.exists()) return [];
  final decoded = jsonDecode(await index.readAsString());
  if (decoded is! List) throw const FormatException('旧本地书库索引损坏');
  final result = <_LocalBook>[];
  final ids = <String>{};
  for (final raw in decoded) {
    if (raw is! Map<String, dynamic>) {
      throw const FormatException('旧本地书库记录损坏');
    }
    final book = await _validateBook(raw, root);
    if (!ids.add(book.id)) throw const FormatException('旧本地书库 ID 重复');
    result.add(book);
  }
  return result;
}

Future<_LocalBook> _validateBook(
  Map<String, dynamic> raw,
  Directory root,
) async {
  final id = raw['id'];
  final title = raw['title'];
  final chapters = raw['chapters'];
  if (id is! String ||
      id.isEmpty ||
      p.basename(id) != id ||
      id == '.' ||
      id == '..' ||
      title is! String ||
      title.trim().isEmpty ||
      chapters is! List ||
      chapters.isEmpty) {
    throw const FormatException('本地书库作品字段损坏');
  }
  final directory = Directory(p.join(root.path, id));
  final result = <_LocalChapter>[];
  final chapterIds = <String>{};
  for (final rawChapter in chapters) {
    if (rawChapter is! Map<String, dynamic>) {
      throw const FormatException('本地书库章节字段损坏');
    }
    final chapterId = rawChapter['id'];
    final chapterTitle = rawChapter['title'];
    final names = rawChapter['pages'];
    if (chapterId is! String ||
        chapterId.isEmpty ||
        !chapterIds.add(chapterId) ||
        chapterTitle is! String ||
        chapterTitle.trim().isEmpty ||
        names is! List ||
        names.isEmpty) {
      throw const FormatException('本地书库章节字段损坏');
    }
    final pages = <_LocalPage>[];
    for (final name in names) {
      if (name is! String ||
          name.isEmpty ||
          p.basename(name) != name ||
          name == '.' ||
          name == '..') {
        throw const FormatException('本地书库页路径不安全');
      }
      final file = File(p.join(directory.path, name));
      if (!await file.exists()) throw FormatException('本地书库缺页：$id/$name');
      final size = await file.length();
      if (size <= 0) throw FormatException('本地书库空页：$id/$name');
      final digest = (await sha256.bind(file.openRead()).first).toString();
      pages.add(_LocalPage(name, size, digest));
    }
    result.add(_LocalChapter(chapterId, chapterTitle, pages));
  }
  return _LocalBook(id, title.trim(), result);
}
