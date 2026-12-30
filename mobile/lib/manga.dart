import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:archive/archive_io.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app_database.dart';

class Comic {
  const Comic({
    required this.id,
    required this.title,
    required this.sourceId,
    this.cover,
    this.tags = const [],
    this.synopsis = '',
  }) : coverHeaders = const {};
  Comic.withCoverHeaders({
    required this.id,
    required this.title,
    required this.sourceId,
    required this.cover,
    required Map<String, String> coverHeaders,
    List<ComicTag> tags = const [],
    this.synopsis = '',
  }) : coverHeaders = Map.unmodifiable(coverHeaders),
       tags = List.unmodifiable(tags);
  final String id, title, sourceId;
  final String? cover;
  final Map<String, String> coverHeaders;
  final List<ComicTag> tags;
  final String synopsis;
}

class ComicTag {
  const ComicTag({required this.name, this.slug});
  final String name;
  final String? slug;
}

class Chapter {
  const Chapter({required this.id, required this.title, required this.number});
  final String id, title;
  final int number;
}

class ComicPage {
  const ComicPage(this.location, {this.local = false}) : headers = const {};
  ComicPage.withHeaders(
    this.location,
    Map<String, String> headers, {
    this.local = false,
  }) : headers = Map.unmodifiable(headers);
  final String location;
  final bool local;
  final Map<String, String> headers;
}

abstract class MangaSource {
  String get id;
  String get name;
  Future<List<Comic>> comics();
  Future<List<Chapter>> chapters(Comic comic);
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter);
}

/// Sources with expiring image URLs can fetch a fresh chapter manifest when a
/// visible page fails. Page indexes are zero based; refreshed URLs are never
/// persisted as reader progress or cache keys.
abstract class RefreshablePageSource implements MangaSource {
  Future<ComicPage> refreshPage(Comic comic, Chapter chapter, int pageIndex);
}

class LocalZipSource implements MangaSource {
  LocalZipSource(this.root, {this.database});
  final Directory root;
  final AppDatabase? database;
  static final _pendingByRoot = <String, Future<void>>{};
  @override
  String get id => 'local-zip';
  @override
  String get name => '我的 ZIP 漫画';
  File get _index => File(p.join(root.path, 'library.json'));

  Future<List<dynamic>> _library() async {
    if (database != null) return database!.readLocalLibrary();
    if (!await _index.exists()) return [];
    return jsonDecode(await _index.readAsString()) as List<dynamic>;
  }

  @override
  Future<List<Comic>> comics() async => (await _library()).map((raw) {
    final book = raw as Map<String, dynamic>;
    final chapters = book['chapters'] as List<dynamic>;
    final cover =
        (chapters.first as Map<String, dynamic>)['pages'][0] as String;
    return Comic(
      id: book['id'] as String,
      title: book['title'] as String,
      sourceId: id,
      cover: p.join(root.path, book['id'] as String, cover),
    );
  }).toList();

