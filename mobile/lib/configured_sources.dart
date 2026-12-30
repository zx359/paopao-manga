import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:http/http.dart' as http;

import 'app_database.dart';
import 'copy_manga_source.dart';
import 'dm5_source.dart';
import 'guazi_source.dart';
import 'manga.dart';

class SourceCatalogPage {
  const SourceCatalogPage(this.items, this.nextCursor);
  final List<Comic> items;
  final String? nextCursor;
}

/// Source owned ordering. Scores from different sources are never combined.
enum SourceCategorySort { sourcePopular, recentlyUpdated }

enum SourcePublicationStatus { all, ongoing, completed }

/// Personal selections first, then source chart top-ten coverage; ties retain
/// the source's original tag order. Counts never represent people.
Future<List<T>> orderSourceThemes<T>(
  Iterable<T> themes, {
  required String sourceId,
  required String Function(T) slugOf,
  required AppDatabase database,
  Map<String, int> chartCoverage = const {},
}) async {
  final entries = <({T theme, int position, int local, int chart})>[];
  var position = 0;
  for (final theme in themes) {
    final slug = slugOf(theme);
    entries.add((
      theme: theme,
      position: position++,
      local: await database.themeSelectionCount(sourceId, slug),
      chart: chartCoverage[slug] ?? 0,
    ));
  }
  entries.sort((a, b) {
    final local = b.local.compareTo(a.local);
    if (local != 0) return local;
    final chart = b.chart.compareTo(a.chart);
    return chart != 0 ? chart : a.position.compareTo(b.position);
  });
  return List.unmodifiable(entries.map((entry) => entry.theme));
}

/// Keeps only configured, enabled online works for discovery and categories.
/// Shelf data remains in the local library and is never removed here.
List<Comic> discoverableOnlineComics(
  Iterable<Comic> comics,
  Iterable<SourceConfiguration> configurations,
) {
  final enabledIds = configurations
      .where((config) => config.enabled)
      .map((config) => config.id)
      .toSet();
  final seen = <String>{};
  return [
    for (final comic in comics)
      if (comic.sourceId != 'local-zip' &&
          comic.sourceId != 'peppercarrot-ja' &&
          enabledIds.contains(comic.sourceId) &&
          seen.add('${comic.sourceId}:${comic.id}'))
        comic,
  ];
}

class ZaimanhuaTheme {
  const ZaimanhuaTheme(this.id, this.name);
  final int id;
  final String name;
}

class SourceRankedComic {
  const SourceRankedComic(
    this.comic,
    this.rank,
    this.sourceValue, {
    this.author,
    this.tags = const [],
  });
  final Comic comic;
  final int rank;

  /// The source's own number, with no claim of cross-source comparability.
  final int? sourceValue;
  final String? author;
  final List<String> tags;
}

class SourceRankPage {
  const SourceRankPage(this.items, this.nextCursor);
  final List<SourceRankedComic> items;
  final String? nextCursor;
}

class SourceConnectionResult {
  const SourceConnectionResult(this.connected, this.message);
  final bool connected;
  final String message;
}

enum ComicReadability { readable, unavailable, unknown }

class SourceApiException implements Exception {
  const SourceApiException(this.message);
  final String message;
  @override
  String toString() => message;
}

class SourceImageException implements Exception {
  const SourceImageException(this.message, {this.statusCode});
  final String message;
  final int? statusCode;
  @override
  String toString() => message;
}

