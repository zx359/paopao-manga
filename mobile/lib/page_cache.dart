import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'manga.dart';
import 'app_database.dart';

/// A bounded disk cache for the official Pepper&Carrot Japanese sample pages.
/// The caller supplies a persistent app-private directory, such as a folder in
/// getApplicationSupportDirectory(). Local ZIP pages are returned unchanged.
class OfficialPageCache {
  OfficialPageCache(
    this.root, {
    this.maxBytes = 128 * 1024 * 1024,
    this.requestTimeout = const Duration(seconds: 20),
    http.Client? client,
    this.database,
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null {
    if (maxBytes <= 0) throw ArgumentError.value(maxBytes, 'maxBytes');
    if (requestTimeout <= Duration.zero) {
      throw ArgumentError.value(requestTimeout, 'requestTimeout');
    }
  }

  static const maxPageBytes = 30 * 1024 * 1024;
  static final _officialPage = RegExp(
    r'^/0_sources/ep\d+_[A-Za-z0-9-]+/low-res/ja_[^/]+\.(?:jpe?g|png|gif|webp)$',
    caseSensitive: false,
  );
  static final _rootWriteTails = <String, Future<void>>{};
  static final _rootEpochs = <String, int>{};

  final Directory root;
  final int maxBytes;
  final Duration requestTimeout;
  final http.Client _client;
  final AppDatabase? database;
  final bool _ownsClient;
  final _entries = <String, _CacheEntry>{};
  final _requests = <String, Future<ComicPage>>{};
  final _prefetching = <String>{};
  Future<void>? _opening;
  int _access = 0;

  File get _index => File(p.join(root.path, 'index.json'));

  String get _rootKey {
    final normalized = p.normalize(root.absolute.path);
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  static bool _eligible(Comic comic, ComicPage page) {
    if (page.local ||
        comic.sourceId != 'peppercarrot-ja' ||
        comic.id != 'peppercarrot') {
      return false;
    }
    return _officialUrl(page.location);
  }

  static bool _officialUrl(String url) {
    final uri = Uri.tryParse(url);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host == 'www.peppercarrot.com' &&
        !uri.hasQuery &&
        !uri.hasFragment &&
        _officialPage.hasMatch(uri.path);
  }

  static String _key(String url) => sha256.convert(utf8.encode(url)).toString();
  File _pageFile(String url) => File(p.join(root.path, '${_key(url)}.img'));

  Future<void> _open() async {
    await root.create(recursive: true);
  }

  Future<void> _readLatestIndex() async {
    _entries.clear();
    _access = 0;
    var rejected = false;
    if (database != null) {
      final records = await database!.readPageCacheIndex(root);
      for (final item in records.entries) {
        if (!_officialUrl(item.key)) {
          rejected = true;
          continue;
        }
        _entries[item.key] = _CacheEntry(
          item.value.byteSize,
          item.value.sha256,
          item.value.lastAccess,
        );
        _access = max(_access, item.value.lastAccess);
      }
    } else if (await _index.exists()) {
      try {
        final raw = jsonDecode(await _index.readAsString());
        if (raw is! Map<String, dynamic> ||
            raw['version'] != 1 ||
            raw['entries'] is! Map) {
          throw const FormatException('页缓存索引损坏');
        }
        final records = raw['entries'] as Map<String, dynamic>;
        for (final item in records.entries) {
          if (!_officialUrl(item.key)) {
            rejected = true;
            continue;
          }
          if (item.value is! Map<String, dynamic>) continue;
          final value = item.value as Map<String, dynamic>;
          final size = value['size'];
          final digest = value['sha256'];
          final access = value['access'];
          if (size is int && size > 0 && digest is String && access is int) {
            _entries[item.key] = _CacheEntry(size, digest, access);
            _access = max(_access, access);
          }
        }
      } on FormatException {
        // This is disposable online cache data. Reset it so an online page can
        // be downloaded again, rather than blocking the reader permanently.
        await _index.delete();
      }
    }
    var changed = rejected;
    for (final url in _entries.keys.toList()) {
      final file = _pageFile(url);
      if (!await file.exists() || await file.length() != _entries[url]!.size) {
        _entries.remove(url);
        changed = true;
      }
    }
    var used = _entries.values.fold<int>(0, (sum, item) => sum + item.size);
    while (used > maxBytes && _entries.isNotEmpty) {
      final oldest = _entries.entries.reduce(
        (a, b) => a.value.access <= b.value.access ? a : b,
      );
      used -= oldest.value.size;
      _entries.remove(oldest.key);
      changed = true;
    }
    if (changed) await _save(_entries);
    // A process may have stopped between downloading and committing a page.
    final knownFiles = _entries.keys
        .map((url) => p.basename(_pageFile(url).path))
        .toSet();
    await for (final entity in root.list()) {
      if (entity is! File || entity.path == _index.path) continue;
      final name = p.basename(entity.path);
      if (name.endsWith('.tmp') ||
          (name.endsWith('.img') && !knownFiles.contains(name))) {
        await entity.delete();
      }
    }
  }

  Future<void> _ensureOpen() => _opening ??= _open();

  Future<T> _writeLocked<T>(Future<T> Function() action) async {
    final key = _rootKey;
    final previous = _rootWriteTails[key];
    final done = Completer<void>();
    final current = done.future;
    _rootWriteTails[key] = current;
    try {
      if (previous != null) await previous;
      await _readLatestIndex();
      return await action();
    } finally {
      if (identical(_rootWriteTails[key], current)) {
        _rootWriteTails.remove(key);
      }
      done.complete();
    }
  }

  Future<void> _save(Map<String, _CacheEntry> entries) async {
    if (database != null) {
      await database!.replacePageCacheIndex(root, {
        for (final item in entries.entries)
          item.key: PageCacheRecord(
            item.value.size,
            item.value.digest,
            item.value.access,
          ),
      });
      return;
    }
    final suffix = Random.secure().nextInt(1 << 32).toRadixString(16);
    final temp = File('${_index.path}.$suffix.tmp');
    try {
      await temp.writeAsString(
        jsonEncode({
          'version': 1,
          'entries': {
            for (final item in entries.entries) item.key: item.value.toJson(),
          },
        }),
        flush: true,
      );
      await temp.rename(_index.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  Future<String> _fileDigest(File file) async =>
      (await sha256.bind(file.openRead()).first).toString();

  Future<void> _checkDecoded(File file) async {
    final buffer = await ui.ImmutableBuffer.fromFilePath(file.path);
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
  }

  Future<ComicPage?> _cached(String url) => _writeLocked(() async {
    final record = _entries[url];
    if (record == null) return null;
    final file = _pageFile(url);
    final valid =
        await file.exists() &&
        await file.length() == record.size &&
        await _fileDigest(file) == record.digest;
    if (!valid) {
      final updated = Map<String, _CacheEntry>.of(_entries)..remove(url);
      await _save(updated);
      _entries.remove(url);
      if (await file.exists()) await file.delete();
      return null;
    }
    _entries[url] = _CacheEntry(record.size, record.digest, ++_access);
    // A failed access-time update must not make an intact offline page unreadable.
    try {
      await _save(_entries);
    } on FileSystemException {
      /* Keep the page. */
    }
    return ComicPage(file.path, local: true);
  });

  Future<ComicPage> resolve(Comic comic, ComicPage page) {
    if (!_eligible(comic, page)) return Future<ComicPage>.value(page);
    final existing = _requests[page.location];
    if (existing != null) return existing;
    final loading = _resolve(page.location);
    _requests[page.location] = loading;
    loading.then<void>(
      (_) {
        _requests.remove(page.location);
      },
      onError: (Object _, StackTrace _) {
        _requests.remove(page.location);
      },
    );
    return loading;
  }

  Future<ComicPage> _resolve(String url) async {
    await _ensureOpen();
    final hit = await _cached(url);
    if (hit != null) return hit;
    return _download(url);
  }

  Future<Never> _rejectResponse(
    http.StreamedResponse response,
    Object error,
  ) async {
    await response.stream.listen((_) {}).cancel();
    throw error;
  }

  Future<ComicPage> _download(String url) async {
    final epoch = _rootEpochs[_rootKey] ?? 0;
    final response = await _client
        .send(http.Request('GET', Uri.parse(url)))
        .timeout(requestTimeout);
    if (response.statusCode != 200) {
      return _rejectResponse(
        response,
        HttpException('页图请求失败：${response.statusCode}', uri: Uri.parse(url)),
      );
    }
    final extension = p.extension(Uri.parse(url).path).toLowerCase();
    final expectedMime = switch (extension) {
      '.jpg' || '.jpeg' => 'image/jpeg',
      '.png' => 'image/png',
      '.gif' => 'image/gif',
      '.webp' => 'image/webp',
      _ => throw const FormatException('不支持的页图格式'),
    };
    final mime = response.headers['content-type']
        ?.split(';')
        .first
        .trim()
        .toLowerCase();
    if (mime != expectedMime) {
      return _rejectResponse(response, const FormatException('页图响应类型不正确'));
    }
    if (response.contentLength != null &&
        response.contentLength! > maxPageBytes) {
      return _rejectResponse(response, const FormatException('页图超过 30 MB'));
    }
    final temp = File(
      p.join(
        root.path,
        '${_key(url)}.${Random.secure().nextInt(1 << 32).toRadixString(16)}.part',
      ),
    );
    try {
      var size = 0;
      final sink = temp.openWrite();
      try {
        await for (final chunk in response.stream.timeout(requestTimeout)) {
          size += chunk.length;
          if (size > maxPageBytes) throw const FormatException('页图超过 30 MB');
          sink.add(chunk);
        }
      } finally {
        await sink.close();
      }
      if (size == 0) throw const FormatException('页图为空');
      if (response.contentLength != null && size != response.contentLength) {
        throw const FormatException('页图响应不完整');
      }
      await _checkDecoded(temp);
      final digest = await _fileDigest(temp);
      return await _writeLocked(() async {
        if ((_rootEpochs[_rootKey] ?? 0) != epoch) {
          throw StateError('在线页缓存已清理');
        }
        final finalFile = _pageFile(url);
        final existing = _entries[url];
        if (existing != null &&
            await finalFile.exists() &&
            await finalFile.length() == existing.size &&
            await _fileDigest(finalFile) == existing.digest) {
          return ComicPage(finalFile.path, local: true);
        }
        if (size > maxBytes) throw const FormatException('页图超过缓存容量');
        final updated = Map<String, _CacheEntry>.of(_entries);
        final evicted = <String>[];
        var used = updated.values.fold<int>(0, (sum, item) => sum + item.size);
        while (used + size > maxBytes && updated.isNotEmpty) {
          final oldest = updated.entries.reduce(
            (a, b) => a.value.access <= b.value.access ? a : b,
          );
          used -= oldest.value.size;
          evicted.add(oldest.key);
          updated.remove(oldest.key);
        }
        updated[url] = _CacheEntry(size, digest, ++_access);
        await temp.rename(finalFile.path);
        try {
          await _save(updated);
        } catch (_) {
          if (await finalFile.exists()) await finalFile.delete();
          rethrow;
        }
        _entries
          ..clear()
          ..addAll(updated);
        for (final oldUrl in evicted) {
          final oldFile = _pageFile(oldUrl);
          if (await oldFile.exists()) await oldFile.delete();
        }
        return ComicPage(finalFile.path, local: true);
      });
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  Future<void> prefetch(
    Comic comic,
    Iterable<ComicPage> pages, {
    int limit = 2,
  }) async {
    if (limit <= 0) return;
    final selected = <ComicPage>[];
    for (final page in pages) {
      if (selected.length >= min(limit, 2)) break;
      if (!_eligible(comic, page) || !_prefetching.add(page.location)) continue;
      selected.add(page);
    }
    await Future.wait(
      selected.map((page) async {
        try {
          await resolve(comic, page);
        } catch (_) {
          /* Prefetch is optional. */
        } finally {
          _prefetching.remove(page.location);
        }
      }),
    );
  }

  Future<void> invalidate(Comic comic, ComicPage page) async {
    if (!_eligible(comic, page)) return;
    final pending = _requests[page.location];
    if (pending != null) {
      try {
        await pending;
      } catch (_) {
        /* Remove any partial result. */
      }
    }
    await _ensureOpen();
    await _writeLocked(() async {
      final updated = Map<String, _CacheEntry>.of(_entries)
        ..remove(page.location);
      await _save(updated);
      _entries.remove(page.location);
      final file = _pageFile(page.location);
      if (await file.exists()) await file.delete();
    });
  }

  Future<int> get usedBytes async {
    await _ensureOpen();
    return _writeLocked(
      () async =>
          _entries.values.fold<int>(0, (sum, entry) => sum + entry.size),
    );
  }

  /// Atomically forgets only this online cache's index, then removes its
  /// private image files. Local ZIP pages and all reader records are untouched.
  Future<void> clearOnlineCache() async {
    await _ensureOpen();
    await _writeLocked(() async {
      final key = _rootKey;
      _rootEpochs[key] = (_rootEpochs[key] ?? 0) + 1;
      final urls = _entries.keys.toList();
      await _save(const <String, _CacheEntry>{});
      _entries.clear();
      for (final url in urls) {
        final file = _pageFile(url);
        if (await file.exists()) await file.delete();
      }
      if (await _index.exists()) await _index.delete();
    });
  }

  void dispose() {
    if (_ownsClient) _client.close();
  }
}

class _CacheEntry {
  const _CacheEntry(this.size, this.digest, this.access);
  final int size;
  final String digest;
  final int access;

  Map<String, Object> toJson() => {
    'size': size,
    'sha256': digest,
    'access': access,
  };
}