  @override
  Future<List<Chapter>> chapters(Comic comic) async {
    final book = (await _library()).cast<Map<String, dynamic>>().firstWhere(
      (b) => b['id'] == comic.id,
    );
    return (book['chapters'] as List<dynamic>).asMap().entries.map((entry) {
      final raw = entry.value as Map<String, dynamic>;
      return Chapter(
        id: raw['id'] as String,
        title: raw['title'] as String,
        number: entry.key + 1,
      );
    }).toList();
  }

  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) async {
    final book = (await _library()).cast<Map<String, dynamic>>().firstWhere(
      (b) => b['id'] == comic.id,
    );
    final raw = (book['chapters'] as List<dynamic>)
        .cast<Map<String, dynamic>>()
        .firstWhere((c) => c['id'] == chapter.id);
    return (raw['pages'] as List<dynamic>)
        .map(
          (name) => ComicPage(
            p.join(root.path, comic.id, name as String),
            local: true,
          ),
        )
        .toList();
  }

  Future<Comic> importZip(String archivePath, String title) async {
    // All source instances using one library must share the same write queue.
    final path = p.normalize(root.absolute.path);
    final key = Platform.isWindows ? path.toLowerCase() : path;
    final previous = _pendingByRoot[key];
    final done = Completer<void>();
    final current = done.future;
    _pendingByRoot[key] = current;
    try {
      if (previous != null) await previous;
      return await _importZip(archivePath, title);
    } finally {
      if (identical(_pendingByRoot[key], current)) _pendingByRoot.remove(key);
      done.complete();
    }
  }

  Future<Comic> _importZip(String archivePath, String title) async {
    final file = File(archivePath);
    if (await file.length() > 200 * 1024 * 1024) {
      throw const FormatException('ZIP 超过 200 MB');
    }
    if (title.trim().isEmpty) throw const FormatException('漫画名称不能为空');
    await root.create(recursive: true);
    final random = Random.secure();
    late String id;
    do {
      id = List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
    } while (await Directory(p.join(root.path, id)).exists());
    final destination = Directory(p.join(root.path, id));
    final temp = File('${_index.path}.$id.tmp');
    try {
      final chapters = await Isolate.run(
        () => _extractZip(archivePath, destination.path),
      );
      final library = await _library();
      final book = {'id': id, 'title': title.trim(), 'chapters': chapters};
      library.add(book);
      if (database == null) {
        await temp.writeAsString(jsonEncode(library), flush: true);
        await temp.rename(_index.path);
      } else {
        await database!.addLocalComic(book);
        // Keep a best-effort legacy snapshot for a later SQLite-open failure.
        // SQLite is already committed, so snapshot failure must not roll back
        // the imported files and leave database page paths dangling.
        try {
          await temp.writeAsString(jsonEncode(library), flush: true);
          await temp.rename(_index.path);
        } on FileSystemException {
          if (await temp.exists()) await temp.delete();
        }
      }
      return Comic(
        id: id,
        title: title.trim(),
        sourceId: this.id,
        cover: p.join(
          destination.path,
          (chapters.first['pages'] as List<String>).first,
        ),
      );
    } catch (_) {
      if (await temp.exists()) await temp.delete();
      if (await destination.exists()) await destination.delete(recursive: true);
      rethrow;
    }
  }
}

bool _validImage(String path, String extension) {
  final input = File(path).openSync();
  try {
    final bytes = input.readSync(12);
    if (extension == '.png') {
      return bytes.length >= 8 &&
          const [
            0x89,
            0x50,
            0x4e,
            0x47,
            13,
            10,
            26,
            10,
          ].asMap().entries.every((entry) => bytes[entry.key] == entry.value);
    }
    if (extension == '.jpg' || extension == '.jpeg') {
      return bytes.length >= 3 &&
          bytes[0] == 0xff &&
          bytes[1] == 0xd8 &&
          bytes[2] == 0xff;
    }
    if (extension == '.gif') {
      return bytes.length >= 6 &&
          (String.fromCharCodes(bytes.take(6)) == 'GIF87a' ||
              String.fromCharCodes(bytes.take(6)) == 'GIF89a');
    }
    if (extension == '.webp') {
      return bytes.length >= 12 &&
          String.fromCharCodes(bytes.take(4)) == 'RIFF' &&
          String.fromCharCodes(bytes.skip(8).take(4)) == 'WEBP';
    }
    return false;
  } finally {
    input.closeSync();
  }
}

int _natural(String a, String b) {
  final aa = RegExp(r'\d+|\D+')
      .allMatches(a.toLowerCase())
      .map((m) => m.group(0)!)
      .toList();
  final bb = RegExp(r'\d+|\D+')
      .allMatches(b.toLowerCase())
      .map((m) => m.group(0)!)
      .toList();
  for (var i = 0; i < aa.length && i < bb.length; i++) {
    final ai = int.tryParse(aa[i]), bi = int.tryParse(bb[i]);
    final result = ai != null && bi != null
        ? ai.compareTo(bi)
        : aa[i].compareTo(bb[i]);
    if (result != 0) return result;
  }
  return aa.length.compareTo(bb.length);
}

