import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:pointycastle/export.dart';

import 'app_database.dart';
import 'configured_sources.dart';
import 'manga.dart';

/// One entry in the source's own popularity ordering. Missing metadata stays
/// absent rather than being inferred from update time or the rank number.
class CopyPopularItem {
  const CopyPopularItem({
    required this.comic,
    required this.rank,
    this.author,
    this.popularity,
    this.tags = const [],
  });

  final Comic comic;
  final int rank;
  final String? author;
  final int? popularity;
  final List<String> tags;
}

class CopyTheme {
  const CopyTheme(this.slug, this.name);
  final String slug;
  final String name;
}

/// Web protocol adapter with bounded chapter and page fallback nodes.
class CopyMangaWebSource extends ConfiguredOnlineSource {
  CopyMangaWebSource(super.configuration, {super.client, super.database}) {
    if (configuration.type != ConfiguredSourceType.copyMangaWeb ||
        configuration.baseUrl != 'https://www.copy20.com') {
      throw const FormatException('拷贝漫画网页配置地址不受支持');
    }
  }

  final _catalogPages = <int, Future<_CopyCatalogBatch>>{};
  final _popularCatalogPages = <int, Future<_CopyCatalogBatch>>{};
  final _themeCatalogPages = <String, Future<_CopyCatalogBatch>>{};
  Future<List<CopyTheme>>? _themesFuture;
  final _searchPages = <String, Future<_CopySearchBatch>>{};
  Future<List<CopyPopularItem>>? _popularItems;
  static final _slugPattern = RegExp(r'^[a-zA-Z0-9_-]{1,120}$');
  static const _hotHosts = [
    'mapi.hotmangasf.com',
    'mapi.elfgjfghkk.club',
    'mapi.fgjfghkkcenter.club',
  ];

  Uri _url(String path) => Uri.parse('${configuration.baseUrl}/$path');

  static String _slug(String value) {
    if (!_slugPattern.hasMatch(value)) {
      throw const FormatException('网页作品或章节 ID 无效');
    }
    return value;
  }

