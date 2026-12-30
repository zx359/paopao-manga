import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'app_database.dart';
import 'manga.dart';

class OnlinePageHttpException implements Exception {
  const OnlinePageHttpException(this.statusCode);

  final int statusCode;

  @override
  String toString() => '在线页图 HTTP $statusCode';
}

/// Private disk cache for configured online sources. Local ZIP pages and the
/// official Pepper&Carrot cache use different directories and indexes.
class OnlineChapterPageCache {
  OnlineChapterPageCache(
    this.root, {
    required this.database,
    this.maxBytes = 256 * 1024 * 1024,
    this.requestTimeout = const Duration(seconds: 25),
    http.Client? client,
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null {
    if (maxBytes <= 0 || requestTimeout <= Duration.zero) {
      throw ArgumentError('Invalid online page cache limit or timeout');
    }
  }

  static const maxPageBytes = 30 * 1024 * 1024;
  static const maxPrefetchPages = 6;
  static final _tails = <String, Future<void>>{};
  static final _epochs = <String, int>{};

  final Directory root;
  final AppDatabase database;
  final int maxBytes;
  final Duration requestTimeout;
  final http.Client _client;
  final bool _ownsClient;
  final _requests = <String, Future<ComicPage>>{};
  final _visibleRequests = <String>{};

  String get _rootKey {
    final normalized = p.normalize(root.absolute.path);
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  String _key(
    MangaSource source,
    Comic comic,
    Chapter chapter,
    int pageIndex,
    ComicPage page,
  ) {
    if (source.id != comic.sourceId || pageIndex < 0 || page.local) {
      throw const FormatException('在线页缓存身份无效');
    }
    final uri = Uri.tryParse(page.location);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.hasFragment) {
      throw const FormatException('在线页图地址不是 HTTPS');
    }
    final stableQuery = Map<String, String>.of(uri.queryParameters)
      ..remove('sign')
      ..remove('t');
    final canonical = uri.replace(queryParameters: stableQuery).toString();
    final identity = jsonEncode([
      source.id,
      comic.id,
      chapter.id,
      pageIndex,
      canonical,
    ]);
    return 'online-page:${sha256.convert(utf8.encode(identity))}';
  }

  File _file(String key) =>
      File(p.join(root.path, '${sha256.convert(utf8.encode(key))}.img'));

  Future<T> _locked<T>(Future<T> Function() action) async {
    final key = _rootKey;
    final previous = _tails[key];
    final done = Completer<void>();
    _tails[key] = done.future;
    try {
      if (previous != null) await previous;
      await root.create(recursive: true);
      return await action();
    } finally {
      if (identical(_tails[key], done.future)) _tails.remove(key);
      done.complete();
    }
  }

  Future<Map<String, PageCacheRecord>> _index() =>
      database.readOnlinePageCacheIndex(root);

  Future<String> _digest(File file) async =>
      (await sha256.bind(file.openRead()).first).toString();

  Future<ComicPage?> _cached(String key, {required bool visible}) =>
      _locked(() async {
        final entries = await _index();
        final record = entries[key];
        if (record == null) return null;
        final file = _file(key);
        if (!await file.exists() ||
            await file.length() != record.byteSize ||
            await _digest(file) != record.sha256) {
          entries.remove(key);
          await database.replaceOnlinePageCacheIndex(root, entries);
          if (await file.exists()) await file.delete();
          return null;
        }
        final now = DateTime.now().microsecondsSinceEpoch;
        // A warm visible page can be opened several times during one reader
        // session. Avoid rewriting the whole SQLite index on every rebuild.
        if (visible &&
            (record.lastAccess == 0 ||
                now - record.lastAccess > const Duration(seconds: 30).inMicroseconds)) {
          entries[key] = PageCacheRecord(record.byteSize, record.sha256, now);
          try {
            await database.replaceOnlinePageCacheIndex(root, entries);
          } on Exception {
            // Valid offline bytes remain usable if access bookkeeping fails.
          }
        }
        return ComicPage(file.path, local: true);
      });

  Future<ComicPage> resolve({
    required MangaSource source,
    required Comic comic,
    required Chapter chapter,
    required int pageIndex,
    required ComicPage page,
  }) {
    if (page.local) return Future.value(page);
    final key = _key(source, comic, chapter, pageIndex, page);
    _visibleRequests.add(key);
    final existing = _requests[key];
    if (existing != null) return existing;
    final loading = _resolve(key, page);
    _requests[key] = loading;
    loading.then<void>(
      (_) {
        _requests.remove(key);
        _visibleRequests.remove(key);
      },
      onError: (Object _, StackTrace _) {
        _requests.remove(key);
        _visibleRequests.remove(key);
      },
    );
    return loading;
  }

  Future<ComicPage> _resolve(String key, ComicPage page) async {
    final hit = await _cached(key, visible: _visibleRequests.contains(key));
    if (hit != null) return hit;
    final epoch = _epochs[_rootKey] ?? 0;
    final response = await _client
        .send(
          http.Request('GET', Uri.parse(page.location))
            ..headers.addAll(page.headers),
        )
        .timeout(requestTimeout);
    if (response.statusCode != 200) {
      await response.stream.drain<void>();
      throw OnlinePageHttpException(response.statusCode);
    }
    final mime = response.headers['content-type']
        ?.split(';')
        .first
        .trim()
        .toLowerCase();
    if (mime == null ||
        (!mime.startsWith('image/') &&
            mime != 'application/octet-stream' &&
            mime != 'binary/octet-stream')) {
      await response.stream.drain<void>();
      throw const FormatException('在线页图响应不是图片');
    }
    if (response.contentLength != null &&
        response.contentLength! > maxPageBytes) {
      await response.stream.drain<void>();
      throw const FormatException('在线页图超过 30 MB');
    }
    final bytes = <int>[];
    await response.stream
        .fold<void>(null, (_, chunk) {
          bytes.addAll(chunk);
          if (bytes.length > maxPageBytes) {
            throw const FormatException('在线页图超过 30 MB');
          }
        })
        .timeout(requestTimeout);
    if (bytes.isEmpty ||
        (response.contentLength != null &&
            bytes.length != response.contentLength)) {
      throw const FormatException('在线页图为空或响应不完整');
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(
      Uint8List.fromList(bytes),
    );
    ui.ImageDescriptor? descriptor;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final codec = await descriptor.instantiateCodec();
      try {
        final frame = await codec.getNextFrame();
        frame.image.dispose();
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor?.dispose();
      buffer.dispose();
    }
    final temp = File(
      '${_file(key).path}.${Random.secure().nextInt(1 << 32)}.tmp',
    );
    await root.create(recursive: true);
    try {
      await temp.writeAsBytes(bytes, flush: true);
      return await _locked(() async {
        if ((_epochs[_rootKey] ?? 0) != epoch) {
          throw StateError('在线页缓存已清理');
        }
        final existing = await _cachedWithoutLock(key);
        if (existing != null) return existing;
        final entries = await _index();
        if (!_visibleRequests.contains(key)) {
          final occupied = entries.values.fold<int>(
            0,
            (sum, record) => sum + record.byteSize,
          );
          final coldBytes = entries.values
              .where((record) => record.lastAccess == 0)
              .fold<int>(0, (sum, record) => sum + record.byteSize);
          if (occupied - coldBytes + bytes.length > maxBytes) {
            return page;
          }
        }
        final file = _file(key);
        if (await file.exists()) await file.delete();
        await temp.rename(file.path);
        entries[key] = PageCacheRecord(
          bytes.length,
          sha256.convert(bytes).toString(),
          _visibleRequests.contains(key)
              ? DateTime.now().microsecondsSinceEpoch
              : 0,
        );
        await _evict(entries, protectedKey: key);
        try {
          await database.replaceOnlinePageCacheIndex(root, entries);
        } on Exception {
          if (await file.exists()) await file.delete();
          rethrow;
        }
        return ComicPage(file.path, local: true);
      });
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  Future<ComicPage?> _cachedWithoutLock(String key) async {
    final record = (await _index())[key];
    final file = _file(key);
    if (record != null &&
        await file.exists() &&
        await file.length() == record.byteSize &&
        await _digest(file) == record.sha256) {
      return ComicPage(file.path, local: true);
    }
    return null;
  }

  Future<void> _evict(
    Map<String, PageCacheRecord> entries, {
    required String protectedKey,
  }) async {
    var used = entries.values.fold<int>(0, (sum, item) => sum + item.byteSize);
    while (used > maxBytes && entries.length > 1) {
      final oldest = entries.entries
          .where((entry) => entry.key != protectedKey)
          .reduce((a, b) => a.value.lastAccess <= b.value.lastAccess ? a : b);
      used -= oldest.value.byteSize;
      entries.remove(oldest.key);
      final file = _file(oldest.key);
      if (await file.exists()) await file.delete();
    }
  }

  Future<void> prefetch({
    required MangaSource source,
    required Comic comic,
    required Chapter chapter,
    required List<ComicPage> pages,
    required int startIndex,
    int limit = 2,
  }) async {
    if (startIndex < 0 || limit < 0) {
      throw RangeError('预取页号或数量无效');
    }
    final end = min(pages.length, startIndex + min(limit, maxPrefetchPages));
    for (var batch = startIndex; batch < end; batch += 2) {
      await Future.wait([
        for (var index = batch; index < min(end, batch + 2); index++)
          _prefetchOne(
            source: source,
            comic: comic,
            chapter: chapter,
            pageIndex: index,
            page: pages[index],
          ),
      ]);
    }
  }

  Future<void> _prefetchOne({
    required MangaSource source,
    required Comic comic,
    required Chapter chapter,
    required int pageIndex,
    required ComicPage page,
  }) async {
    if (page.local) return;
    try {
      final key = _key(source, comic, chapter, pageIndex, page);
      final existing = _requests[key];
      if (existing != null) {
        await existing;
        return;
      }
      final loading = _resolve(key, page);
      _requests[key] = loading;
      try {
        await loading;
      } finally {
        if (identical(_requests[key], loading)) _requests.remove(key);
      }
    } on Exception {
      // A nearby page can be retried when it becomes visible.
    }
  }

  Future<void> invalidate({
    required MangaSource source,
    required Comic comic,
    required Chapter chapter,
    required int pageIndex,
    required ComicPage page,
  }) async {
    if (page.local) return;
    final key = _key(source, comic, chapter, pageIndex, page);
    final pending = _requests[key];
    if (pending != null) {
      try {
        await pending;
      } on Exception {
        /* No cached page. */
      }
    }
    await _locked(() async {
      final entries = await _index()
        ..remove(key);
      await database.replaceOnlinePageCacheIndex(root, entries);
      final file = _file(key);
      if (await file.exists()) await file.delete();
    });
  }

  Future<void> clearOnlineCache() async {
    await _locked(() async {
      _epochs[_rootKey] = (_epochs[_rootKey] ?? 0) + 1;
      final entries = await _index();
      await database.replaceOnlinePageCacheIndex(root, {});
      for (final key in entries.keys) {
        final file = _file(key);
        if (await file.exists()) await file.delete();
      }
    });
  }

  Future<int> get usedBytes => _locked(() async {
    final entries = await _index();
    return entries.values.fold<int>(0, (sum, record) => sum + record.byteSize);
  });

  void dispose() {
    if (_ownsClient) _client.close();
  }
}