List<Map<String, dynamic>> _extractZip(String archivePath, String destination) {
  final input = InputFileStream(archivePath);
  try {
    final archive = ZipDecoder().decodeStream(
      input,
      verify: true,
      throwOnError: true,
    );
    final images = <ArchiveFile>[];
    var total = 0;
    for (final entry in archive) {
      final name = entry.name.replaceAll('\\', '/');
      final parts = name.split('/');
      if (parts.any((part) => part == '..' || part == '.') ||
          name.startsWith('/') ||
          RegExp(r'^[A-Za-z]:').hasMatch(name)) {
        throw const FormatException('ZIP 含有不安全路径');
      }
      if (!entry.isFile ||
          entry.isSymbolicLink ||
          parts.any((part) => part.startsWith('.') || part == '__MACOSX')) {
        continue;
      }
      if (!{
        '.jpg',
        '.jpeg',
        '.png',
        '.webp',
        '.gif',
      }.contains(p.extension(name).toLowerCase())) {
        continue;
      }
      if (entry.size > 30 * 1024 * 1024 || images.length >= 5000) {
        throw const FormatException('图片太大或页数超过 5000');
      }
      total += entry.size;
      if (total > 800 * 1024 * 1024) {
        throw const FormatException('解压后的图片超过 800 MB');
      }
      images.add(entry);
    }
    if (images.isEmpty) throw const FormatException('压缩包中没有可读取的图片');
    final names = images
        .map((e) => e.name.replaceAll('\\', '/').split('/'))
        .toList();
    final commonRoot = names.every(
      (parts) => parts.length > 1 && parts.first == names.first.first,
    );
    final groups = <String, List<ArchiveFile>>{};
    for (final entry in images) {
      final parts = entry.name.replaceAll('\\', '/').split('/');
      final parent = parts
          .sublist(commonRoot ? 1 : 0, parts.length - 1)
          .join('/');
      groups.putIfAbsent(parent.isEmpty ? '正文' : parent, () => []).add(entry);
    }
    Directory(destination).createSync(recursive: true);
    final chapters = <Map<String, dynamic>>[];
    final keys = groups.keys.toList()..sort(_natural);
    var number = 0;
    for (final key in keys) {
      final group = groups[key]!..sort((a, b) => _natural(a.name, b.name));
      final paths = <String>[];
      for (final entry in group) {
        final extension = p.extension(entry.name).toLowerCase();
        final name = '${(++number).toString().padLeft(5, '0')}$extension';
        final path = p.join(destination, name);
        final output = OutputFileStream(path);
        try {
          entry.writeContent(output);
        } finally {
          output.closeSync();
        }
        if (!_validImage(path, extension)) {
          throw FormatException('图片格式不正确：${entry.name}');
        }
        paths.add(name);
      }
      chapters.add({
        'id': 'ch${chapters.length + 1}',
        'title': key == '正文' ? '第 1 章' : key,
        'pages': paths,
      });
    }
    return chapters;
  } finally {
    input.closeSync();
  }
}

class PepperCarrotSource implements MangaSource {
  PepperCarrotSource({
    this.fetchHtml,
    this.metadataRoot,
    this.clock,
    this.database,
  });

  static const root = 'https://www.peppercarrot.com';
  static const catalog = '$root/ja/webcomics/peppercarrot.html';
  static const metadataTtl = Duration(days: 30);
  final Future<String> Function(String url)? fetchHtml;
  final Directory? metadataRoot;
  final AppDatabase? database;
  final DateTime Function()? clock;
  @override
  String get id => 'peppercarrot-ja';
  @override
  String get name => 'Pepper&Carrot 日文版';
  List<Chapter>? _chapters;
  Future<List<Chapter>>? _catalogLoading;
  final _urls = <String, String>{};
  final _credits = <String, String>{};
  final _pageLists = <String, Future<List<ComicPage>>>{};

  String? chapterCredits(Chapter chapter) => _credits[chapter.id];
  String? chapterUrl(Chapter chapter) => _urls[chapter.id];

  void clearChapter(Chapter chapter) {
    _pageLists.remove(chapter.id);
    _credits.remove(chapter.id);
  }

  int get _expiresAt =>
      (clock?.call() ?? DateTime.now()).add(metadataTtl).millisecondsSinceEpoch;
  int get _nowMillis =>
      (clock?.call() ?? DateTime.now()).millisecondsSinceEpoch;
  File? get _catalogFile => metadataRoot == null
      ? null
      : File(p.join(metadataRoot!.path, 'catalog.json'));
  File? _chapterFile(String chapterId) => metadataRoot == null
      ? null
      : File(p.join(metadataRoot!.path, 'chapter-$chapterId.json'));

  bool _officialChapterUrl(String url, String chapterId) {
    final uri = Uri.tryParse(url);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host == 'www.peppercarrot.com' &&
        !uri.hasQuery &&
        !uri.hasFragment &&
        uri.path == '/ja/webcomic/$chapterId.html';
  }

  bool _officialPageUrl(String url, String chapterId) {
    final uri = Uri.tryParse(url);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host == 'www.peppercarrot.com' &&
        !uri.hasQuery &&
        !uri.hasFragment &&
        uri.path.startsWith('/0_sources/$chapterId/low-res/ja_') &&
        RegExp(
          r'\.(jpg|jpeg|png|gif|webp)$',
          caseSensitive: false,
        ).hasMatch(uri.path);
  }

