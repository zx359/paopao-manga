import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

import 'app_database.dart';
import 'configured_sources.dart';
import 'manga.dart';

/// HTML adapter for the verified Guazi page structure. No image URL is bundled.
class GuaziSource extends ConfiguredOnlineSource {
  GuaziSource(super.configuration, {super.client, super.database}) {
    if (configuration.type != ConfiguredSourceType.guazi ||
        configuration.baseUrl != 'https://www.guazimanhua.com') {
      throw const FormatException('瓜子来源地址或类型不受支持');
    }
  }

  static final _comicPath = RegExp(r'^/comic\.php\?id=([1-9]\d*)$');
  static final _chapterPath = RegExp(r'^/chapter\.php\?id=([1-9]\d*)$');
  final _catalog = <String, Future<({List<Comic> items, bool more})>>{};
  Future<List<SourceRankedComic>>? _ranked;

  Uri _url(String path, [Map<String, String>? query]) =>
      Uri.https('www.guazimanhua.com', '/$path', query);

  Future<Document> _page(Uri uri) async {
    final response = await client.get(uri).timeout(const Duration(seconds: 12));
    if (response.statusCode != 200) {
      throw SourceApiException('瓜子页面 HTTP ${response.statusCode}');
    }
    if (response.bodyBytes.length > 3 * 1024 * 1024) {
      throw const SourceApiException('瓜子页面超过大小限制');
    }
    return html_parser.parse(utf8.decode(response.bodyBytes));
  }

  Map<String, dynamic> _jsonLd(Document page) {
    for (final node in page.querySelectorAll(
      'script[type="application/ld+json"]',
    )) {
      try {
        final value = jsonDecode(node.text);
        if (value is Map<String, dynamic>) return value;
      } on FormatException {
        continue;
      }
    }
    throw const SourceApiException('瓜子页面缺少结构化数据');
  }

  static String _idFrom(Object? url, RegExp pattern) {
    final uri = Uri.tryParse('$url');
    if (uri == null ||
        (uri.hasAuthority &&
            (uri.scheme != 'https' || uri.host != 'www.guazimanhua.com'))) {
      throw const SourceApiException('瓜子作品或章节地址无效');
    }
    final match = pattern.firstMatch(
      '${uri.path}${uri.hasQuery ? '?${uri.query}' : ''}',
    );
    if (match == null) throw const SourceApiException('瓜子作品或章节 ID 无效');
    return match.group(1)!;
  }

  ({int page, int offset}) _cursor(String? cursor) {
    if (cursor == null) return (page: 1, offset: 0);
    final match = RegExp(r'^([1-9]\d{0,4}):(0|[1-9]\d?)$').firstMatch(cursor);
    if (match == null) throw const FormatException('瓜子目录游标无效');
    final page = int.parse(match.group(1)!);
    final offset = int.parse(match.group(2)!);
    if (offset >= 36) throw const FormatException('瓜子目录游标无效');
    return (page: page, offset: offset);
  }