  static Uri _imageUrl(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        !(uri.host == 'mangafunb.fun' || uri.host.endsWith('.mangafunb.fun'))) {
      throw const SourceApiException('网页图片地址不受支持');
    }
    return uri;
  }

  Future<String> _getHtml(Uri uri) async {
    final request = httpRequest(uri);
    final response = await client
        .send(request)
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      await response.stream.drain<void>();
      throw SourceApiException('网页来源返回 HTTP ${response.statusCode}');
    }
    if (!(response.headers['content-type'] ?? '').toLowerCase().contains(
      'html',
    )) {
      await response.stream.drain<void>();
      throw const SourceApiException('网页来源未返回 HTML');
    }
    final bytes = <int>[];
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 20),
    )) {
      bytes.addAll(chunk);
      if (bytes.length > 2 * 1024 * 1024) {
        throw const SourceApiException('网页响应超过 2 MB');
      }
    }
    if (bytes.isEmpty) throw const SourceApiException('网页响应为空');
    return utf8.decode(bytes);
  }

  /// Browser style Accept is used only for the documented public HTML route.
  static http.Request httpRequest(Uri uri) => http.Request('GET', uri)
    ..headers.addAll({
      'Accept': 'text/html,application/xhtml+xml',
      'User-Agent': 'Mozilla/5.0',
    });

  Future<Map<String, dynamic>> _hotJson(Uri uri) =>
      _loadHotJson(uri).timeout(const Duration(seconds: 20));

  Future<Map<String, dynamic>> _loadHotJson(Uri uri) async {
    final request = http.Request('GET', uri)
      ..headers.addAll({
        'Accept': 'application/json',
        'platform': '3',
        'User-Agent': 'Mozilla/5.0 (Linux; Android 15; Mobile)',
        'webp': '1',
        'version': '2024.04.28',
        'X-Requested-With': 'com.manga2020.app',
      });
    final response = await client
        .send(request)
        .timeout(const Duration(seconds: 8));
    if (response.statusCode != 200) {
      await response.stream.drain<void>();
      throw SourceApiException('章节节点返回 HTTP ${response.statusCode}');
    }
    final bytes = <int>[];
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 12),
    )) {
      bytes.addAll(chunk);
      if (bytes.length > 2 * 1024 * 1024) {
        throw const SourceApiException('章节节点响应超过 2 MB');
      }
    }
    Map<String, dynamic> body;
    try {
      final value = jsonDecode(utf8.decode(bytes));
      if (value is! Map<String, dynamic>) {
        throw const FormatException('响应不是 JSON 对象');
      }
      body = value;
    } on FormatException {
      throw const SourceApiException('章节节点返回无效 JSON');
    }
    if (body['code'] != 200) {
      throw _CopyBusinessException(body['code']);
    }
    final results = body['results'];
    if (results is! Map<String, dynamic>) {
      throw const SourceApiException('章节节点缺少 results');
    }
    return results;
  }

  Future<_CopyCatalogBatch> _catalogServerPage(int offset) {
    final existing = _catalogPages[offset];
    if (existing != null) return existing;
    final loading = _loadCatalogServerPage(offset);
    _catalogPages[offset] = loading;
    loading.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {
        if (identical(_catalogPages[offset], loading)) {
          _catalogPages.remove(offset);
        }
      },
    );
    return loading;
  }

  Future<_CopyCatalogBatch> _loadCatalogServerPage(int offset) async {
    final uri = _url('comics').replace(
      queryParameters: {
        'ordering': '-datetime_updated',
        'offset': '$offset',
        'limit': '50',
      },
    );
    Map<String, dynamic> payload;
    try {
      final document = html_parser.parse(await _getHtml(uri));
      final box = document.querySelector('div.exemptComic-box');
      if (box == null) throw const SourceApiException('网页目录缺少数据块');
      final total = int.tryParse(box.attributes['total'] ?? '');
      final literal = box.attributes['list'];
      if (total == null || total < 0 || literal == null) {
        throw const SourceApiException('网页目录总数或条目缺失');
      }
      final entries = _PythonLiteralParser(literal).parse();
      if (entries is! List || entries.length > 50) {
        throw const SourceApiException('网页目录单页结构不正确');
      }
      payload = {'total': total, 'items': entries};
      if (database != null) {
        await database!.writeSourceMetadata(
          id,
          uri.toString(),
          payload,
          expiresAt: DateTime.now()
              .add(const Duration(hours: 6))
              .millisecondsSinceEpoch,
        );
      }
    } on Exception catch (webError) {
      try {
        payload = await _hotCatalog(offset);
        await database?.writeSourceMetadata(
          id,
          uri.toString(),
          payload,
          expiresAt: DateTime.now()
              .add(const Duration(hours: 6))
              .millisecondsSinceEpoch,
        );
      } on Exception {
        final cached = await database?.readSourceMetadata(id, uri.toString());
        if (cached == null) throw webError;
        payload = cached;
      }
    }
    final rawItems = payload['items'];
    if (rawItems is! List || rawItems.length > 50) {
      throw const SourceApiException('网页目录缓存结构不正确');
    }
    final items = <Comic>[];
    final seen = <String>{};
    for (final raw in rawItems) {
      final comic = _comicFromRaw(raw);
      if (!seen.add(comic.id)) throw const SourceApiException('网页目录作品重复');
      items.add(comic);
    }
    return _CopyCatalogBatch(items);
  }

  Future<Map<String, dynamic>> _hotCatalog(
    int offset, {
    String ordering = '-datetime_updated',
    String? theme,
  }) async {
    Exception? lastError;
    for (final host in _hotHosts) {
      try {
        final result = await _hotJson(
          Uri.https(host, '/api/v3/comics', {
            'free_type': '1',
            'limit': '50',
            'offset': '$offset',
            'ordering': ordering,
            'platform': '3',
            'theme': ?theme,
          }),
        );
        final entries = result['list'];
        final total = result['total'];
        if (total is! int ||
            total < 0 ||
            total > 1000000 ||
            result['offset'] != offset ||
            entries is! List ||
            entries.length > 50 ||
            offset + entries.length > total ||
            (offset < total && entries.isEmpty)) {
          throw const SourceApiException('章节节点目录总数或分页无效');
        }
        final seen = <String>{};
        for (final raw in entries) {
          final comic = _comicFromRaw(raw);
          if (!seen.add(comic.id)) {
            throw const SourceApiException('章节节点目录作品重复');
          }
        }
        return {'total': total, 'items': entries};
      } on Exception catch (error) {
        lastError = error;
      }
    }
    throw lastError ?? const SourceApiException('所有目录节点均不可用');
  }

  /// Returns the source's selectable theme filters, each verified to be usable.
  Future<List<CopyTheme>> themes() {
    final existing = _themesFuture;
    if (existing != null) return existing;
    final loading = _loadThemes();
    _themesFuture = loading;
    loading.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {
        if (identical(_themesFuture, loading)) _themesFuture = null;
      },
    );
    return loading;
  }

  Future<List<CopyTheme>> _loadThemes() async {
    Exception? lastError;
    for (final host in _hotHosts) {
      try {
        final result = await _hotJson(
          Uri.https(host, '/api/v3/h5/filter/comic/tags', {
            'type': '1',
            'platform': '3',
          }),
        );
        final list = result['theme'];
        if (list is! List || list.isEmpty || list.length > 100) {
          throw const SourceApiException('题材标签列表无效');
        }
        final seen = <String>{};
        final tags = <CopyTheme>[];
        for (final item in list) {
          if (item is! Map<String, dynamic> ||
              item['path_word'] is! String ||
              item['name'] is! String) {
            throw const SourceApiException('题材标签记录无效');
          }
          final slug = _slug(item['path_word'] as String);
          final name = (item['name'] as String).trim();
          if (name.isEmpty || !seen.add(slug)) {
            throw const SourceApiException('题材标签重复或内容无效');
          }
          tags.add(CopyTheme(slug, name));
        }
        return List.unmodifiable(tags);
      } on Exception catch (error) {
        lastError = error;
      }
    }
    throw lastError ?? const SourceApiException('题材标签暂不可用');
  }

  /// Count distinct source popular top-ten comics carrying each theme.
  /// This measures chart coverage, never tag selections or reader counts.
  Future<Map<String, int>> popularThemeCoverage() async {
    final top = await popularTopTen();
    final counts = <String, int>{};
    for (final item in top) {
      Exception? lastError;
      Map<String, dynamic>? comic;
      for (final host in _hotHosts) {
        try {
          final result = await _hotJson(
            Uri.https(host, '/api/v3/comic2/${_slug(item.comic.id)}', {
              'platform': '3',
            }),
          );
          final raw = result['comic'];
          if (raw is! Map<String, dynamic> ||
              raw['path_word'] != item.comic.id) {
            throw const SourceApiException('热门题材详情作品 ID 无效');
          }
          comic = raw;
          break;
        } on Exception catch (error) {
          lastError = error;
        }
      }
      if (comic == null) {
        throw lastError ?? const SourceApiException('热门题材详情不可用');
      }
      final themes = comic['theme'];
      if (themes is! List) continue;
      final onComic = <String>{};
      for (final entry in themes) {
        if (entry is Map<String, dynamic> && entry['path_word'] is String) {
          final slug = _slug(entry['path_word'] as String);
          if (onComic.add(slug)) {
            counts.update(slug, (value) => value + 1, ifAbsent: () => 1);
          }
        }
      }
    }
    return Map.unmodifiable(counts);
  }

  /// A 50-record server page is exposed as stable batches of at most ten.
  Future<SourceCatalogPage> themeCatalogPage(
    String themeSlug, {
    String? cursor,
    int limit = 10,
    SourceCategorySort sort = SourceCategorySort.sourcePopular,
    SourcePublicationStatus publicationStatus = SourcePublicationStatus.all,
  }) async {
    if (publicationStatus != SourcePublicationStatus.all) {
      throw const SourceApiException('拷贝漫画连载状态筛选暂不支持');
    }
    final slug = _slug(themeSlug);
    if (!(await themes()).any((tag) => tag.slug == slug)) {
      throw const FormatException('题材标签不在来源可选列表');
    }
    if (limit < 1 || limit > 10) throw RangeError.range(limit, 1, 10);
    final (offset, inner) = _cursor(cursor);
    Future<_CopyCatalogBatch> batchAt(int pageOffset) {
      final key = '$slug:${sort.name}:$pageOffset';
      final existing = _themeCatalogPages[key];
      if (existing != null) return existing;
      final loading =
          _hotCatalog(
            pageOffset,
            theme: slug,
            ordering: sort == SourceCategorySort.sourcePopular
                ? '-popular'
                : '-datetime_updated',
          ).then((result) {
            final items = <Comic>[];
            for (final raw in result['items'] as List) {
              items.add(_comicFromRaw(raw));
            }
            return _CopyCatalogBatch(items, total: result['total'] as int);
          });
      _themeCatalogPages[key] = loading;
      loading.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {
          if (identical(_themeCatalogPages[key], loading)) {
            _themeCatalogPages.remove(key);
          }
        },
      );
      return loading;
    }

    final batch = await batchAt(offset);
    final previous = <String>{};
    for (var prior = 0; prior < offset; prior += 50) {
      previous.addAll((await batchAt(prior)).items.map((comic) => comic.id));
    }
    final items = batch.items
        .where((comic) => !previous.contains(comic.id))
        .toList();
    if (inner > items.length) throw const SourceApiException('题材目录游标已失效');
    final end = (inner + limit).clamp(0, items.length);
    final next = end < items.length
        ? '$offset:$end'
        : batch.items.length == 50 &&
              offset + batch.items.length < (batch.total ?? 0)
        ? '${offset + 50}:0'
        : null;
    return SourceCatalogPage(items.sublist(inner, end), next);
  }

  /// Uses the source's popularity sort; it never treats recent updates as hot.
  /// The public web payload omits numeric popularity, while the fallback API
  /// may provide it. Both paths keep the server's ordering unchanged.
  Future<List<CopyPopularItem>> popularTopTen() async =>
      (await _loadPopularItems()).take(10).toList(growable: false);

  Future<List<CopyPopularItem>> _loadPopularItems() {
    final existing = _popularItems;
    if (existing != null) return existing;
    final loading = _fetchPopularItems();
    _popularItems = loading;
    loading.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {
        if (identical(_popularItems, loading)) _popularItems = null;
      },
    );
    return loading;
  }

  Future<List<CopyPopularItem>> _fetchPopularItems() async {
    List rawItems;
    final uri = _url('comics').replace(
      queryParameters: {'ordering': '-popular', 'offset': '0', 'limit': '50'},
    );
    try {
      final document = html_parser.parse(await _getHtml(uri));
      final box = document.querySelector('div.exemptComic-box');
      final literal = box?.attributes['list'];
      if (literal == null) {
        throw const SourceApiException('热门目录缺少数据块');
      }
      final parsed = _PythonLiteralParser(literal).parse();
      if (parsed is! List || parsed.isEmpty || parsed.length > 50) {
        throw const SourceApiException('热门目录结构无效');
      }
      rawItems = parsed;
    } on Exception {
      final fallback = await _hotCatalog(0, ordering: '-popular');
      rawItems = fallback['items'] as List;
    }
    final result = <CopyPopularItem>[];
    final seen = <String>{};
    for (final raw in rawItems) {
      if (raw is! Map) {
        throw const SourceApiException('热门作品记录无效');
      }
      final comic = _comicFromRaw(raw);
      if (!seen.add(comic.id)) continue;
      final authors = raw['author'];
      final authorNames = authors is List
          ? authors
                .whereType<Map>()
                .map((entry) => entry['name'])
                .whereType<String>()
                .where((name) => name.trim().isNotEmpty)
                .toList()
          : <String>[];
      final themes = raw['theme'];
      final tags = themes is List
          ? themes
                .whereType<Map>()
                .map((entry) => entry['name'])
                .whereType<String>()
                .where((name) => name.trim().isNotEmpty)
                .toList()
          : <String>[];
      final score = raw['popular'];
      result.add(
        CopyPopularItem(
          comic: comic,
          rank: result.length + 1,
          author: authorNames.isEmpty ? null : authorNames.join('、'),
          popularity: score is int && score >= 0 ? score : null,
          tags: List.unmodifiable(tags),
        ),
      );
      if (result.length == 50) break;
    }
    if (result.isEmpty) {
      throw const SourceApiException('热门目录暂不可用');
    }
    return result;
  }

  @override
  Future<SourceRankPage> rankPage({String? cursor, int limit = 10}) async {
    if (limit < 1 || limit > 10) throw RangeError.range(limit, 1, 10);
    final offset = cursor == null ? 0 : int.tryParse(cursor);
    if (offset == null ||
        offset < 0 ||
        offset > 50 ||
        (cursor != null && '$offset' != cursor)) {
      throw const FormatException('拷贝漫画榜单游标无效');
    }
    final all = await _loadPopularItems();
    if (offset > all.length) throw const FormatException('拷贝漫画榜单游标已失效');
    final end = (offset + limit).clamp(0, all.length);
    return SourceRankPage(
      List.unmodifiable([
        for (var index = offset; index < end; index++)
          SourceRankedComic(
            all[index].comic,
            all[index].rank,
            all[index].popularity,
            author: all[index].author,
            tags: all[index].tags,
          ),
      ]),
      end < all.length ? '$end' : null,
    );
  }

  Comic _comicFromRaw(Object? raw) {
    if (raw is! Map) throw const SourceApiException('网页作品记录无效');
    final slug = raw['path_word'];
    final title = raw['name'];
    final cover = raw['cover'];
    if (slug is! String ||
        title is! String ||
        title.trim().isEmpty ||
        cover is! String) {
      throw const SourceApiException('网页作品缺少关键字段');
    }
    _slug(slug);
    _imageUrl(cover);
    final rawThemes = raw['theme'];
    final tags = <ComicTag>[];
    final seenTags = <String>{};
    if (rawThemes is List) {
      for (final value in rawThemes) {
        if (value is! Map) continue;
        final name = value['name'];
        final slugValue = value['path_word'];
        if (name is! String || name.trim().isEmpty) continue;
        final tagSlug = slugValue is String && _slugPattern.hasMatch(slugValue)
            ? slugValue
            : null;
        if (seenTags.add(tagSlug ?? name.trim())) {
          tags.add(ComicTag(name: name.trim(), slug: tagSlug));
        }
      }
    }
    return Comic.withCoverHeaders(
      id: slug,
      title: title.trim(),
      sourceId: id,
      cover: cover,
      coverHeaders: {'Referer': _url('comic/$slug').toString()},
      tags: tags,
    );
  }

  static (int, int) _cursor(String? cursor) {
    if (cursor == null) return (0, 0);
    final match = RegExp(r'^(0|[1-9]\d{0,6}):(0|[1-9]\d?)$').firstMatch(cursor);
    if (match == null) throw const FormatException('网页目录游标无效');
    final offset = int.parse(match.group(1)!);
    final inner = int.parse(match.group(2)!);
    if (offset % 50 != 0 || inner >= 50) {
      throw const FormatException('网页目录游标无效');
    }
    return (offset, inner);
  }

  @override
  Future<SourceCatalogPage> catalogPage({
    String? cursor,
    int limit = 10,
  }) async {
    if (limit < 1 || limit > 10) throw RangeError.range(limit, 1, 10);
    final (offset, inner) = _cursor(cursor);
    final batch = await _catalogServerPage(offset);
    final previous = <String>{};
    for (final entry in _catalogPages.entries) {
      if (entry.key >= offset) continue;
      previous.addAll((await entry.value).items.map((comic) => comic.id));
    }
    final items = batch.items
        .where((comic) => !previous.contains(comic.id))
        .toList();
    if (inner > items.length) throw const SourceApiException('网页目录游标已失效');
    final end = (inner + limit).clamp(0, items.length);
    final pageItems = items.sublist(inner, end);
    final next = end < items.length
        ? '$offset:$end'
        : batch.items.length == 50
        ? '${offset + 50}:0'
        : null;
    return SourceCatalogPage(pageItems, next);
  }

  @override
  Future<List<Comic>> comics() async => (await catalogPage()).items;

  /// Source popular order for the unfiltered category list. Discovery keeps
  /// using [catalogPage], which follows the source's recent update order.
  Future<SourceCatalogPage> categoryCatalogPage({
    String? cursor,
    int limit = 10,
    SourcePublicationStatus publicationStatus = SourcePublicationStatus.all,
  }) async {
    if (publicationStatus != SourcePublicationStatus.all) {
      throw const SourceApiException('拷贝漫画连载状态筛选暂不支持');
    }
    if (limit < 1 || limit > 10) throw RangeError.range(limit, 1, 10);
    final (offset, inner) = _cursor(cursor);
    Future<_CopyCatalogBatch> batchAt(int pageOffset) {
      final existing = _popularCatalogPages[pageOffset];
      if (existing != null) return existing;
      final loading = _hotCatalog(pageOffset, ordering: '-popular').then((
        data,
      ) {
        final comics = <Comic>[
          for (final item in data['items'] as List) _comicFromRaw(item),
        ];
        return _CopyCatalogBatch(comics, total: data['total'] as int);
      });
      _popularCatalogPages[pageOffset] = loading;
      loading.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {
          if (identical(_popularCatalogPages[pageOffset], loading)) {
            _popularCatalogPages.remove(pageOffset);
          }
        },
      );
      return loading;
    }

    final batch = await batchAt(offset);
    final previous = <String>{};
    for (var prior = 0; prior < offset; prior += 50) {
      previous.addAll((await batchAt(prior)).items.map((comic) => comic.id));
    }
    final items = batch.items
        .where((comic) => !previous.contains(comic.id))
        .toList();
    if (inner > items.length) throw const SourceApiException('热门目录游标已失效');
    final end = (inner + limit).clamp(0, items.length);
    final next = end < items.length
        ? '$offset:$end'
        : batch.items.length == 50 &&
              offset + batch.items.length < (batch.total ?? 0)
        ? '${offset + 50}:0'
        : null;
    return SourceCatalogPage(items.sublist(inner, end), next);
  }

  Future<_CopySearchBatch> _searchServerPage(String query, int offset) {
    final key = '$query\u0000$offset';
    final existing = _searchPages[key];
    if (existing != null) return existing;
    final loading = _loadSearchServerPage(query, offset);
    _searchPages[key] = loading;
    loading.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {
        if (identical(_searchPages[key], loading)) _searchPages.remove(key);
      },
    );
    return loading;
  }

  Future<_CopySearchBatch> _loadSearchServerPage(
    String query,
    int offset,
  ) async {
    Map<String, dynamic> result;
    try {
      result = await _hotSearch(query, offset);
    } on Exception catch (hotError, hotTrace) {
      final uri = _url('api/kb/web/searchcl/comics').replace(
        queryParameters: {
          'offset': '$offset',
          'platform': '2',
          'limit': '12',
          'q': query,
          'q_type': '',
        },
      );
      try {
        final raw = await getJson(uri, persistMetadata: true);
        if (raw['code'] != 200 || raw['results'] is! Map<String, dynamic>) {
          throw SourceApiException('网页搜索业务错误 ${raw['code']}');
        }
        result = raw['results'] as Map<String, dynamic>;
      } on Exception {
        Error.throwWithStackTrace(hotError, hotTrace);
      }
    }
    _validateSearchResult(result, offset);
    final seen = <String>{};
    final items = <Comic>[];
    for (final entry in result['list'] as List) {
      final comic = _comicFromRaw(entry);
      if (!seen.add(comic.id)) throw const SourceApiException('网页搜索作品重复');
      items.add(comic);
    }
    return _CopySearchBatch(items, result['total'] as int);
  }

  Future<Map<String, dynamic>> _hotSearch(String query, int offset) {
    final result = Completer<Map<String, dynamic>>();
    var remaining = _hotHosts.length;
    Exception? lastError;
    Future<void> attempt(String host) async {
      try {
        final body = await _hotJson(
          Uri.https(host, '/api/v3/search/comic', {
            'platform': '3',
            'q': query,
            'limit': '12',
            'offset': '$offset',
            'free_type': '1',
          }),
        );
        _validateSearchResult(body, offset);
        if (!result.isCompleted) result.complete(body);
      } on Exception catch (error) {
        lastError = error;
      } finally {
        remaining--;
        if (remaining == 0 && !result.isCompleted) {
          result.completeError(
            lastError ?? const SourceApiException('所有搜索节点均不可用'),
          );
        }
      }
    }

    for (final host in _hotHosts) {
      unawaited(attempt(host));
    }
    return result.future;
  }

  static void _validateSearchResult(Map<String, dynamic> result, int offset) {
    final list = result['list'];
    final total = result['total'];
    if (list is! List ||
        total is! int ||
        total < 0 ||
        result['offset'] != offset ||
        list.length > 12 ||
        offset + list.length > total ||
        (offset < total && list.isEmpty) ||
        (offset + list.length < total && list.length != 12)) {
      throw const SourceApiException('网页搜索结果结构无效');
    }
  }

  Future<SourceCatalogPage> searchPage(
    String query, {
    String? cursor,
    int limit = 10,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty || trimmed.length > 100) {
      throw const FormatException('搜索词需为 1 至 100 字');
    }
    if (limit < 1 || limit > 10) throw RangeError.range(limit, 1, 10);
    final (offset, inner) = _searchCursor(cursor);
    final batch = await _searchServerPage(trimmed, offset);
    if (inner > batch.items.length) throw const SourceApiException('网页搜索游标已失效');
    final end = (inner + limit).clamp(0, batch.items.length);
    final next = end < batch.items.length
        ? '$offset:$end'
        : offset + 12 < batch.total && batch.items.length == 12
        ? '${offset + 12}:0'
        : null;
    return SourceCatalogPage(batch.items.sublist(inner, end), next);
  }

  static (int, int) _searchCursor(String? cursor) {
    if (cursor == null) return (0, 0);
    final match = RegExp(r'^(0|[1-9]\d{0,6}):(0|[1-9]\d?)$').firstMatch(cursor);
    if (match == null) throw const FormatException('网页搜索游标无效');
    final offset = int.parse(match.group(1)!);
    final inner = int.parse(match.group(2)!);
    if (offset % 12 != 0 || inner >= 12) {
      throw const FormatException('网页搜索游标无效');
    }
    return (offset, inner);
  }

  @override
  Future<Comic> detail(Comic comic) async {
    if (comic.sourceId != id) throw const FormatException('作品来源不匹配');
    final slug = _slug(comic.id);
    final uri = _url('comic/$slug');
    try {
      final web = await _webDetail(slug, uri);
      try {
        final hot = await _hotDetail(slug);
        return Comic.withCoverHeaders(
          id: web.id,
          title: web.title,
          sourceId: id,
          cover: web.cover,
          coverHeaders: web.coverHeaders,
          tags: hot.tags,
          synopsis: web.synopsis.isNotEmpty ? web.synopsis : hot.synopsis,
        );
      } on Exception {
        return web;
      }
    } on Exception {
      return _hotDetail(slug);
    }
  }

  Future<Comic> _webDetail(String slug, Uri uri) async {
    final document = html_parser.parse(await _getHtml(uri));
    final title = document.querySelector('h6[title]')?.attributes['title'];
    final cover = document
        .querySelector('img[data-src]')
        ?.attributes['data-src'];
    if (title == null || title.trim().isEmpty || cover == null) {
      throw const SourceApiException('网页详情缺少标题或封面');
    }
    _imageUrl(cover);
    return Comic.withCoverHeaders(
      id: slug,
      title: title.trim(),
      sourceId: id,
      cover: cover,
      coverHeaders: {'Referer': uri.toString()},
      synopsis: document.querySelector('p.intro')?.text.trim() ?? '',
    );
  }

  Future<Comic> _hotDetail(String slug) async {
    Exception? lastError;
    for (final host in _hotHosts) {
      try {
        final result = await _hotJson(
          Uri.https(host, '/api/v3/comic2/$slug', {'platform': '3'}),
        );
        final raw = result['comic'];
        if (raw is! Map<String, dynamic> || raw['path_word'] != slug) {
          throw const SourceApiException('章节节点详情作品 ID 不匹配');
        }
        return _comicFromRaw(raw);
      } on Exception catch (error) {
        lastError = error;
      }
    }
    throw lastError ?? const SourceApiException('所有详情节点均不可用');
  }

  @override
  Future<List<Chapter>> chapters(Comic comic) async {
    if (comic.sourceId != id) throw const FormatException('作品来源不匹配');
    final slug = _slug(comic.id);
    final cacheKey = 'copy-chapters:$slug';
    Exception? lastError;
    // Each host's ciphertext must use the key from that same host's detail.
    for (final host in ['www.copy20.com', 'www.copy5000.com']) {
      try {
        final detailHtml = await _getHtml(Uri.https(host, '/comic/$slug'));
        final key = RegExp("var ccz = '([^']+)'")
            .firstMatch(detailHtml)
            ?.group(1);
        if (key == null || utf8.encode(key).length != 16) {
          throw const SourceApiException('网页详情缺少章节解码密钥');
        }
        final raw = await getJson(
          Uri.https(host, '/comicdetail/$slug/chapters'),
        );
        final code = raw['code'];
        if (code != 200) {
          throw _CopyBusinessException(code);
        }
        final encoded = raw['results'];
        if (encoded is! String || encoded.length < 48) {
          throw const SourceApiException('网页章节目录加密数据无效');
        }
        final decoded = _decodeJson(
          key: key,
          iv: encoded.substring(0, 16),
          encrypted: encoded.substring(16),
          encoding: _CipherEncoding.hex,
        );
        if (decoded is! Map<String, dynamic>) {
          throw const SourceApiException('网页章节目录解码结构无效');
        }
        final chapters = _chaptersFromDecoded(decoded);
        if (chapters.isEmpty) {
          lastError = const SourceApiException('网页章节目录返回空组，无法确认完整章序');
          continue;
        }
        await _saveChapters(cacheKey, chapters);
        return chapters;
      } on Exception catch (error) {
        if (error is _CopyBusinessException) rethrow;
        lastError = error;
      }
    }
    try {
      final chapters = await _hotChapters(slug);
      await _saveChapters(cacheKey, chapters);
      return chapters;
    } on Exception catch (error) {
      if (error is _CopyBusinessException) rethrow;
      lastError = error;
    }
    try {
      final saved = await database?.readSourceMetadata(id, cacheKey);
      if (saved != null && saved['chapters'] is List) {
        final cached = _chaptersFromEntries(saved['chapters'] as List);
        if (cached.isNotEmpty) return cached;
      }
    } on Exception {
      // Retain the network error when the local metadata store also fails.
    }
    throw lastError;
  }

  Future<void> _saveChapters(String key, List<Chapter> chapters) async {
    if (database == null || chapters.isEmpty) return;
    try {
      await database!.writeSourceMetadata(
        id,
        key,
        {
          'chapters': [
            for (final chapter in chapters)
              {'id': chapter.id, 'title': chapter.title},
          ],
        },
        expiresAt: DateTime.now()
            .add(const Duration(days: 7))
            .millisecondsSinceEpoch,
      );
    } on Exception {
      // A transient database error must not hide valid online chapters.
    }
  }

  Future<List<Chapter>> _hotChapters(String slug) async {
    Exception? lastError;
    for (final host in _hotHosts) {
      try {
        final detail = await _hotJson(
          Uri.https(host, '/api/v3/comic2/$slug', {'platform': '3'}),
        );
        final comic = detail['comic'];
        final groups = detail['groups'];
        if (comic is! Map<String, dynamic> ||
            comic['path_word'] != slug ||
            groups is! Map<String, dynamic>) {
          throw const SourceApiException('章节节点详情作品 ID 或分组无效');
        }
        if (groups.isEmpty) {
          throw const SourceApiException('章节节点返回空组，无法确认完整章序');
        }
        final chapters = <Chapter>[];
        final ids = <String>{};
        for (final group in groups.entries) {
          final groupSlug = _slug(group.key);
          final groupData = group.value;
          if (groupData is! Map<String, dynamic> ||
              groupData['path_word'] != groupSlug ||
              groupData['count'] is! int ||
              (groupData['count'] as int) <= 0 ||
              (groupData['count'] as int) > 1000) {
            throw const SourceApiException('章节节点详情分组数量无效');
          }
          final count = groupData['count'] as int;
          var offset = 0;
          while (offset < count) {
            final result = await _hotJson(
              Uri.https(host, '/api/v3/comic/$slug/group/$groupSlug/chapters', {
                'limit': '100',
                'offset': '$offset',
              }),
            );
            final entries = result['list'];
            if (result['total'] != count ||
                result['offset'] != offset ||
                entries is! List ||
                entries.isEmpty ||
                entries.length > 100 ||
                offset + entries.length > count) {
              throw const SourceApiException('章节节点总数或分页无效');
            }
            for (var index = 0; index < entries.length; index++) {
              final entry = entries[index];
              if (entry is! Map<String, dynamic> ||
                  entry['comic_path_word'] != slug ||
                  entry['group_path_word'] != groupSlug ||
                  entry['index'] != offset + index ||
                  entry['uuid'] is! String ||
                  entry['name'] is! String) {
                throw const SourceApiException('章节节点条目 ID 或顺序无效');
              }
              final chapterId = _slug(entry['uuid'] as String);
              final title = (entry['name'] as String).trim();
              if (title.isEmpty || !ids.add(chapterId)) {
                throw const SourceApiException('章节节点标题或 ID 重复');
              }
              chapters.add(
                Chapter(
                  id: chapterId,
                  title: title,
                  number: chapters.length + 1,
                ),
              );
            }
            offset += entries.length;
          }
        }
        if (chapters.isEmpty) {
          throw const SourceApiException('章节节点返回空组，无法确认完整章序');
        }
        return chapters;
      } on Exception catch (error) {
        if (error is _CopyBusinessException) rethrow;
        lastError = error;
      }
    }
    throw lastError ?? const SourceApiException('所有章节节点均不可用');
  }

  static List<Chapter> _chaptersFromDecoded(Map<String, dynamic> decoded) {
    final groups = decoded['groups'];
    if (groups is! Map<String, dynamic>) {
      throw const SourceApiException('网页章节目录缺少分组');
    }
    final chapters = <Chapter>[];
    final seen = <String>{};
    for (final group in groups.values) {
      if (group is! Map<String, dynamic>) {
        throw const SourceApiException('网页章节分组结构无效');
      }
      final entries = group['chapters'];
      final count = group['count'];
      if (entries is! List || count is! int || count != entries.length) {
        throw const SourceApiException('网页章节分组数量不一致');
      }
      for (final entry in entries) {
        if (entry is! Map<String, dynamic>) {
          throw const SourceApiException('网页章节记录无效');
        }
        final chapterId = entry['id'];
        final title = entry['name'];
        if (chapterId is! String ||
            !_slugPattern.hasMatch(chapterId) ||
            title is! String ||
            title.trim().isEmpty ||
            !seen.add(chapterId)) {
          throw const SourceApiException('网页章节 ID 或标题无效');
        }
        chapters.add(
          Chapter(
            id: chapterId,
            title: title.trim(),
            number: chapters.length + 1,
          ),
        );
        if (chapters.length > 1000) {
          throw const SourceApiException('网页章节目录超过上限');
        }
      }
    }
    return chapters;
  }

  static List<Chapter> _chaptersFromEntries(List entries) {
    if (entries.isEmpty || entries.length > 1000) {
      throw const SourceApiException('缓存章节目录数量无效');
    }
    return _chaptersFromDecoded({
      'groups': {
        'cached': {
          'count': entries.length,
          'chapters': [
            for (final entry in entries)
              if (entry is Map<String, dynamic>)
                {'id': entry['id'], 'name': entry['title']},
          ],
        },
      },
    });
  }

  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) async {
    if (comic.sourceId != id) throw const FormatException('作品来源不匹配');
    final slug = _slug(comic.id);
    final chapterId = _slug(chapter.id);
    try {
      return await _webPages(slug, chapterId);
    } on Exception {
      return _hotPages(slug, chapterId);
    }
  }

  Future<List<ComicPage>> _webPages(String slug, String chapterId) async {
    final uri = _url('comic/$slug/chapter/$chapterId');
    final html = await _getHtml(uri);
    final key = RegExp("var cct = '([^']+)'").firstMatch(html)?.group(1);
    final encoded = RegExp("var contentKey = '([^']+)'")
        .firstMatch(html)
        ?.group(1);
    if (key == null ||
        utf8.encode(key).length != 16 ||
        encoded == null ||
        encoded.length < 17) {
      throw const SourceApiException('网页阅读页缺少图片解码密钥');
    }
    final rawPages = _decodeJson(
      key: key,
      iv: encoded.substring(0, 16),
      encrypted: encoded.substring(16),
      encoding: _CipherEncoding.base64,
    );
    if (rawPages is! List || rawPages.isEmpty || rawPages.length > 5000) {
      throw const SourceApiException('网页阅读页图片列表无效');
    }
    final pages = <ComicPage>[];
    final seen = <String>{};
    for (final raw in rawPages) {
      if (raw is! Map<String, dynamic> || raw['url'] is! String) {
        throw const SourceApiException('网页阅读页图片记录无效');
      }
      final imageUrl = raw['url'] as String;
      if (!seen.add(imageUrl)) {
        throw const SourceApiException('网页阅读页图片地址重复');
      }
      pages.add(pageWithReferer(uri.toString(), imageUrl));
    }
    return pages;
  }

  Future<List<ComicPage>> _hotPages(String slug, String chapterId) async {
    Exception? lastError;
    for (final host in _hotHosts) {
      try {
        final result = await _hotJson(
          Uri.https(host, '/api/v3/comic/$slug/chapter/$chapterId', {
            'platform': '3',
          }),
        );
        final comic = result['comic'];
        final chapter = result['chapter'];
        if (comic is! Map<String, dynamic> ||
            comic['path_word'] != slug ||
            chapter is! Map<String, dynamic> ||
            chapter['uuid'] != chapterId ||
            chapter['size'] is! int ||
            chapter['contents'] is! List) {
          throw const SourceApiException('章节节点页图 ID 或结构无效');
        }
        final contents = chapter['contents'] as List;
        if (contents.isEmpty ||
            contents.length > 5000 ||
            chapter['size'] != contents.length) {
          throw const SourceApiException('章节节点页数与图片列表不一致');
        }
        final urls = <String>{};
        final pages = <ComicPage>[];
        for (final item in contents) {
          if (item is! Map<String, dynamic> || item['url'] is! String) {
            throw const SourceApiException('章节节点页图记录无效');
          }
          final url = item['url'] as String;
          _imageUrl(url);
          if (!urls.add(url)) {
            throw const SourceApiException('章节节点页图 URL 重复');
          }
          pages.add(ComicPage(url));
        }
        return pages;
      } on Exception catch (error) {
        if (error is _CopyBusinessException) rethrow;
        lastError = error;
      }
    }
    throw lastError ?? const SourceApiException('所有页图节点均不可用');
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

  static ComicPage pageWithReferer(String chapterUrl, String imageUrl) {
    final chapter = Uri.tryParse(chapterUrl);
    if (chapter == null ||
        chapter.scheme != 'https' ||
        chapter.host != 'www.copy20.com' ||
        !RegExp(r'^/comic/[a-zA-Z0-9_-]+/chapter/[a-zA-Z0-9-]+$')
            .hasMatch(chapter.path)) {
      throw const FormatException('网页章节 Referer 无效');
    }
    _imageUrl(imageUrl);
    return ComicPage.withHeaders(imageUrl, {'Referer': chapterUrl});
  }

  static Object _decodeJson({
    required String key,
    required String iv,
    required String encrypted,
    required _CipherEncoding encoding,
  }) {
    final keyBytes = Uint8List.fromList(utf8.encode(key));
    final ivBytes = Uint8List.fromList(utf8.encode(iv));
    if (keyBytes.length != 16 || ivBytes.length != 16) {
      throw const SourceApiException('网页解码参数无效');
    }
    final candidates = <Uint8List>[];
    try {
      if (encoding == _CipherEncoding.hex) {
        candidates.add(_hexBytes(encrypted));
      } else {
        candidates.add(Uint8List.fromList(base64.decode(encrypted)));
        // One observed reader variant wraps the ciphertext as base64 of hex.
        try {
          candidates.add(
            Uint8List.fromList(
              base64.decode(
                candidates.first
                    .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
                    .join(),
              ),
            ),
          );
        } on FormatException {
          // The primary encoding is still usable.
        }
        if (RegExp(r'^[0-9a-fA-F]+$').hasMatch(encrypted)) {
          candidates.add(_hexBytes(encrypted));
        }
      }
      for (final bytes in candidates) {
        if (bytes.isEmpty || bytes.length % 16 != 0) continue;
        try {
          final cipher = CBCBlockCipher(AESEngine())
            ..init(false, ParametersWithIV(KeyParameter(keyBytes), ivBytes));
          final output = Uint8List(bytes.length);
          for (var offset = 0; offset < bytes.length; offset += 16) {
            cipher.processBlock(bytes, offset, output, offset);
          }
          final padding = output.last;
          if (padding < 1 ||
              padding > 16 ||
              output
                  .skip(output.length - padding)
                  .any((byte) => byte != padding)) {
            continue;
          }
          return jsonDecode(
            utf8.decode(output.sublist(0, output.length - padding)),
          );
        } on Object {
          // Try only the documented static encodings; no remote code runs.
        }
      }
    } on FormatException {
      throw const SourceApiException('网页加密数据编码无效');
    }
    throw const SourceApiException('网页加密数据无法解码');
  }

  static Uint8List _hexBytes(String value) {
    if (value.length.isOdd || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(value)) {
      throw const FormatException('十六进制密文无效');
    }
    return Uint8List.fromList([
      for (var index = 0; index < value.length; index += 2)
        int.parse(value.substring(index, index + 2), radix: 16),
    ]);
  }
}