  Future<Map<String, dynamic>?> _readMetadata(File? file, String key) async {
    final stored = await database?.readSourceMetadata(
      id,
      key,
      nowMillis: _nowMillis,
    );
    if (stored != null &&
        stored['version'] == 1 &&
        stored['expiresAt'] is int &&
        (stored['expiresAt'] as int) > _nowMillis) {
      return stored;
    }
    if (file == null || !await file.exists()) return null;
    try {
      final raw = jsonDecode(await file.readAsString());
      if (raw is! Map<String, dynamic> ||
          raw['version'] != 1 ||
          raw['expiresAt'] is! int ||
          (raw['expiresAt'] as int) <= _nowMillis) {
        return null;
      }
      if (database != null) {
        await database!.writeSourceMetadata(
          id,
          key,
          raw,
          expiresAt: raw['expiresAt'] as int,
        );
      }
      return raw;
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeMetadata(
    File? file,
    String key,
    Map<String, Object> value,
  ) async {
    final payload = <String, dynamic>{
      'version': 1,
      'expiresAt': _expiresAt,
      ...value,
    };
    if (database != null) {
      await database!.writeSourceMetadata(
        id,
        key,
        payload,
        expiresAt: payload['expiresAt'] as int,
      );
      return;
    }
    if (file == null) return;
    await file.parent.create(recursive: true);
    final temp = File(
      '${file.path}.${Random.secure().nextInt(1 << 32).toRadixString(16)}.tmp',
    );
    try {
      await temp.writeAsString(jsonEncode(payload), flush: true);
      await temp.rename(file.path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  Future<String> _get(String url) async {
    if (fetchHtml != null) return fetchHtml!(url);
    final response = await http
        .get(Uri.parse(url))
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw HttpException('漫画源返回 ${response.statusCode}');
    }
    return utf8.decode(response.bodyBytes);
  }

  @override
  Future<List<Comic>> comics() async => [
    const Comic(
      id: 'peppercarrot',
      title: 'Pepper&Carrot / ペッパー＆キャロット',
      sourceId: 'peppercarrot-ja',
      cover: '$root/core/img/header-peppercarrot.jpg',
    ),
  ];

  @override
  Future<List<Chapter>> chapters(Comic comic) {
    if (_chapters != null) return Future.value(_chapters!);
    return _catalogLoading ??= _loadCatalog();
  }

  Future<List<Chapter>> _loadCatalog() async {
    try {
      final document = html_parser.parse(await _get(catalog));
      final result = <Chapter>[];
      final urls = <String, String>{};
      for (final figure in document.querySelectorAll('figure.thumbnail')) {
        final link = figure.querySelector('figcaption a');
        final url = link?.attributes['href'];
        if (link == null || url == null) continue;
        Uri chapterUri;
        try {
          chapterUri = Uri.parse(root).resolve(url);
        } on FormatException {
          continue;
        }
        final match = RegExp(r'^/ja/webcomic/(ep\d+_[A-Za-z0-9-]+)\.html$')
            .firstMatch(chapterUri.path);
        if (match == null ||
            !_officialChapterUrl(chapterUri.toString(), match.group(1)!)) {
          continue;
        }
        final id = match.group(1)!;
        final number = int.parse(RegExp(r'^ep(\d+)').firstMatch(id)!.group(1)!);
        if (urls.containsKey(id)) continue;
        urls[id] = chapterUri.toString();
        result.add(Chapter(id: id, title: link.text.trim(), number: number));
      }
      if (result.isEmpty) throw const FormatException('官方目录无法解析');
      result.sort((a, b) => a.number.compareTo(b.number));
      _urls
        ..clear()
        ..addAll(urls);
      _chapters = result;
      try {
        await _writeMetadata(_catalogFile, 'catalog', {
          'sourceId': id,
          'comicId': 'peppercarrot',
          'chapters': [
            for (final chapter in result)
              {
                'id': chapter.id,
                'title': chapter.title,
                'number': chapter.number,
                'url': urls[chapter.id]!,
              },
          ],
        });
      } on Exception {
        /* Online catalog remains usable. */
      }
      return result;
    } on Exception {
      final cached = await _readCatalog();
      if (cached == null) rethrow;
      _urls
        ..clear()
        ..addAll(cached.urls);
      return _chapters = cached.chapters;
    } finally {
      _catalogLoading = null;
    }
  }

  Future<({List<Chapter> chapters, Map<String, String> urls})?>
  _readCatalog() async {
    final raw = await _readMetadata(_catalogFile, 'catalog');
    if (raw == null ||
        raw['sourceId'] != id ||
        raw['comicId'] != 'peppercarrot' ||
        raw['chapters'] is! List) {
      return null;
    }
    final result = <Chapter>[];
    final urls = <String, String>{};
    final numbers = <int>{};
    for (final item in raw['chapters'] as List) {
      if (item is! Map<String, dynamic>) return null;
      final chapterId = item['id'];
      final title = item['title'];
      final number = item['number'];
      final url = item['url'];
      if (chapterId is! String ||
          title is! String ||
          title.isEmpty ||
          number is! int ||
          number <= 0 ||
          url is! String ||
          !_officialChapterUrl(url, chapterId) ||
          !RegExp(r'^ep\d+_[A-Za-z0-9-]+$').hasMatch(chapterId) ||
          urls.containsKey(chapterId) ||
          !numbers.add(number)) {
        return null;
      }
      urls[chapterId] = url;
      result.add(Chapter(id: chapterId, title: title, number: number));
    }
    if (result.isEmpty) return null;
    result.sort((a, b) => a.number.compareTo(b.number));
    return (chapters: result, urls: urls);
  }

  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) {
    final existing = _pageLists[chapter.id];
    if (existing != null) return existing;
    final loading = _loadPages(comic, chapter);
    _pageLists[chapter.id] = loading;
    loading.catchError((Object _) {
      if (identical(_pageLists[chapter.id], loading)) {
        _pageLists.remove(chapter.id);
      }
      return <ComicPage>[];
    });
    return loading;
  }

  Future<List<ComicPage>> _loadPages(Comic comic, Chapter chapter) async {
    await chapters(comic);
    final url = _urls[chapter.id];
    if (url == null) throw const FormatException('章节不存在');
    try {
      final document = html_parser.parse(await _get(url));
      final pages = <ComicPage>[];
      final seen = <String>{};
      for (final image in document.querySelectorAll('div.webcomic-page img')) {
        final source = image.attributes['src'];
        if (source != null &&
            _officialPageUrl(source, chapter.id) &&
            seen.add(source)) {
          pages.add(ComicPage(source));
        }
      }
      if (pages.length < 2) throw const FormatException('章节图片无法解析');
      final credits =
          document
              .querySelector('div.translacredit')
              ?.text
              .replaceAll(RegExp(r'\s+'), ' ')
              .trim() ??
          '';
      _setCredits(chapter.id, credits);
      try {
        await _writeMetadata(
          _chapterFile(chapter.id),
          'chapter-${chapter.id}',
          {
            'chapterId': chapter.id,
            'url': url,
            'credits': credits,
            'pages': [for (final page in pages) page.location],
          },
        );
      } on Exception {
        /* Online pages remain usable. */
      }
      return pages;
    } on Exception {
      final cached = await _readPages(chapter.id, url);
      if (cached == null) rethrow;
      _setCredits(chapter.id, cached.credits);
      return cached.pages;
    }
  }

  void _setCredits(String chapterId, String credits) {
    if (credits.isEmpty) {
      _credits.remove(chapterId);
    } else {
      _credits[chapterId] = credits;
    }
  }

  Future<({List<ComicPage> pages, String credits})?> _readPages(
    String chapterId,
    String url,
  ) async {
    final raw = await _readMetadata(
      _chapterFile(chapterId),
      'chapter-$chapterId',
    );
    if (raw == null ||
        raw['chapterId'] != chapterId ||
        raw['url'] != url ||
        raw['credits'] is! String ||
        raw['pages'] is! List) {
      return null;
    }
    final pages = <ComicPage>[];
    final seen = <String>{};
    for (final item in raw['pages'] as List) {
      if (item is! String ||
          !_officialPageUrl(item, chapterId) ||
          !seen.add(item)) {
        return null;
      }
      pages.add(ComicPage(item));
    }
    if (pages.length < 2) return null;
    return (pages: pages, credits: raw['credits'] as String);
  }
}

Future<LocalZipSource> openLocalSource({AppDatabase? database}) async {
  final root = Directory(
    p.join((await getApplicationDocumentsDirectory()).path, 'comics'),
  );
  await root.create(recursive: true);
  return LocalZipSource(root, database: database);
}