  Future<({List<Comic> items, bool more})> _catalogAt(
    int page,
    String keyword,
  ) {
    final key = '$keyword\u0000$page';
    final pending = _catalog[key];
    if (pending != null) return pending;
    final loading = _loadCatalog(page, keyword);
    _catalog[key] = loading;
    loading.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {
        if (identical(_catalog[key], loading)) _catalog.remove(key);
      },
    );
    return loading;
  }

  Future<({List<Comic> items, bool more})> _loadCatalog(
    int page,
    String keyword,
  ) async {
    final query = <String, String>{'page': '$page'};
    if (keyword.isNotEmpty) query['keyword'] = keyword;
    final document = await _page(_url('category.php', query));
    final raw = _jsonLd(document)['mainEntity'];
    if (raw is! Map ||
        raw['@type'] != 'ItemList' ||
        raw['itemListElement'] is! List) {
      throw const SourceApiException('瓜子目录结构无效');
    }
    final entries = raw['itemListElement'] as List;
    if (entries.length > 36) throw const SourceApiException('瓜子目录单页超限');
    final items = <Comic>[];
    final seen = <String>{};
    final covers = <String, String>{};
    for (final card in document.querySelectorAll('article.card')) {
      final href = card.querySelector('a.cover-wrap[href]')?.attributes['href'];
      final cover = card.querySelector('img.cover[src]')?.attributes['src'];
      if (href == null ||
          cover == null ||
          Uri.tryParse(cover)?.scheme != 'https') {
        continue;
      }
      try {
        covers[_idFrom(href, _comicPath)] = cover;
      } on SourceApiException {
        continue;
      }
    }
    for (final entry in entries) {
      if (entry is! Map) throw const SourceApiException('瓜子目录条目无效');
      final id = _idFrom(entry['url'], _comicPath);
      final title = entry['name'];
      if (title is! String || title.trim().isEmpty) {
        throw const SourceApiException('瓜子目录标题无效');
      }
      if (seen.add(id)) {
        items.add(
          Comic(
            id: id,
            title: title.trim(),
            sourceId: this.id,
            cover: covers[id],
          ),
        );
      }
    }
    final more = document.querySelectorAll('a[href]').any((link) {
      final href = link.attributes['href'];
      final uri = href == null ? null : Uri.tryParse(href);
      return uri?.path == '/category.php' &&
          uri?.queryParameters['page'] == '${page + 1}' &&
          (keyword.isEmpty || uri?.queryParameters['keyword'] == keyword);
    });
    return (items: List<Comic>.unmodifiable(items), more: more);
  }

  Future<SourceCatalogPage> _list(
    String keyword, {
    String? cursor,
    int limit = 10,
  }) async {
    if (limit < 1 || limit > 10) throw RangeError.range(limit, 1, 10);
    final at = _cursor(cursor);
    final batch = await _catalogAt(at.page, keyword);
    final previous = <String>{};
    for (var page = 1; page < at.page; page++) {
      previous.addAll(
        (await _catalogAt(page, keyword)).items.map((item) => item.id),
      );
    }
    final items = batch.items
        .where((item) => !previous.contains(item.id))
        .toList();
    if (at.offset > items.length) throw const SourceApiException('瓜子目录游标失效');
    final end = (at.offset + limit).clamp(0, items.length);
    return SourceCatalogPage(
      List.unmodifiable(items.sublist(at.offset, end)),
      end < items.length
          ? '${at.page}:$end'
          : batch.more
          ? '${at.page + 1}:0'
          : null,
    );
  }

  @override
  Future<SourceCatalogPage> catalogPage({String? cursor, int limit = 10}) =>
      _list('', cursor: cursor, limit: limit);

  Future<SourceCatalogPage> searchPage(
    String query, {
    String? cursor,
    int limit = 10,
  }) => _list(query.trim(), cursor: cursor, limit: limit);

  @override
  Future<List<Comic>> comics() async => (await catalogPage()).items;

  Future<List<SourceRankedComic>> _rankedCards() {
    final existing = _ranked;
    if (existing != null) return existing;
    final loading = _loadRankedCards();
    _ranked = loading;
    loading.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {
        if (identical(_ranked, loading)) _ranked = null;
      },
    );
    return loading;
  }

  Future<List<SourceRankedComic>> _loadRankedCards() async {
    final document = await _page(_url('top.php'));
    final raw = _jsonLd(document)['mainEntity'];
    if (raw is! Map ||
        raw['@type'] != 'ItemList' ||
        raw['itemListElement'] is! List) {
      throw const SourceApiException('瓜子榜单结构无效');
    }
    final entries = raw['itemListElement'] as List;
    if (entries.length != 10) {
      throw const SourceApiException('瓜子榜单条目数无效');
    }
    final cards = document.querySelectorAll(
      '.mobile-rank-grid .mobile-rank-card',
    );
    if (cards.length < 10 || cards.length > 50) {
      throw const SourceApiException('瓜子榜单卡片数无效');
    }
    final result = <SourceRankedComic>[];
    final seen = <String>{};
    for (final card in cards) {
      final href = card
          .querySelector('a.mobile-rank-cover[href]')
          ?.attributes['href'];
      final cover = card.querySelector('img[src]')?.attributes['src'];
      final label = card.querySelector('.mobile-rank-no')?.text.trim();
      final rank = int.tryParse(
        RegExp(r'^NO\.(\d+)$').firstMatch(label ?? '')?.group(1) ?? '',
      );
      if (href == null || rank == null || rank != result.length + 1) {
        throw const SourceApiException('瓜子榜单卡片名次无效');
      }
      final comicId = _idFrom(href, _comicPath);
      final title = card.querySelector('h2 a')?.text.trim();
      if (!seen.add(comicId) || title is! String || title.trim().isEmpty) {
        throw const SourceApiException('瓜子榜单作品无效或重复');
      }
      if (rank <= 10) {
        final entry = entries[rank - 1];
        if (entry is! Map ||
            entry['position'] != rank ||
            _idFrom(entry['url'], _comicPath) != comicId ||
            entry['name'] != title) {
          throw const SourceApiException('瓜子榜单卡片与结构化名次不一致');
        }
      }
      final tags =
          card.querySelector('p')?.text.trim().split(RegExp(r'\s*/\s*')) ??
          const <String>[];
      result.add(
        SourceRankedComic(
          Comic(
            id: comicId,
            title: title,
            sourceId: id,
            cover: cover != null && Uri.tryParse(cover)?.scheme == 'https'
                ? cover
                : null,
          ),
          rank,
          null,
          tags: List.unmodifiable(tags.where((tag) => tag.isNotEmpty)),
        ),
      );
    }
    return List.unmodifiable(result);
  }

  @override
  Future<SourceRankPage> rankPage({String? cursor, int limit = 10}) async {
    if (limit < 1 || limit > 10) throw RangeError.range(limit, 1, 10);
    final offset = cursor == null ? 0 : int.tryParse(cursor);
    if (offset == null ||
        offset < 0 ||
        offset > 50 ||
        (cursor != null && '$offset' != cursor)) {
      throw const FormatException('瓜子榜单游标无效');
    }
    final all = await _rankedCards();
    if (offset > all.length) throw const FormatException('瓜子榜单游标已失效');
    final end = (offset + limit).clamp(0, all.length);
    return SourceRankPage(
      List.unmodifiable(all.sublist(offset, end)),
      end < all.length ? '$end' : null,
    );
  }

  Uri _comicUri(Comic comic) {
    if (comic.sourceId != id ||
        int.tryParse(comic.id) == null ||
        int.parse(comic.id) <= 0) {
      throw const FormatException('瓜子作品 ID 无效');
    }
    return _url('comic.php', {'id': comic.id});
  }

  @override
  Future<Comic> detail(Comic comic) async {
    final document = await _page(_comicUri(comic));
    final raw = _jsonLd(document);
    final graph = raw['@graph'];
    if (graph is! List) throw const SourceApiException('瓜子详情结构无效');
    final story = graph
        .whereType<Map>()
        .where((entry) => entry['@type'] == 'ComicStory')
        .firstOrNull;
    if (story == null || story['name'] is! String) {
      throw const SourceApiException('瓜子详情缺少作品');
    }
    final title = (story['name'] as String).trim();
    if (title.isEmpty) throw const SourceApiException('瓜子详情标题为空');
    final cover = story['image'];
    final genres = story['genre'];
    return Comic(
      id: comic.id,
      title: title,
      sourceId: id,
      cover: cover is String && Uri.tryParse(cover)?.scheme == 'https'
          ? cover
          : null,
      synopsis: story['description'] is String
          ? (story['description'] as String).trim()
          : '',
      tags: List.unmodifiable([
        for (final name
            in genres is List
                ? genres
                : genres is String
                ? [genres]
                : const [])
          if (name is String && name.trim().isNotEmpty)
            ComicTag(name: name.trim()),
      ]),
    );
  }

  @override
  Future<List<Chapter>> chapters(Comic comic) async {
    final document = await _page(_comicUri(comic));
    final links = document.querySelectorAll('[data-chapter-list] a[href]');
    if (links.isEmpty) throw const SourceApiException('瓜子详情缺少完整章表');
    final seen = <String>{};
    final newestFirst = <Chapter>[];
    for (final link in links) {
      final href = link.attributes['href'];
      final uri = href == null ? null : Uri.tryParse(href);
      if (uri?.path != '/chapter.php') continue;
      final chapterId = _idFrom(href, _chapterPath);
      final title = link.text.trim();
      if (title.isNotEmpty && seen.add(chapterId)) {
        newestFirst.add(Chapter(id: chapterId, title: title, number: 0));
      }
    }
    if (newestFirst.isEmpty) throw const SourceApiException('瓜子详情无有效章节');
    final ordered = newestFirst.reversed.toList();
    return List.unmodifiable([
      for (var i = 0; i < ordered.length; i++)
        Chapter(id: ordered[i].id, title: ordered[i].title, number: i + 1),
    ]);
  }

  Uri _chapterUri(Chapter chapter) {
    if (int.tryParse(chapter.id) == null || int.parse(chapter.id) <= 0) {
      throw const FormatException('瓜子章节 ID 无效');
    }
    return _url('chapter.php', {'id': chapter.id});
  }

  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) async {
    _comicUri(comic);
    final uri = _chapterUri(chapter);
    final document = await _page(uri);
    final root = document.querySelector(
      '.comic-page-stream[data-reader-images]',
    );
    if (root == null) throw const SourceApiException('瓜子章节缺少正文');
    final images = root.querySelectorAll('img.reading-image[data-page][src]');
    if (images.isEmpty || images.length > 5000) {
      throw const SourceApiException('瓜子章节页数无效');
    }
    final result = <ComicPage>[];
    final seen = <String>{};
    for (var index = 0; index < images.length; index++) {
      final image = images[index];
      if (image.attributes['data-page'] != '${index + 1}') {
        throw const SourceApiException('瓜子章节页序不连续');
      }
      final location = image.attributes['src'];
      final imageUri = location == null ? null : Uri.tryParse(location);
      if (imageUri?.scheme != 'https' ||
          imageUri?.host.isEmpty != false ||
          !seen.add(location!)) {
        throw const SourceApiException('瓜子章节图片地址无效或重复');
      }
      result.add(ComicPage.withHeaders(location, {'Referer': uri.toString()}));
    }
    final graph = _jsonLd(document)['@graph'];
    final raw = graph is List
        ? graph
              .whereType<Map>()
              .where((entry) => entry['@type'] == 'ItemList')
              .firstOrNull
        : null;
    if (raw is! Map || raw['numberOfItems'] != result.length) {
      throw const SourceApiException('瓜子章节声明页数不匹配');
    }
    return List.unmodifiable(result);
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