abstract class ConfiguredOnlineSource implements RefreshablePageSource {
  ConfiguredOnlineSource(
    this.configuration, {
    http.Client? client,
    this.database,
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null;

  final SourceConfiguration configuration;
  final http.Client _client;
  final bool _ownsClient;
  final AppDatabase? database;
  http.Client get client => _client;
  final Map<String, ({ComicReadability status, DateTime expiresAt})>
  _readableCache = {};
  final Map<String, Future<ComicReadability>> _readableInFlight = {};

  @override
  String get id => configuration.id;
  @override
  String get name => configuration.displayName;

  Future<SourceCatalogPage> catalogPage({String? cursor, int limit = 10});
  Future<SourceRankPage> rankPage({String? cursor, int limit = 10}) =>
      throw const SourceApiException('该来源未提供热门榜单');
  Future<Comic> detail(Comic comic);

  /// Filters one bounded list using a real chapter image decode. A failed
  /// candidate does not hide its neighbors or claim that a source is empty.
  /// Short session TTLs avoid repeated CDN requests during tab navigation.
  Future<List<Comic>> confirmedReadableComics(
    Iterable<Comic> candidates, {
    void Function(Comic comic, ComicReadability status)? onChecked,
  }) async {
    final unique = <Comic>[];
    final seen = <String>{};
    for (final comic in candidates) {
      if (comic.sourceId == id && seen.add(comic.id)) unique.add(comic);
      if (unique.length == 10) break;
    }
    final readable = List<ComicReadability>.filled(
      unique.length,
      ComicReadability.unknown,
    );
    var next = 0;
    var closed = false;
    Future<void> worker() async {
      while (!closed && next < unique.length) {
        final index = next++;
        final status = await _confirmComicReadable(unique[index]);
        if (closed) return;
        readable[index] = status;
        onChecked?.call(unique[index], status);
      }
    }

    await Future.wait([
      for (var i = 0; i < 3 && i < unique.length; i++) worker(),
    ]).timeout(
      const Duration(seconds: 40),
      onTimeout: () {
        closed = true;
        return <void>[];
      },
    );
    return [
      for (var index = 0; index < unique.length; index++)
        if (readable[index] == ComicReadability.readable) unique[index],
    ];
  }

  Future<ComicReadability> comicReadability(Comic comic) {
    if (comic.sourceId != id) {
      throw const FormatException('作品来源不匹配');
    }
    return _confirmComicReadable(comic);
  }

  Future<ComicReadability> _confirmComicReadable(Comic comic) {
    final cached = _readableCache[comic.id];
    if (cached != null && cached.expiresAt.isAfter(DateTime.now())) {
      return Future.value(cached.status);
    }
    final pending = _readableInFlight[comic.id];
    if (pending != null) return pending;
    final check = () async {
      var status = ComicReadability.unknown;
      try {
        status = await (() async {
          final full = await detail(comic);
          final chapters = await this.chapters(full);
          if (chapters.isEmpty) return ComicReadability.unavailable;
          for (final chapter in chapters.take(3)) {
            try {
              final chapterPages = await pages(full, chapter);
              if (chapterPages.isEmpty) continue;
              try {
                await _verifyImage(chapterPages.first);
              } on SourceImageException catch (error) {
                if (!{401, 403, 404, 410}.contains(error.statusCode)) rethrow;
                final fresh = await refreshPage(full, chapter, 0);
                await _verifyImage(fresh);
              }
              return ComicReadability.readable;
            } on Exception {
              // A later early chapter may still be readable.
            }
          }
          return ComicReadability.unknown;
        }()).timeout(const Duration(seconds: 30));
      } on Exception {
        status = ComicReadability.unknown;
      }
      _readableCache[comic.id] = (
        status: status,
        expiresAt: DateTime.now().add(
          status == ComicReadability.readable
              ? const Duration(minutes: 10)
              : const Duration(minutes: 2),
        ),
      );
      return status;
    }();
    _readableInFlight[comic.id] = check;
    check.whenComplete(() => _readableInFlight.remove(comic.id));
    return check;
  }

  Future<SourceConnectionResult> checkConnection() async {
    try {
      await catalogPage(limit: 1);
      return const SourceConnectionResult(true, '目录可连接，读图未验证');
    } on Exception catch (error) {
      return SourceConnectionResult(false, '$error');
    }
  }

  /// Verifies the entire online path without writing a cache file.
  Future<SourceConnectionResult> fullReadabilityCheck() async {
    try {
      final catalog = await catalogPage(limit: 10);
      if (catalog.items.isEmpty) {
        throw const SourceApiException('目录没有可检查的作品');
      }
      Exception? lastError;
      for (final listed in catalog.items) {
        try {
          final comic = await detail(listed);
          final availableChapters = await chapters(comic);
          if (availableChapters.isEmpty) {
            throw const SourceApiException('作品没有可读取的章节');
          }
          final chapter = availableChapters.first;
          final availablePages = await pages(comic, chapter);
          if (availablePages.isEmpty) {
            throw const SourceApiException('章节没有可读取的页图');
          }
          try {
            await _verifyImage(availablePages.first);
          } on SourceImageException catch (error) {
            if (error.statusCode != null &&
                !{401, 403, 404, 410}.contains(error.statusCode)) {
              rethrow;
            }
            final refreshed = await refreshPage(comic, chapter, 0);
            await _verifyImage(refreshed);
          }
          return const SourceConnectionResult(true, '目录、详情、章节和首张页图均可读取并解码');
        } on Exception catch (error) {
          lastError = error;
        }
      }
      throw SourceApiException('目录中的作品均未通过读图检查：$lastError');
    } on Exception catch (error) {
      return SourceConnectionResult(false, '可阅读检查失败：$error');
    }
  }

  Future<void> _verifyImage(ComicPage page) async {
    final uri = Uri.tryParse(page.location);
    if (page.local || uri == null || uri.scheme != 'https') {
      throw const SourceImageException('页图地址不是 HTTPS');
    }
    final request = http.Request('GET', uri)..headers.addAll(page.headers);
    final response = await _client
        .send(request)
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      await response.stream.drain<void>();
      throw SourceImageException(
        '页图返回 HTTP ${response.statusCode}',
        statusCode: response.statusCode,
      );
    }
    final mime = response.headers['content-type']
        ?.split(';')
        .first
        .trim()
        .toLowerCase();
    if (mime == null ||
        (!mime.startsWith('image/') &&
            mime != 'binary/octet-stream' &&
            mime != 'application/octet-stream')) {
      await response.stream.drain<void>();
      throw const SourceImageException('页图响应类型不是图片');
    }
    if (response.contentLength != null &&
        response.contentLength! > 30 * 1024 * 1024) {
      throw const SourceImageException('页图超过 30 MB');
    }
    final bytes = <int>[];
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 30),
    )) {
      bytes.addAll(chunk);
      if (bytes.length > 30 * 1024 * 1024) {
        throw const SourceImageException('页图超过 30 MB');
      }
    }
    if (bytes.isEmpty ||
        (response.contentLength != null &&
            bytes.length != response.contentLength)) {
      throw const SourceImageException('页图为空或响应不完整');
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
    } on Object {
      throw const SourceImageException('页图无法完整解码');
    } finally {
      descriptor?.dispose();
      buffer.dispose();
    }
  }

  Future<Map<String, dynamic>> getJson(
    Uri uri, {
    bool persistMetadata = false,
  }) async {
    try {
      final result = await _getJsonNetwork(uri);
      if (persistMetadata && database != null) {
        try {
          await database!.writeSourceMetadata(
            id,
            uri.toString(),
            result,
            expiresAt: DateTime.now()
                .add(const Duration(days: 7))
                .millisecondsSinceEpoch,
          );
        } on Exception {
          // A transient database error must not hide a valid online response.
        }
      }
      return result;
    } on Exception {
      if (persistMetadata && database != null) {
        final saved = await database!.readSourceMetadata(id, uri.toString());
        if (saved != null) return saved;
      }
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _getJsonNetwork(Uri uri) async {
    final response = await _client
        .send(http.Request('GET', uri))
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      await response.stream.drain<void>();
      throw SourceApiException('来源返回 HTTP ${response.statusCode}');
    }
    final bytes = <int>[];
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 15),
    )) {
      bytes.addAll(chunk);
      if (bytes.length > 2 * 1024 * 1024) {
        throw const SourceApiException('来源响应超过 2 MB');
      }
    }
    try {
      final value = jsonDecode(utf8.decode(bytes));
      if (value is! Map<String, dynamic>) {
        throw const FormatException('来源响应不是 JSON 对象');
      }
      return value;
    } on FormatException {
      throw const SourceApiException('来源返回的 JSON 格式不正确');
    }
  }

  void dispose() {
    if (_ownsClient) _client.close();
  }
}

