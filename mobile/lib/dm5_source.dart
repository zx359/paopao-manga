import 'app_database.dart';
import 'configured_sources.dart';
import 'dm5_protocol.dart';
import 'manga.dart';

/// Limited DM5 adapter; each work is checked before reporting readability.
class Dm5Source extends ConfiguredOnlineSource {
  Dm5Source(super.configuration, {super.client, super.database})
    : _protocol = Dm5Prototype(
        client: client,
        sourceId: configuration.id,
        chartType: configuration.type == ConfiguredSourceType.dm5Domestic
            ? 1
            : 2,
      ) {
    if ((configuration.type != ConfiguredSourceType.dm5 &&
            configuration.type != ConfiguredSourceType.dm5Domestic) ||
        configuration.baseUrl != 'https://www.dm5.com') {
      throw const FormatException('DM5 来源地址或类型不受支持');
    }
  }

  final Dm5Prototype _protocol;
  Future<List<Comic>>? _ranked;
  final _directoryPages = <int, Future<({List<Comic> items, bool hasNext})>>{};

  Future<({List<Comic> items, bool hasNext})> _directoryAt(int page) {
    final existing = _directoryPages[page];
    if (existing != null) return existing;
    final loading = _protocol.directoryPage(page);
    _directoryPages[page] = loading;
    loading.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {
        if (identical(_directoryPages[page], loading)) {
          _directoryPages.remove(page);
        }
      },
    );
    return loading;
  }

  Future<List<Comic>> _catalog() {
    final existing = _ranked;
    if (existing != null) return existing;
    final request = _protocol.comics();
    _ranked = request;
    return request.catchError((Object error, StackTrace trace) {
      if (identical(_ranked, request)) _ranked = null;
      Error.throwWithStackTrace(error, trace);
    });
  }

  @override
  Future<SourceCatalogPage> catalogPage({
    String? cursor,
    int limit = 10,
  }) async {
    if (limit < 1 || limit > 10) throw RangeError.range(limit, 1, 10);
    final match = cursor == null
        ? null
        : RegExp(r'^([1-9]\d{0,2}):(0|[1-9]\d{0,2})$').firstMatch(cursor);
    if (cursor != null && match == null) {
      throw const FormatException('DM5 目录游标无效');
    }
    final page = match == null ? 1 : int.parse(match.group(1)!);
    final offset = match == null ? 0 : int.parse(match.group(2)!);
    final batch = await _directoryAt(page);
    final previousIds = <String>{};
    for (var prior = 1; prior < page; prior++) {
      previousIds.addAll(
        (await _directoryAt(prior)).items.map((item) => item.id),
      );
    }
    final items = batch.items
        .where((item) => !previousIds.contains(item.id))
        .toList(growable: false);
    if (offset > items.length) {
      throw const FormatException('DM5 目录游标已失效');
    }
    final end = (offset + limit).clamp(0, items.length);
    return SourceCatalogPage(
      List.unmodifiable(items.sublist(offset, end)),
      end < items.length
          ? '$page:$end'
          : batch.hasNext
          ? '${page + 1}:0'
          : null,
    );
  }

  @override
  Future<List<Comic>> comics() async => (await catalogPage()).items;

  @override
  Future<SourceRankPage> rankPage({String? cursor, int limit = 10}) async {
    if (limit < 1 || limit > 10) throw RangeError.range(limit, 1, 10);
    final offset = cursor == null ? 0 : int.tryParse(cursor);
    if (offset == null ||
        offset < 0 ||
        offset > 50 ||
        (cursor != null && '$offset' != cursor)) {
      throw const FormatException('动漫屋榜单游标无效');
    }
    final all = await _catalog();
    final count = all.length < 50 ? all.length : 50;
    if (offset > count) throw const FormatException('动漫屋榜单游标已失效');
    final end = (offset + limit).clamp(0, count);
    return SourceRankPage(
      List.unmodifiable([
        for (var index = offset; index < end; index++)
          SourceRankedComic(all[index], index + 1, null),
      ]),
      end < count ? '$end' : null,
    );
  }

  @override
  Future<Comic> detail(Comic comic) async {
    await _protocol.chapters(comic);
    return comic;
  }

  @override
  Future<List<Chapter>> chapters(Comic comic) async {
    return _protocol.chapters(comic);
  }

  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) =>
      _protocol.pages(comic, chapter);

  @override
  Future<ComicPage> refreshPage(Comic comic, Chapter chapter, int pageIndex) =>
      _protocol.refreshPage(comic, chapter, pageIndex);

  @override
  Future<ComicReadability> comicReadability(Comic comic) async {
    try {
      final chapters = await _protocol.chapters(comic);
      if (chapters.isEmpty) return ComicReadability.unavailable;
      final first = await _protocol.refreshPage(comic, chapters.first, 0);
      await _protocol.verifyImage(first);
      return ComicReadability.readable;
    } on Exception {
      return ComicReadability.unknown;
    }
  }

  @override
  Future<List<Comic>> confirmedReadableComics(
    Iterable<Comic> candidates, {
    void Function(Comic comic, ComicReadability status)? onChecked,
  }) async {
    final unique = <Comic>[];
    final seen = <String>{};
    for (final comic in candidates) {
      if (comic.sourceId != id || !seen.add(comic.id)) continue;
      unique.add(comic);
      if (unique.length == 10) break;
    }
    final statuses = List<ComicReadability?>.filled(unique.length, null);
    var next = 0;
    var emitted = 0;
    Future<void> worker() async {
      while (next < unique.length) {
        final index = next++;
        ComicReadability status;
        try {
          status = await comicReadability(unique[index]).timeout(
            const Duration(seconds: 20),
            onTimeout: () => ComicReadability.unknown,
          );
        } on Exception {
          status = ComicReadability.unknown;
        }
        statuses[index] = status;
        // A later GET may finish first. Expose callbacks only after every
        // preceding item is settled, so UI cards keep their directory order.
        while (emitted < unique.length && statuses[emitted] != null) {
          onChecked?.call(unique[emitted], statuses[emitted]!);
          emitted++;
        }
      }
    }

    await Future.wait([
      for (var i = 0; i < 3 && i < unique.length; i++) worker(),
    ]);
    return List.unmodifiable([
      for (var i = 0; i < unique.length; i++)
        if (statuses[i] == ComicReadability.readable) unique[i],
    ]);
  }

  @override
  Future<SourceConnectionResult> fullReadabilityCheck() async {
    try {
      final catalog = await catalogPage();
      for (final comic in catalog.items) {
        if (await comicReadability(comic) == ComicReadability.readable) {
          return const SourceConnectionResult(
            true,
            '动漫屋周榜作品、章节与首张页图已读取并解码；其他作品和章节需逐项验证',
          );
        }
      }
      return const SourceConnectionResult(false, '榜单作品尚未找到可解码首图');
    } on Exception catch (error) {
      return SourceConnectionResult(false, 'DM5 连接检查失败：$error');
    }
  }

  /// This adapter has no verified server search endpoint.
  Future<SourceCatalogPage> searchPage(String query, {String? cursor}) async =>
      throw const SourceApiException('DM5 搜索接口尚未验证');

  @override
  void dispose() {
    _protocol.dispose();
    super.dispose();
  }
}
