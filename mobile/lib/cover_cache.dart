import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

/// Disposable, bounded cover cache. Keep [root] inside the app support folder.
/// The URL and request headers form one key so Referer protected covers cannot
/// accidentally reuse a response fetched for another work.
class CoverDiskCache {
  CoverDiskCache(
    this.root, {
    this.maxBytes = 64 * 1024 * 1024,
    this.maxImageBytes = 8 * 1024 * 1024,
    this.timeout = const Duration(seconds: 20),
    http.Client? client,
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null {
    if (maxBytes <= 0 || maxImageBytes <= 0 || timeout <= Duration.zero) {
      throw ArgumentError('Invalid cover cache limits');
    }
  }

  final Directory root;
  final int maxBytes;
  final int maxImageBytes;
  final Duration timeout;
  final http.Client _client;
  final bool _ownsClient;

  static final _pending = <String, Future<File>>{};
  static final _writeTails = <String, Future<void>>{};
  static final _epochs = <String, int>{};

  String get _rootKey {
    final path = p.normalize(root.absolute.path);
    return Platform.isWindows ? path.toLowerCase() : path;
  }

  String _key(String url, Map<String, String> headers) {
    final normalized = headers.entries
        .map((entry) => MapEntry(entry.key.toLowerCase(), entry.value))
        .toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final data = jsonEncode([
      url,
      for (final entry in normalized) [entry.key, entry.value],
    ]);
    return sha256.convert(utf8.encode(data)).toString();
  }

  Future<File> get(String url, {Map<String, String> headers = const {}}) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      return Future.error(ArgumentError.value(url, 'url', 'HTTPS required'));
    }
    final key = _key(url, headers);
    final pendingKey = '$_rootKey:$key';
    final epoch = _epochs[_rootKey] ?? 0;
    return _pending.putIfAbsent(pendingKey, () async {
      try {
        return await _get(uri, Map<String, String>.of(headers), key, epoch);
      } finally {
        _pending.remove(pendingKey);
      }
    });
  }

  Future<File> _get(
    Uri uri,
    Map<String, String> headers,
    String key,
    int epoch,
  ) async {
    await root.create(recursive: true);
    final file = File(p.join(root.path, '$key.img'));
    if (await file.exists()) {
      try {
        if (await file.length() <= maxImageBytes &&
            await _decodes(await file.readAsBytes())) {
          await file.setLastModified(DateTime.now());
          return file;
        }
      } on FileSystemException {
        // A corrupt or removed cache file is disposable.
      }
      if (await file.exists()) await file.delete();
    }

    final response = await _client.get(uri, headers: headers).timeout(timeout);
    if (response.statusCode != 200) {
      throw HttpException('Cover HTTP ${response.statusCode}', uri: uri);
    }
    final bytes = response.bodyBytes;
    if (bytes.isEmpty || bytes.length > maxImageBytes || !await _decodes(bytes)) {
      throw const FormatException('Cover image could not be decoded');
    }
    return _withRootLock(() async {
      if ((_epochs[_rootKey] ?? 0) != epoch) {
        throw StateError('Cover cache was cleared during download');
      }
      await root.create(recursive: true);
      final temp = File(p.join(root.path, '$key.${DateTime.now().microsecondsSinceEpoch}.tmp'));
      try {
        await temp.writeAsBytes(bytes, flush: true);
        if (await file.exists()) await file.delete();
        await temp.rename(file.path);
        await _prune(protect: file.path);
        return file;
      } finally {
        if (await temp.exists()) await temp.delete();
      }
    });
  }

  Future<T> _withRootLock<T>(Future<T> Function() action) async {
    final previous = _writeTails[_rootKey];
    final done = Completer<void>();
    _writeTails[_rootKey] = done.future;
    try {
      if (previous != null) await previous;
      return await action();
    } finally {
      if (identical(_writeTails[_rootKey], done.future)) {
        _writeTails.remove(_rootKey);
      }
      done.complete();
    }
  }

  Future<void> _prune({String? protect}) async {
    final files = <File>[];
    await for (final entry in root.list()) {
      if (entry is File && entry.path.endsWith('.img')) files.add(entry);
    }
    final records = await Future.wait(files.map((file) async => (
      file: file,
      size: await file.length(),
      modified: await file.lastModified(),
    )));
    var used = records.fold<int>(0, (sum, record) => sum + record.size);
    records.sort((a, b) => a.modified.compareTo(b.modified));
    for (final record in records) {
      if (used <= maxBytes) break;
      if (record.file.path == protect) continue;
      await record.file.delete();
      used -= record.size;
    }
  }

  Future<void> clear() {
    _epochs[_rootKey] = (_epochs[_rootKey] ?? 0) + 1;
    return _withRootLock(() async {
      if (!await root.exists()) return;
      await for (final entry in root.list()) {
        if (entry is File) await entry.delete();
      }
    });
  }

  Future<int> get usedBytes => _withRootLock(() async {
    if (!await root.exists()) return 0;
    var total = 0;
    await for (final entry in root.list()) {
      if (entry is File && entry.path.endsWith('.img')) {
        total += await entry.length();
      }
    }
    return total;
  });

  static Future<bool> _decodes(List<int> bytes) async {
    try {
      final codec = await ui.instantiateImageCodec(Uint8List.fromList(bytes));
      final frame = await codec.getNextFrame();
      frame.image.dispose();
      codec.dispose();
      return true;
    } catch (_) {
      return false;
    }
  }

  void dispose() {
    if (_ownsClient) _client.close();
  }
}