ConfiguredOnlineSource sourceFromConfiguration(
  SourceConfiguration configuration, {
  http.Client? client,
  AppDatabase? database,
}) => switch (configuration.type) {
  ConfiguredSourceType.zaimanhua => ZaimanhuaSource(
    configuration,
    client: client,
    database: database,
  ),
  ConfiguredSourceType.copyMangaWeb => CopyMangaWebSource(
    configuration,
    client: client,
    database: database,
  ),
  ConfiguredSourceType.dm5 => Dm5Source(
    configuration,
    client: client,
    database: database,
  ),
  ConfiguredSourceType.dm5Domestic => Dm5Source(
    configuration,
    client: client,
    database: database,
  ),
  ConfiguredSourceType.guazi => GuaziSource(
    configuration,
    client: client,
    database: database,
  ),
  ConfiguredSourceType.jsonFeed => JsonFeedSource(
    configuration,
    client: client,
    database: database,
  ),
};

Future<SourceConnectionResult> checkSourceConnection(
  SourceConfiguration configuration, {
  http.Client? client,
  Duration? maxDuration,
}) async {
  ConfiguredOnlineSource? source;
  try {
    source = sourceFromConfiguration(configuration, client: client);
    return await source.fullReadabilityCheck().timeout(
      maxDuration ??
          (configuration.type == ConfiguredSourceType.copyMangaWeb
              ? const Duration(seconds: 60)
              : const Duration(seconds: 45)),
      onTimeout: () => const SourceConnectionResult(false, '连接检查超时，请稍后重试'),
    );
  } on Exception catch (error) {
    return SourceConnectionResult(false, '$error');
  } finally {
    source?.dispose();
  }
}

/// Direct API adapter. No third-party scripts or image URLs are bundled.
/// Each pages()/refreshPage() call fetches a new signed chapter response.
class ZaimanhuaSource extends ConfiguredOnlineSource {
  Future<List<SourceRankedComic>> popularTopTen() => comicRankTopTen();
  final _rankPages = <int, Future<List<SourceRankedComic>>>{};