enum _CipherEncoding { hex, base64 }

class _CopyBusinessException extends SourceApiException {
  _CopyBusinessException(Object? code) : super('网页章节目录业务错误 $code');
}

class _CopyCatalogBatch {
  const _CopyCatalogBatch(this.items, {this.total});
  final List<Comic> items;
  final int? total;
}

class _CopySearchBatch {
  const _CopySearchBatch(this.items, this.total);
  final List<Comic> items;
  final int total;
}

/// Parses only the literal subset used by the HTML catalog attribute.
/// It never executes Python or JavaScript expressions.
class _PythonLiteralParser {
  _PythonLiteralParser(this.input);
  final String input;
  int index = 0;

  Object? parse() {
    final value = _value(0);
    _space();
    if (index != input.length) throw const FormatException('目录字面量有尾部内容');
    return value;
  }

  void _space() {
    while (index < input.length && input[index].trim().isEmpty) {
      index++;
    }
  }

  bool _take(String token) {
    _space();
    if (!input.startsWith(token, index)) return false;
    index += token.length;
    return true;
  }

  void _expect(String token) {
    if (!_take(token)) throw const FormatException('目录字面量格式无效');
  }

  Object? _value(int depth) {
    if (depth > 16) throw const FormatException('目录字面量嵌套过深');
    _space();
    if (index >= input.length) throw const FormatException('目录字面量提前结束');
    if (input[index] == '[') {
      index++;
      final items = <Object?>[];
      if (_take(']')) return items;
      do {
        items.add(_value(depth + 1));
      } while (_take(','));
      _expect(']');
      return items;
    }
    if (input[index] == '{') {
      index++;
      final values = <String, Object?>{};
      if (_take('}')) return values;
      do {
        final key = _value(depth + 1);
        if (key is! String) throw const FormatException('目录键不是字符串');
        _expect(':');
        values[key] = _value(depth + 1);
      } while (_take(','));
      _expect('}');
      return values;
    }
    if (input[index] == "'" || input[index] == '"') return _string();
    for (final (word, value) in <(String, Object?)>[
      ('True', true),
      ('False', false),
      ('None', null),
    ]) {
      if (_take(word)) return value;
    }
    final match = RegExp(r'^-?\d+').firstMatch(input.substring(index));
    if (match != null) {
      index += match.group(0)!.length;
      return int.parse(match.group(0)!);
    }
    throw const FormatException('目录字面量含不支持的表达式');
  }

  String _string() {
    final quote = input[index++];
    final output = StringBuffer();
    while (index < input.length) {
      final char = input[index++];
      if (char == quote) return output.toString();
      if (char != r'\') {
        output.write(char);
        continue;
      }
      if (index >= input.length) throw const FormatException('目录字符串转义不完整');
      final escape = input[index++];
      switch (escape) {
        case 'n':
          output.write('\n');
        case 'r':
          output.write('\r');
        case 't':
          output.write('\t');
        case 'b':
          output.write('\b');
        case 'f':
          output.write('\f');
        case 'v':
          output.write('\v');
        case 'x':
        case 'u':
        case 'U':
          final count = escape == 'x'
              ? 2
              : escape == 'u'
              ? 4
              : 8;
          if (index + count > input.length) {
            throw const FormatException('目录 Unicode 转义不完整');
          }
          final hex = input.substring(index, index + count);
          final code = int.tryParse(hex, radix: 16);
          if (code == null || code > 0x10ffff) {
            throw const FormatException('目录 Unicode 转义无效');
          }
          output.write(String.fromCharCode(code));
          index += count;
        default:
          output.write(escape);
      }
    }
    throw const FormatException('目录字符串未结束');
  }
}
