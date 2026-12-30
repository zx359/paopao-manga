import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:paopao_manga/manga.dart';

/// Page count is known, but this page's short-lived image URL has not yet been
/// requested. Reader must call refreshPage before passing it to any cache.
class DeferredDm5Page extends ComicPage {
  const DeferredDm5Page(this.chapterId, this.pageIndex)
    : super('dm5-deferred:$chapterId:$pageIndex');

  final String chapterId;
  final int pageIndex;
}

/// Reads the site's weekly charts and refreshes each signed reading page.
class Dm5Prototype implements RefreshablePageSource {
  Dm5Prototype({
    http.Client? client,
    this.sourceId = 'dm5-prototype',
    this.chartType = 2,
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null {
    if (chartType != 1 && chartType != 2) {
      throw ArgumentError.value(chartType, 'chartType');
    }
  }

  final http.Client _client;
  final bool _ownsClient;
  final String sourceId;
  final int chartType;
  final _slugByComic = <String, String>{};
  static const _site = 'www.dm5.com';
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120.0 Safari/537.36';

  @override
  String get id => sourceId;
  @override
  String get name => chartType == 1 ? '动漫屋国漫周榜' : '动漫屋日漫周榜';

  Uri _uri(String path) => Uri.parse('https://$_site$path');

  Future<String> _getText(Uri uri, {Uri? referer}) async {
    final response = await _client
        .get(
          uri,
          headers: {
            'User-Agent': _ua,
            if (referer != null) 'Referer': referer.toString(),
          },
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200 ||
        response.bodyBytes.length > 2 * 1024 * 1024) {
      throw FormatException('DM5 网页 HTTP ${response.statusCode} 或内容过大');
    }
    return utf8.decode(response.bodyBytes, allowMalformed: false);
  }

  @override
  Future<List<Comic>> comics() async {
    final doc = html_parser.parse(
      await _getText(_uri('/manhua-rank/?t=$chartType')),
    );
    final result = <Comic>[];
    final seen = <String>{};
    final ranking = doc.querySelector('ul.mh-list.top-cat');
    if (ranking == null) throw const FormatException('周榜列表缺失');
    for (final item in ranking.querySelectorAll('.mh-item.horizontal')) {
      final link = item.querySelector('h2.title a[href^="/manhua-"]');
      final href = link?.attributes['href'];
      final title = link?.text.trim();
      final style = item.querySelector('.mh-cover')?.attributes['style'] ?? '';
      final cover = RegExp(r'url\((https://[^)]+)\)')
          .firstMatch(style)
          ?.group(1);
      if (href == null ||
          title == null ||
          title.isEmpty ||
          !RegExp(r'^/manhua-[a-z0-9-]+/?$').hasMatch(href)) {
        continue;
      }
      final comicId = RegExp(r'/\d+/(\d+)/').firstMatch(cover ?? '')?.group(1);
      if (comicId == null || !seen.add(comicId)) continue;
      _slugByComic[comicId] = href;
      result.add(Comic(id: comicId, title: title, sourceId: id, cover: cover));
      if (result.length == 100) break;
    }
    if (result.isEmpty) throw const FormatException('周榜未找到有效作品');
    return List.unmodifiable(result);
  }

  /// The regional catalog is separate from the weekly chart. The Japanese
  /// chart's wider directory is the site's labelled 日韩 category.
  Future<({List<Comic> items, bool hasNext})> directoryPage(int page) async {
    if (page < 1 || page > 1000) throw RangeError.range(page, 1, 1000);
    final slug = chartType == 1 ? 'manhua-china' : 'manhua-jpkr';
    final path = page == 1 ? '/$slug/' : '/$slug-p$page/';
    final doc = html_parser.parse(await _getText(_uri(path)));
    final list = doc.querySelector('ul.mh-list.col7');
    if (list == null) throw const FormatException('作品目录列表缺失');
    final items = <Comic>[];
    final seen = <String>{};
    for (final card in list.querySelectorAll('.mh-item.mh-card-wrap')) {
      final link = card.querySelector('h2.title a[href^="/manhua-"]');
      final href = link?.attributes['href'];
      final title = link?.text.trim();
      final style = card.querySelector('.mh-cover')?.attributes['style'] ?? '';
      final cover = RegExp(r'url\((https://[^)]+)\)')
          .firstMatch(style)
          ?.group(1);
      if (href == null ||
          title == null ||
          title.isEmpty ||
          !RegExp(r'^/manhua-[a-z0-9-]+/?$').hasMatch(href)) {
        continue;
      }
      final comicId = RegExp(r'/\d+/(\d+)/').firstMatch(cover ?? '')?.group(1);
      if (comicId == null || !seen.add(comicId)) continue;
      _slugByComic[comicId] = href;
      items.add(Comic(id: comicId, title: title, sourceId: id, cover: cover));
    }
    if (items.isEmpty) throw const FormatException('作品目录未找到有效卡片');
    final next = '/$slug-p${page + 1}/';
    final hasNext =
        doc.querySelector('.page-pagination a[href="$next"]') != null;
    return (items: List<Comic>.unmodifiable(items), hasNext: hasNext);
  }

  @override
  Future<List<Chapter>> chapters(Comic comic) async {
    if (comic.sourceId != id) throw const FormatException('作品来源不匹配');
    final slug = _slugByComic[comic.id];
    if (slug == null) throw const FormatException('作品未由榜单验证');
    final html = await _getText(_uri(slug));
    final declared = RegExp(r'DM5_COMIC_MID\s*=\s*(\d+)')
        .firstMatch(html)
        ?.group(1);
    if (declared != comic.id) throw const FormatException('详情作品 ID 不匹配');
    final doc = html_parser.parse(html);
    final start = doc.querySelector('a.chapter-item[href^="/m"]');
    final href = start?.attributes['href'];
    final chapterId = RegExp(r'^/m(\d+)/$').firstMatch(href ?? '')?.group(1);
    if (chapterId == null) throw const FormatException('详情无可验证起读章');
    final groups = <List<({String id, String title})>>[];
    for (final group in doc.querySelectorAll(
      '#chapterlistload ul.detail-list-select',
    )) {
      final extracted = <({String id, String title})>[];
      final groupIds = <String>{};
      for (final link in group.querySelectorAll('li a[href^="/m"]')) {
        final value = link.attributes['href'];
        final id = RegExp(r'^/m(\d+)/$').firstMatch(value ?? '')?.group(1);
        final title = link.text.replaceAll(RegExp(r'\s+'), ' ').trim();
        if (id != null && title.isNotEmpty && groupIds.add(id)) {
          extracted.add((id: id, title: title));
        }
      }
      if (extracted.isNotEmpty) groups.add(extracted);
    }
    if (groups.isEmpty) {
      return [
        Chapter(
          id: chapterId,
          title: start?.attributes['title'] ?? '起读章',
          number: 1,
        ),
      ];
    }
    final primaryIndex = groups.indexWhere(
      (group) => group.any((item) => item.id == chapterId),
    );
    if (primaryIndex < 0) {
      throw const FormatException('作品章节目录缺少起读章');
    }
    final result = <Chapter>[];
    final seen = <String>{};
    for (final index in [
      primaryIndex,
      for (var i = 0; i < groups.length; i++)
        if (i != primaryIndex) i,
    ]) {
      final group = groups[index];
      final startAtFront = group.first.id == chapterId;
      final ordered = startAtFront ? group : group.reversed;
      for (final item in ordered) {
        if (!seen.add(item.id)) continue;
        result.add(
          Chapter(id: item.id, title: item.title, number: result.length + 1),
        );
      }
    }
    return List.unmodifiable(result);
  }

  Future<_PageContext> _context(
    Comic comic,
    Chapter chapter,
    int pageIndex,
  ) async {
    if (comic.sourceId != id ||
        pageIndex < 0 ||
        !RegExp(r'^\d+$').hasMatch(comic.id) ||
        !RegExp(r'^\d+$').hasMatch(chapter.id)) {
      throw const FormatException('DM5 作品或页序无效');
    }
    final pageNumber = pageIndex + 1;
    final path = pageNumber == 1
        ? '/m${chapter.id}/'
        : '/m${chapter.id}-p$pageNumber/';
    final pageUri = _uri(path);
    final html = await _getText(pageUri);
    String read(String key) =>
        RegExp('$key\\s*=\\s*["\\\']?([^;"\\\']+)')
            .firstMatch(html)
            ?.group(1)
            ?.trim() ??
        '';
    final mid = read('DM5_MID');
    final cid = read('DM5_CID');
    final count = int.tryParse(read('DM5_IMAGE_COUNT'));
    final sign = read('DM5_VIEWSIGN');
    final dt = read('DM5_VIEWSIGN_DT');
    if (mid != comic.id ||
        cid != chapter.id ||
        count == null ||
        count < 1 ||
        count > 500 ||
        pageNumber > count ||
        sign.isEmpty ||
        dt.isEmpty) {
      throw const FormatException('DM5 阅读页身份、页数或签名无效');
    }
    return _PageContext(pageUri, count, sign, dt);
  }

  Future<ComicPage> _page(
    Comic comic,
    Chapter chapter,
    int pageIndex,
    _PageContext context,
  ) async {
    final pageNumber = pageIndex + 1;
    final query = {
      'cid': chapter.id,
      'page': '$pageNumber',
      'key': '',
      'language': '1',
      'gtk': '6',
      '_cid': chapter.id,
      '_mid': comic.id,
      '_dt': context.dateTime,
      '_sign': context.sign,
    };
    final endpoint = Uri.https(_site, '/m${chapter.id}/chapterfun.ashx', query);
    final source = await _getText(endpoint, referer: context.pageUri);
    final unpacked = unpackDm5PageScript(source);
    final prefix = RegExp(r'''var\s+pix\s*=\s*["']([^"']+)["']''')
        .firstMatch(unpacked)
        ?.group(1);
    final key = RegExp(r'''var\s+key\s*=\s*["']([^"']+)["']''')
        .firstMatch(unpacked)
        ?.group(1);
    final pathsLiteral = RegExp(r'''var\s+pvalue\s*=\s*\[([^\]]+)\]''')
        .firstMatch(unpacked)
        ?.group(1);
    if (prefix == null ||
        key == null ||
        pathsLiteral == null ||
        !RegExp(r'^[a-f0-9]{16,64}$').hasMatch(key)) {
      throw const FormatException('DM5 页图响应结构无效');
    }
    final base = Uri.tryParse(prefix);
    if (base == null ||
        base.scheme != 'https' ||
        !base.host.endsWith('.cdndm5.com') ||
        !base.path.endsWith('/${comic.id}/${chapter.id}')) {
      throw const FormatException('DM5 页图主机或章节路径无效');
    }
    final paths = RegExp(r'''["'](/\d+_[^"'/]+\.jpg)["']''')
        .allMatches(pathsLiteral)
        .map((match) => match.group(1)!)
        .toList();
    // Image filenames are opaque CDN identifiers. Some chapters expose the
    // current page first and its neighbour second; their numeric prefixes are
    // not the reader's 1-based page numbers.
    if (paths.isEmpty || paths.toSet().length != paths.length) {
      throw const FormatException('DM5 当前页图片缺失或重复');
    }
    final selected = paths.first;
    final image = Uri.parse('$prefix$selected')
        .replace(queryParameters: {'cid': chapter.id, 'key': key});
    return ComicPage.withHeaders(image.toString(), {
      'Referer': context.pageUri.toString(),
      'User-Agent': _ua,
    });
  }

  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) async {
    final first = await _context(comic, chapter, 0);
    if (first.count < 1 || first.count > 5000) {
      throw const FormatException('DM5 章节页数超出范围');
    }
    final firstPage = await _page(comic, chapter, 0, first);
    return List<ComicPage>.unmodifiable([
      firstPage,
      for (var index = 1; index < first.count; index++)
        DeferredDm5Page(chapter.id, index),
    ]);
  }

  @override
  Future<ComicPage> refreshPage(
    Comic comic,
    Chapter chapter,
    int pageIndex,
  ) async {
    final context = await _context(comic, chapter, pageIndex);
    return _page(comic, chapter, pageIndex, context);
  }

  Future<({int width, int height})> verifyImage(ComicPage page) async {
    final uri = Uri.tryParse(page.location);
    if (uri == null || uri.scheme != 'https') {
      throw const FormatException('页图地址无效');
    }
    final response = await _client
        .get(uri, headers: page.headers)
        .timeout(const Duration(seconds: 25));
    if (response.statusCode != 200 ||
        response.bodyBytes.isEmpty ||
        response.bodyBytes.length > 30 * 1024 * 1024 ||
        !(response.headers['content-type'] ?? '').toLowerCase().startsWith(
          'image/',
        )) {
      throw FormatException('页图 HTTP ${response.statusCode} 或响应无效');
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(
      Uint8List.fromList(response.bodyBytes),
    );
    ui.ImageDescriptor? descriptor;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final codec = await descriptor.instantiateCodec();
      try {
        final frame = await codec.getNextFrame();
        final size = (width: frame.image.width, height: frame.image.height);
        frame.image.dispose();
        return size;
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor?.dispose();
      buffer.dispose();
    }
  }

  void dispose() {
    if (_ownsClient) _client.close();
  }
}

class _PageContext {
  const _PageContext(this.pageUri, this.count, this.sign, this.dateTime);
  final Uri pageUri;
  final int count;
  final String sign;
  final String dateTime;
}

/// Decodes a narrowly recognized Dean Edwards packer envelope as text.
/// No remote JavaScript is evaluated or executed.
String unpackDm5PageScript(String source) {
  if (source.length > 100000) throw const FormatException('DM5 脚本过大');
  final match = RegExp(
    r"""\}\('((?:\\.|[^'\\])*)',(\d+),(\d+),'((?:\\.|[^'\\])*)'\.split\('\|'\)""",
    dotAll: true,
  ).firstMatch(source);
  if (match == null) throw const FormatException('DM5 未识别的页图脚本');
  String unescape(String value) => value
      .replaceAll("\\'", "'")
      .replaceAll('\\\\', '\\')
      .replaceAll('\\n', '\n')
      .replaceAll('\\r', '\r');
  final payload = unescape(match.group(1)!);
  final base = int.parse(match.group(2)!);
  final count = int.parse(match.group(3)!);
  final symbols = unescape(match.group(4)!).split('|');
  if (base < 2 ||
      base > 36 ||
      count < 1 ||
      count > 100 ||
      symbols.length < count) {
    throw const FormatException('DM5 脚本字典无效');
  }
  String token(int number) => number < base
      ? number.toRadixString(36)
      : '${token(number ~/ base)}${(number % base).toRadixString(36)}';
  final dictionary = <String, String>{
    for (var index = 0; index < count; index++)
      if (symbols[index].isNotEmpty) token(index): symbols[index],
  };
  return payload.replaceAllMapped(
    RegExp(r'\b[a-zA-Z0-9]+\b'),
    (match) => dictionary[match.group(0)] ?? match.group(0)!,
  );
}