  Future<List<SourceRankedComic>> _rankPageAt(int page) {
    final existing = _rankPages[page];
    if (existing != null) return existing;
    final loading = () async {
      final raw = await getJson(
        _url('comic/rank/list').replace(
          queryParameters: {'page': '$page', 'rank_type': '0', 'by_time': '0'},
        ),
      );
      _checkErrno(raw);
      final data = raw['data'];
      if (data is! List || data.length > 10) {
        throw const SourceApiException('来源作品榜结构无效');
      }
      final seen = <String>{};
      return <SourceRankedComic>[
        for (var index = 0; index < data.length; index++)
          (() {
            final entry = data[index];
            if (entry is! Map<String, dynamic>) {
              throw const SourceApiException('来源作品榜条目无效');
            }
            final comic = _comic(entry);
            if (comic == null || !seen.add(comic.id)) {
              throw const SourceApiException('来源作品榜 ID 无效或重复');
            }
            final value = entry['num'];
            return SourceRankedComic(
              comic,
              (page - 1) * 10 + index + 1,
              value is int && value >= 0 ? value : null,
            );
          })(),
      ];
    }();
    _rankPages[page] = loading;
    loading.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {
        if (identical(_rankPages[page], loading)) _rankPages.remove(page);
      },
    );
    return loading;
  }

  @override
  Future<SourceRankPage> rankPage({String? cursor, int limit = 10}) async {
    if (limit < 1 || limit > 10) throw RangeError.range(limit, 1, 10);
    final offset = cursor == null ? 0 : int.tryParse(cursor);
    if (offset == null ||
        offset < 0 ||
        offset > 50 ||
        (cursor != null && '$offset' != cursor)) {
      throw const FormatException('再漫画榜单游标无效');
    }
    if (offset == 50) return const SourceRankPage([], null);
    final page = offset ~/ 10 + 1;
    final inner = offset % 10;
    final items = await _rankPageAt(page);
    final previousIds = <String>{};
    for (var prior = 1; prior < page; prior++) {
      previousIds.addAll(
        (await _rankPageAt(prior)).map((item) => item.comic.id),
      );
    }
    if (items.any((item) => previousIds.contains(item.comic.id))) {
      throw const SourceApiException('来源作品榜跨页重复');
    }
    if (inner > items.length) throw const FormatException('再漫画榜单游标已失效');
    final end = (inner + limit).clamp(0, items.length);
    final hasMore =
        end < items.length || (items.length == 10 && (page * 10) < 50);
    return SourceRankPage(
      List.unmodifiable(items.sublist(inner, end)),
      hasMore ? '${(page - 1) * 10 + end}' : null,
    );
  }

  /// Number of distinct comics in the site's daily top ten carrying each tag.
  /// These counts describe chart coverage, not readers or tag selections.
  Future<Map<int, int>> dailyChartThemeCoverage() async {
    final raw = await getJson(
      _url('comic/rank/list').replace(
        queryParameters: {'page': '1', 'rank_type': '0', 'by_time': '0'},
      ),
    );
    _checkErrno(raw);
    final data = raw['data'];
    if (data is! List || data.isEmpty || data.length > 10) {
      throw const SourceApiException('来源日榜结构无效');
    }
    final seen = <String>{};
    final counts = <int, int>{};
    for (final entry in data) {
      if (entry is! Map<String, dynamic>) {
        throw const SourceApiException('来源日榜条目无效');
      }
      final comic = _comic(entry);
      if (comic == null || !seen.add(comic.id)) {
        throw const SourceApiException('来源日榜作品重复');
      }
      final names = _tagsFromTypes(entry['types'])
          .map((tag) => tag.name)
          .toSet();
      for (final theme in verifiedThemes) {
        if (names.contains(theme.name)) {
          counts.update(theme.id, (value) => value + 1, ifAbsent: () => 1);
        }
      }
    }
    return Map.unmodifiable(counts);
  }

  /// The site's rank_type=0 comic chart. The number's meaning is unpublished.
  Future<List<SourceRankedComic>> comicRankTopTen({int byTime = 0}) async {
    if (byTime < 0 || byTime > 3) {
      throw RangeError.range(byTime, 0, 3);
    }
    final raw = await getJson(
      _url('comic/rank/list').replace(
        queryParameters: {'page': '1', 'rank_type': '0', 'by_time': '$byTime'},
      ),
    );
    _checkErrno(raw);
    final data = raw['data'];
    if (data is! List || data.isEmpty || data.length > 10) {
      throw const SourceApiException('来源作品榜结构无效');
    }
    final seen = <String>{};
    final ranked = <SourceRankedComic>[];
    for (final entry in data) {
      if (entry is! Map<String, dynamic>) {
        throw const SourceApiException('来源作品榜条目无效');
      }
      final comic = _comic(entry);
      if (comic == null || !seen.add(comic.id)) {
        throw const SourceApiException('来源作品榜 ID 无效或重复');
      }
      final value = entry['num'];
      ranked.add(
        SourceRankedComic(
          comic,
          ranked.length + 1,
          value is int && value >= 0 ? value : null,
        ),
      );
    }
    return List.unmodifiable(ranked);
  }

  static const verifiedThemes = [
    ZaimanhuaTheme(4, '冒险'),
    ZaimanhuaTheme(5, '欢乐向'),
    ZaimanhuaTheme(6, '格斗'),
    ZaimanhuaTheme(7, '科幻'),
    ZaimanhuaTheme(8, '爱情'),
    ZaimanhuaTheme(9, '侦探'),
    ZaimanhuaTheme(10, '竞技'),
    ZaimanhuaTheme(11, '魔法'),
    ZaimanhuaTheme(12, '神鬼'),
    ZaimanhuaTheme(13, '校园'),
    ZaimanhuaTheme(14, '惊悚'),
    ZaimanhuaTheme(16, '其他'),
    ZaimanhuaTheme(17, '四格'),
    ZaimanhuaTheme(3242, '亲情'),
    ZaimanhuaTheme(3243, '百合'),
    ZaimanhuaTheme(3244, '秀吉'),
    ZaimanhuaTheme(3245, '悬疑'),
    ZaimanhuaTheme(3246, '纯爱'),
    ZaimanhuaTheme(3248, '热血'),
    ZaimanhuaTheme(3250, '历史'),
    ZaimanhuaTheme(3251, '战争'),
    ZaimanhuaTheme(3252, '萌系'),
    ZaimanhuaTheme(3253, '宅系'),
    ZaimanhuaTheme(3254, '治愈'),
    ZaimanhuaTheme(3255, '励志'),
    ZaimanhuaTheme(3324, '武侠'),
    ZaimanhuaTheme(3325, '机战'),
    ZaimanhuaTheme(3326, '音乐舞蹈'),
    ZaimanhuaTheme(3327, '美食'),
    ZaimanhuaTheme(3328, '职场'),
    ZaimanhuaTheme(4518, 'TS'),
    ZaimanhuaTheme(5077, '东方'),
    ZaimanhuaTheme(5806, '魔幻'),
    ZaimanhuaTheme(5848, '奇幻'),
    ZaimanhuaTheme(6316, '轻小说'),
    ZaimanhuaTheme(6437, '颜艺'),
    ZaimanhuaTheme(7568, '搞笑'),
    ZaimanhuaTheme(7900, '舰娘'),
    ZaimanhuaTheme(13627, '动画'),
    ZaimanhuaTheme(18522, '福瑞'),
    ZaimanhuaTheme(23323, '生存'),
    ZaimanhuaTheme(30788, '画集'),
    ZaimanhuaTheme(31137, 'C100'),
  ];
  ZaimanhuaSource(super.configuration, {super.client, super.database}) {
    if (configuration.type != ConfiguredSourceType.zaimanhua ||
        configuration.baseUrl != 'https://v4api.zaimanhua.com/app/v1') {
      throw const FormatException('再漫画配置地址不受支持');
    }
  }

  Uri _url(String path) => Uri.parse('${configuration.baseUrl}/$path');
  final _catalogPages = <int, Future<List<dynamic>>>{};
  final _themePages = <String, Future<({List<dynamic> items, int total})>>{};
  final _searchPages = <String, Future<Map<String, dynamic>>>{};

  void clearCatalog() {
    _catalogPages.clear();
    _themePages.clear();
    _searchPages.clear();
  }

  /// Theme IDs with nonempty results in the source's verified filter contract.
  Future<SourceCatalogPage> themeCatalogPage(
    int themeId, {
    String? cursor,
    int limit = 10,
    SourceCategorySort sort = SourceCategorySort.recentlyUpdated,
    SourcePublicationStatus publicationStatus = SourcePublicationStatus.all,
  }) async {
    if (sort == SourceCategorySort.sourcePopular) {
      throw const SourceApiException('再漫画分类人气排序尚未核实');
    }
    if (!verifiedThemes.any((tag) => tag.id == themeId)) {
      throw const FormatException('题材 ID 尚未验证');
    }
    if (limit < 1 || limit > 10) throw RangeError.range(limit, 1, 10);
    if (publicationStatus != SourcePublicationStatus.all) {
      return _filteredThemeCatalogPage(
        themeId,
        cursor: cursor,
        limit: limit,
        sort: sort,
        publicationStatus: publicationStatus,
      );
    }
    final (page, inner) = _cursor(cursor);
    final current = await _themeBatch(themeId, sort, page);
    final previous = <String>{};
    for (var prior = 1; prior < page; prior++) {
      for (final raw in (await _themeBatch(themeId, sort, prior)).items) {
        if (raw is Map<String, dynamic>) {
          final id = _comicId(raw);
          if (id != null) previous.add('$id');
        }
      }
    }
    final items = <Comic>[];
    final inPage = <String>{};
    for (final raw in current.items) {
      if (raw is! Map<String, dynamic>) continue;
      final mapped = _comic({...raw, 'title': raw['name']});
      if (mapped != null &&
          !previous.contains(mapped.id) &&
          inPage.add(mapped.id)) {
        items.add(mapped);
      }
    }
    if (inner > items.length) throw const SourceApiException('题材目录游标已失效');
    final end = (inner + limit).clamp(0, items.length);
    final next = end < items.length
        ? '$page:$end'
        : current.items.length == 20 && page * 20 < current.total
        ? '${page + 1}:0'
        : null;
    return SourceCatalogPage(items.sublist(inner, end), next);
  }

  Future<({List<dynamic> items, int total})> _themeBatch(
    int themeId,
    SourceCategorySort sort,
    int number,
  ) {
    final key = '$themeId:${sort.name}:$number';
    final existing = _themePages[key];
    if (existing != null) return existing;
    final loading = () async {
      final raw = await getJson(
        _url('comic/filter/list').replace(
          queryParameters: {
            'status': '0',
            'theme': '$themeId',
            'zone': '0',
            'cate': '0',
            'sortType': '1',
            'page': '$number',
            'size': '20',
          },
        ),
        persistMetadata: true,
      );
      _checkErrno(raw);
      final data = _object(raw['data'], 'data');
      final list = data['comicList'];
      final total = data['totalNum'];
      if (list is! List ||
          total is! int ||
          total < 0 ||
          list.length > 20 ||
          (number - 1) * 20 + list.length > total ||
          (number * 20 < total && list.length != 20) ||
          ((number - 1) * 20 < total && list.isEmpty)) {
        throw const SourceApiException('题材目录总数或分页无效');
      }
      return (items: list, total: total);
    }();
    _themePages[key] = loading;
    loading.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {
        if (identical(_themePages[key], loading)) _themePages.remove(key);
      },
    );
    return loading;
  }

  Future<SourceCatalogPage> _filteredThemeCatalogPage(
    int themeId, {
    required String? cursor,
    required int limit,
    required SourceCategorySort sort,
    required SourcePublicationStatus publicationStatus,
  }) async {
    final prefix = '$themeId:${publicationStatus.name}:';
    if (cursor != null && !cursor.startsWith(prefix)) {
      throw const FormatException('连载状态游标不匹配');
    }
    var (page, inner) = _cursor(cursor?.substring(prefix.length));
    final seen = <String>{};
    for (var prior = 1; prior < page; prior++) {
      for (final raw in (await _themeBatch(themeId, sort, prior)).items) {
        if (raw is Map<String, dynamic>) {
          final id = _comicId(raw);
          if (id != null) seen.add('$id');
        }
      }
    }
    final items = <Comic>[];
    var scanned = 0;
    while (scanned++ < 20) {
      final batch = await _themeBatch(themeId, sort, page);
      if (inner > batch.items.length) {
        throw const SourceApiException('连载状态游标已失效');
      }
      for (final raw in batch.items.take(inner)) {
        if (raw is Map<String, dynamic>) {
          final id = _comicId(raw);
          if (id != null) seen.add('$id');
        }
      }
      for (var index = inner; index < batch.items.length; index++) {
        final raw = batch.items[index];
        if (raw is! Map<String, dynamic>) continue;
        final mapped = _comic({...raw, 'title': raw['name']});
        if (mapped == null || !seen.add(mapped.id)) continue;
        final matches = switch (publicationStatus) {
          SourcePublicationStatus.ongoing => raw['status'] == '连载中',
          SourcePublicationStatus.completed => raw['status'] == '已完结',
          SourcePublicationStatus.all => true,
        };
        if (!matches) continue;
        items.add(mapped);
        if (items.length == limit) {
          final laterMatching = batch.items
              .skip(index + 1)
              .any(
                (entry) =>
                    entry is Map<String, dynamic> &&
                    (publicationStatus == SourcePublicationStatus.ongoing
                        ? entry['status'] == '连载中'
                        : entry['status'] == '已完结'),
              );
          final next =
              !laterMatching &&
                  (batch.items.length < 20 || page * 20 >= batch.total)
              ? null
              : index + 1 < batch.items.length
              ? '$prefix$page:${index + 1}'
              : batch.items.length == 20 && page * 20 < batch.total
              ? '$prefix${page + 1}:0'
              : null;
          return SourceCatalogPage(items, next);
        }
      }
      if (batch.items.length < 20 || page * 20 >= batch.total) {
        return SourceCatalogPage(items, null);
      }
      page++;
      inner = 0;
    }
    return SourceCatalogPage(items, '$prefix$page:$inner');
  }

  Future<SourceCatalogPage> publicationCatalogPage({
    String? cursor,
    int limit = 10,
    SourcePublicationStatus publicationStatus = SourcePublicationStatus.all,
  }) async {
    if (publicationStatus == SourcePublicationStatus.all) {
      return catalogPage(cursor: cursor, limit: limit);
    }
    if (limit < 1 || limit > 10) throw RangeError.range(limit, 1, 10);
    final prefix = '${publicationStatus.name}:';
    if (cursor != null && !cursor.startsWith(prefix)) {
      throw const FormatException('连载状态游标不匹配');
    }
    var (page, inner) = _cursor(cursor?.substring(prefix.length));
    final items = <Comic>[];
    final seen = <String>{};
    for (var prior = 1; prior < page; prior++) {
      for (final raw in await _catalogServerPage(prior)) {
        if (raw is Map<String, dynamic>) {
          final id = _comicId(raw);
          if (id != null) seen.add('$id');
        }
      }
    }
    var scanned = 0;
    while (scanned++ < 20) {
      final batch = await _catalogServerPage(page);
      if (inner > batch.length) throw const SourceApiException('连载状态游标已失效');
      for (final raw in batch.take(inner)) {
        if (raw is Map<String, dynamic>) {
          final id = _comicId(raw);
          if (id != null) seen.add('$id');
        }
      }
      for (var index = inner; index < batch.length; index++) {
        final raw = batch[index];
        if (raw is! Map<String, dynamic>) continue;
        final id = _comicId(raw);
        if (id == null || !seen.add('$id')) continue;
        final matches = switch (publicationStatus) {
          SourcePublicationStatus.ongoing => raw['status'] == '连载中',
          SourcePublicationStatus.completed => raw['status'] == '已完结',
          SourcePublicationStatus.all => true,
        };
        if (!matches) continue;
        final mapped = _comic(raw);
        if (mapped != null) items.add(mapped);
        if (items.length == limit) {
          final next = index + 1 < batch.length
              ? '$prefix$page:${index + 1}'
              : batch.length == 20
              ? '$prefix${page + 1}:0'
              : null;
          return SourceCatalogPage(items, next);
        }
      }
      if (batch.length < 20) return SourceCatalogPage(items, null);
      page++;
      inner = 0;
    }
    return SourceCatalogPage(items, '$prefix$page:$inner');
  }

  Future<Map<String, dynamic>> _searchServerPage(String keyword, int page) {
    final key = '$keyword\u0000$page';
    final existing = _searchPages[key];
    if (existing != null) return existing;
    final uri = _url('search/index').replace(
      queryParameters: {
        'keyword': keyword,
        'page': '$page',
        'sort': '0',
        'size': '20',
      },
    );
    final loading = _loadSearchServerPage(uri);
    _searchPages[key] = loading;
    loading.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {
        if (identical(_searchPages[key], loading)) _searchPages.remove(key);
      },
    );
    return loading;
  }

  Future<Map<String, dynamic>> _loadSearchServerPage(Uri uri) async {
    final raw = await getJson(uri, persistMetadata: true);
    _checkErrno(raw);
    final data = _object(raw['data'], 'data');
    if (data['list'] is! List ||
        data['total'] is! int ||
        (data['total'] as int) < 0 ||
        (data['list'] as List).length > 20) {
      throw const SourceApiException('搜索结果结构不正确');
    }
    return raw;
  }

  Future<List<dynamic>> _catalogServerPage(int page) {
    final existing = _catalogPages[page];
    if (existing != null) return existing;
    final loading = _loadCatalogServerPage(page);
    _catalogPages[page] = loading;
    loading.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {
        if (identical(_catalogPages[page], loading)) {
          _catalogPages.remove(page);
        }
      },
    );
    return loading;
  }

  Future<List<dynamic>> _loadCatalogServerPage(int page) async {
    final raw = await getJson(
      _url('comic/update/list/0/$page'),
      persistMetadata: true,
    );
    _checkErrno(raw);
    final data = raw['data'];
    if (data is! List) throw const SourceApiException('目录缺少 data 数组');
    if (data.length > 20) {
      throw const SourceApiException('目录单页超过已验证的 20 条结构');
    }
    return data;
  }

  static void _checkErrno(Map<String, dynamic> raw) {
    final errno = raw['errno'];
    if (errno == null || errno == 0) return;
    final message = raw['errmsg'];
    final detail = message is String && message.isNotEmpty
        ? message.substring(0, message.length.clamp(0, 120))
        : '未知错误';
    throw SourceApiException('来源业务错误 $errno：$detail');
  }

  static Map<String, dynamic> _object(Object? value, String field) {
    if (value is Map<String, dynamic>) return value;
    throw SourceApiException('来源缺少 $field');
  }

  static int? _positiveId(Object? value) =>
      value is int && value > 0 ? value : null;

  static int? _comicId(Map<String, dynamic> raw) =>
      _positiveId(raw['comic_id']) ?? _positiveId(raw['id']);

  Comic? _comic(Map<String, dynamic> raw) {
    final comicId = _comicId(raw);
    final title = raw['title'];
    if (comicId == null || title is! String || title.trim().isEmpty) {
      return null;
    }
    final cover = raw['cover'];
    final tags = _tagsFromTypes(raw['types']);
    return Comic(
      id: '$comicId',
      title: title.trim(),
      sourceId: id,
      cover: cover is String && Uri.tryParse(cover)?.scheme == 'https'
          ? cover
          : null,
      tags: List.unmodifiable(tags),
      synopsis: raw['description'] is String
          ? (raw['description'] as String).trim()
          : '',
    );
  }

  static List<ComicTag> _tagsFromTypes(Object? types) {
    final names = <String>[];
    if (types is String) {
      names.addAll(types.split(RegExp(r'[,/、]')));
    } else if (types is List) {
      for (final entry in types) {
        if (entry is Map && entry['tag_name'] is String) {
          names.add(entry['tag_name'] as String);
        }
      }
    }
    return names
        .map((name) => name.trim())
        .where((name) => name.isNotEmpty)
        .toSet()
        .map((name) => ComicTag(name: name))
        .toList();
  }

  static (int, int) _cursor(String? value) {
    if (value == null) return (1, 0);
    final match = RegExp(r'^(\d{1,6}):(\d{1,2})$').firstMatch(value);
    if (match == null) throw const FormatException('目录游标无效');
    final page = int.parse(match.group(1)!);
    final offset = int.parse(match.group(2)!);
    if (page < 1 || offset >= 20) {
      throw const FormatException('目录游标无效');
    }
    return (page, offset);
  }

  @override
  Future<SourceCatalogPage> catalogPage({
    String? cursor,
    int limit = 10,
  }) async {
    if (limit < 1 || limit > 10) throw RangeError.range(limit, 1, 10);
    final (serverPage, offset) = _cursor(cursor);
    final data = await _catalogServerPage(serverPage);
    if (offset > data.length) throw const SourceApiException('目录游标已失效');
    final end = (offset + limit).clamp(0, data.length);
    final seen = <String>{};
    final items = <Comic>[];
    for (final entry in data.skip(offset).take(end - offset)) {
      if (entry is! Map<String, dynamic>) continue;
      final comic = _comic(entry);
      if (comic != null && seen.add(comic.id)) items.add(comic);
    }
    final next = end < data.length
        ? '$serverPage:$end'
        : data.length == 20
        ? '${serverPage + 1}:0'
        : null;
    return SourceCatalogPage(items, next);
  }

  @override
  Future<List<Comic>> comics() async => (await catalogPage(limit: 10)).items;

  Future<SourceCatalogPage> searchPage(
    String query, {
    String? cursor,
    int limit = 10,
  }) async {
    final keyword = query.trim();
    if (keyword.isEmpty) throw const FormatException('搜索词不能为空');
    if (limit < 1 || limit > 10) throw RangeError.range(limit, 1, 10);
    final (serverPage, offset) = _cursor(cursor);
    final raw = await _searchServerPage(keyword, serverPage);
    _checkErrno(raw);
    final data = _object(raw['data'], 'data');
    final list = data['list'];
    final total = data['total'];
    if (list is! List || total is! int || total < 0 || list.length > 20) {
      throw const SourceApiException('搜索结果结构不正确');
    }
    if (offset > list.length) throw const SourceApiException('搜索游标已失效');
    final end = (offset + limit).clamp(0, list.length);
    final seen = <String>{};
    final items = <Comic>[];
    for (final entry in list.skip(offset).take(end - offset)) {
      if (entry is! Map<String, dynamic>) continue;
      final comic = _comic(entry);
      if (comic != null && seen.add(comic.id)) items.add(comic);
    }
    final next = end < list.length
        ? '$serverPage:$end'
        : serverPage * 20 < total
        ? '${serverPage + 1}:0'
        : null;
    return SourceCatalogPage(items, next);
  }

  Future<Map<String, dynamic>> _detail(int comicId) async {
    final raw = await getJson(
      _url('comic/detail/$comicId')
          .replace(queryParameters: {'channel': 'android'}),
      persistMetadata: true,
    );
    _checkErrno(raw);
    final detail = _object(_object(raw['data'], 'data')['data'], 'data.data');
    final returnedId = _comicId(detail);
    if (returnedId != null && returnedId != comicId) {
      throw const SourceApiException('详情返回了另一部作品');
    }
    return detail;
  }

  int _requestedComicId(Comic comic) {
    final comicId = int.tryParse(comic.id);
    if (comic.sourceId != id || comicId == null || comicId <= 0) {
      throw const FormatException('作品 ID 无效');
    }
    return comicId;
  }

  @override
  Future<Comic> detail(Comic comic) async {
    final body = await _detail(_requestedComicId(comic));
    return _comic(body) ?? (throw const SourceApiException('详情缺少作品标题或 ID'));
  }

  @override
  Future<List<Chapter>> chapters(Comic comic) async {
    final detail = await _detail(_requestedComicId(comic));
    final groups = detail['chapters'];
    if (groups is! List) throw const SourceApiException('详情缺少章节分组');
    final chapters = <Chapter>[];
    final seen = <int>{};
    for (final group in groups) {
      if (group is! Map<String, dynamic> || group['data'] is! List) continue;
      final entries = <({int id, String title, int? order, int index})>[];
      for (final entry in group['data'] as List) {
        if (entry is! Map<String, dynamic>) continue;
        final chapterId = _positiveId(entry['chapter_id']);
        final title = entry['chapter_title'];
        if (chapterId == null ||
            title is! String ||
            title.trim().isEmpty ||
            !seen.add(chapterId)) {
          continue;
        }
        entries.add((
          id: chapterId,
          title: title.trim(),
          order: entry['chapter_order'] is int
              ? entry['chapter_order'] as int
              : null,
          index: entries.length,
        ));
      }
      // The API returns newest first for known series. Only chapter_order
      // defines story order; opaque IDs and titles cannot place extras.
      final orders = entries.map((entry) => entry.order).toList();
      final allOrdersPresent = orders.every((order) => order != null);
      final hasDuplicateOrder = orders.toSet().length != entries.length;
      if ((!allOrdersPresent || hasDuplicateOrder) && entries.isNotEmpty) {
        developer.log(
          'Chapter order needs review for comic ${comic.id}, '
          'group ${group['title']}: missing or repeated chapter_order',
          name: 'paopao_manga.sources',
          level: 900,
        );
      }
      final sorted = [...entries];
      // Repeated numeric positions still have a defined place in the story.
      // Keep their API relative order; only a missing position prevents sorting.
      if (allOrdersPresent) {
        sorted.sort((a, b) {
          final byOrder = a.order!.compareTo(b.order!);
          return byOrder != 0 ? byOrder : a.index.compareTo(b.index);
        });
      }
      for (final entry in sorted) {
        chapters.add(
          Chapter(
            id: '${entry.id}',
            title: entry.title,
            number: chapters.length + 1,
          ),
        );
      }
    }
    if (chapters.isEmpty) throw const SourceApiException('详情没有可读取的章节');
    return chapters;
  }

  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) async {
    final comicId = _requestedComicId(comic);
    final chapterId = int.tryParse(chapter.id);
    if (chapterId == null || chapterId <= 0) {
      throw const FormatException('章节 ID 无效');
    }
    final raw = await getJson(_url('comic/chapter/$comicId/$chapterId'));
    _checkErrno(raw);
    final body = _object(_object(raw['data'], 'data')['data'], 'data.data');
    if (_positiveId(body['comic_id']) != comicId ||
        _positiveId(body['chapter_id']) != chapterId) {
      throw const SourceApiException('章节响应 ID 不匹配');
    }
    if (body['canRead'] != true) {
      throw const SourceApiException('当前章节不可阅读');
    }
    final count = body['picnum'];
    final hd = body['page_url_hd'];
    final fallback = body['page_url'];
    final urls = hd is List && hd.isNotEmpty ? hd : fallback;
    if (count is! int ||
        count < 1 ||
        count > 5000 ||
        urls is! List ||
        urls.length != count) {
      throw const SourceApiException('章节页数或页序不完整');
    }
    final pages = <ComicPage>[];
    final seen = <String>{};
    for (final value in urls) {
      if (value is! String || !seen.add(value)) {
        throw const SourceApiException('章节页地址重复或缺失');
      }
      final uri = Uri.tryParse(value);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host != 'images.zaimanhua.com' ||
          uri.userInfo.isNotEmpty ||
          uri.hasFragment ||
          (uri.queryParameters['sign'] ?? '').isEmpty ||
          (uri.queryParameters['t'] ?? '').isEmpty) {
        throw const SourceApiException('章节页地址不受支持');
      }
      pages.add(ComicPage(value));
    }
    return pages;
  }

  @override
  Future<ComicPage> refreshPage(
    Comic comic,
    Chapter chapter,
    int pageIndex,
  ) async {
    final refreshed = await pages(comic, chapter);
    if (pageIndex < 0 || pageIndex >= refreshed.length) {
      throw RangeError.index(pageIndex, refreshed);
    }
    return refreshed[pageIndex];
  }
}

/// Opt-in HTTPS JSON feed protocol; it never interprets @js or eval fields.
/// GET /catalog?limit=10&cursor=... -> {schemaVersion:1,items:[...],nextCursor?}
/// GET /comics/{id} -> {schemaVersion:1,id,title,chapters:[...]}
/// GET /comics/{id}/chapters/{chapterId} -> {schemaVersion:1,pages:[{url}]}
class JsonFeedSource extends ConfiguredOnlineSource {
  JsonFeedSource(super.configuration, {super.client, super.database}) {
    if (configuration.type != ConfiguredSourceType.jsonFeed) {
      throw const FormatException('JSON feed 来源类型不正确');
    }
  }

  Uri _url(String path) => Uri.parse('${configuration.baseUrl}/$path');

  static void _schema(Map<String, dynamic> raw) {
    if (raw['schemaVersion'] != 1) {
      throw const SourceApiException('JSON feed 协议版本不受支持');
    }
  }

  static String _id(Object? value) {
    if (value is! String || !RegExp(r'^[A-Za-z0-9_-]{1,80}$').hasMatch(value)) {
      throw const SourceApiException('JSON feed ID 无效');
    }
    return value;
  }

  static String? _imageUrl(Object? value) {
    if (value == null) return null;
    if (value is! String) throw const SourceApiException('图片 URL 无效');
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      throw const SourceApiException('图片必须使用 HTTPS');
    }
    return value;
  }

  @override
  Future<SourceCatalogPage> catalogPage({
    String? cursor,
    int limit = 10,
  }) async {
    if (limit < 1 || limit > 10) throw RangeError.range(limit, 1, 10);
    if (cursor != null && cursor.length > 200) {
      throw const FormatException('目录游标过长');
    }
    final parameters = <String, String>{'limit': '$limit'};
    if (cursor != null) {
      parameters['cursor'] = cursor;
    }
    final raw = await getJson(
      _url('catalog').replace(queryParameters: parameters),
      persistMetadata: true,
    );
    _schema(raw);
    final items = raw['items'];
    if (items is! List || items.length > limit) {
      throw const SourceApiException('JSON feed 目录批量超过上限');
    }
    final result = <Comic>[];
    final seen = <String>{};
    for (final entry in items) {
      if (entry is! Map<String, dynamic>) {
        throw const SourceApiException('JSON feed 作品记录无效');
      }
      final comicId = _id(entry['id']);
      final title = entry['title'];
      if (title is! String || title.trim().isEmpty || !seen.add(comicId)) {
        throw const SourceApiException('JSON feed 作品标题或 ID 无效');
      }
      result.add(
        Comic(
          id: comicId,
          title: title.trim(),
          sourceId: id,
          cover: _imageUrl(entry['coverUrl']),
        ),
      );
    }
    final next = raw['nextCursor'];
    if (next != null &&
        (next is! String || next.isEmpty || next.length > 200)) {
      throw const SourceApiException('JSON feed 下一页游标无效');
    }
    if (next != null && (next == cursor || result.isEmpty)) {
      throw const SourceApiException('JSON feed 下一页游标没有推进');
    }
    return SourceCatalogPage(result, next as String?);
  }

  @override
  Future<List<Comic>> comics() async => (await catalogPage()).items;

  @override
  Future<Comic> detail(Comic comic) async {
    if (comic.sourceId != id) throw const FormatException('作品来源不匹配');
    final comicId = _id(comic.id);
    final raw = await getJson(
      _url('comics/${Uri.encodeComponent(comicId)}'),
      persistMetadata: true,
    );
    _schema(raw);
    if (raw['id'] != comicId ||
        raw['title'] is! String ||
        (raw['title'] as String).trim().isEmpty) {
      throw const SourceApiException('JSON feed 详情 ID 或标题无效');
    }
    return Comic(
      id: comicId,
      title: (raw['title'] as String).trim(),
      sourceId: id,
      cover: _imageUrl(raw['coverUrl']),
    );
  }

  @override
  Future<List<Chapter>> chapters(Comic comic) async {
    if (comic.sourceId != id) throw const FormatException('作品来源不匹配');
    final comicId = _id(comic.id);
    final raw = await getJson(
      _url('comics/${Uri.encodeComponent(comicId)}'),
      persistMetadata: true,
    );
    _schema(raw);
    if (raw['id'] != comicId || raw['chapters'] is! List) {
      throw const SourceApiException('JSON feed 详情章节无效');
    }
    final result = <Chapter>[];
    final seen = <String>{};
    for (final entry in raw['chapters'] as List) {
      if (entry is! Map<String, dynamic>) {
        throw const SourceApiException('JSON feed 章节记录无效');
      }
      final chapterId = _id(entry['id']);
      final title = entry['title'];
      if (title is! String || title.trim().isEmpty || !seen.add(chapterId)) {
        throw const SourceApiException('JSON feed 章节 ID 或标题无效');
      }
      result.add(
        Chapter(id: chapterId, title: title.trim(), number: result.length + 1),
      );
    }
    return result;
  }

  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) async {
    if (comic.sourceId != id) throw const FormatException('作品来源不匹配');
    final comicId = _id(comic.id);
    final chapterId = _id(chapter.id);
    final raw = await getJson(
      _url(
        'comics/${Uri.encodeComponent(comicId)}/chapters/${Uri.encodeComponent(chapterId)}',
      ),
      persistMetadata: true,
    );
    _schema(raw);
    if (raw['comicId'] != comicId ||
        raw['chapterId'] != chapterId ||
        raw['pages'] is! List ||
        (raw['pages'] as List).isEmpty ||
        (raw['pages'] as List).length > 5000) {
      throw const SourceApiException('JSON feed 页列表无效');
    }
    final seen = <String>{};
    final result = <ComicPage>[];
    for (final entry in raw['pages'] as List) {
      if (entry is! Map<String, dynamic>) {
        throw const SourceApiException('JSON feed 页记录无效');
      }
      final url = _imageUrl(entry['url']);
      if (url == null || !seen.add(url)) {
        throw const SourceApiException('JSON feed 页地址缺失或重复');
      }
      result.add(ComicPage(url));
    }
    return result;
  }

  @override
  Future<ComicPage> refreshPage(
    Comic comic,
    Chapter chapter,
    int pageIndex,
  ) async {
    final refreshed = await pages(comic, chapter);
    if (pageIndex < 0 || pageIndex >= refreshed.length) {
      throw RangeError.index(pageIndex, refreshed);
    }
    return refreshed[pageIndex];
  }
}
