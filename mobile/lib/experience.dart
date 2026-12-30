import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/rendering.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'manga.dart';
import 'app_database.dart';
import 'configured_sources.dart';
import 'copy_manga_source.dart';
import 'dm5_source.dart';
import 'guazi_source.dart';
import 'mascot.dart';
import 'motion.dart';
import 'page_cache.dart';
import 'online_page_cache.dart';
import 'street_ui.dart';
import 'app_version.dart';
import 'cover_cache.dart';

Future<CoverDiskCache>? _sharedCoverCacheFuture;

Future<CoverDiskCache> _sharedCoverCache() =>
    _sharedCoverCacheFuture ??= getApplicationSupportDirectory().then(
      (support) =>
          CoverDiskCache(Directory(p.join(support.path, 'cover-cache'))),
    );

const _coverTextShadows = [
  Shadow(color: Color(0xd9000000), blurRadius: 8, offset: Offset(0, 2)),
];

typedef ReaderLauncher = Future<String?> Function(
  BuildContext context,
  MangaSource source,
  Comic comic,
  List<Chapter> chapters,
  Chapter chapter,
  SharedPreferences? prefs,
  int initialPage,
  AppDatabase? store,
);

/// The same decoded-image transition is used by the featured rail, feed,
/// continuing card and shelf. A failed image offers a local retry.
Widget _comicCover(Comic comic, {BoxFit fit = BoxFit.cover}) =>
    ComicCover(comic: comic, fit: fit);

List<Comic> matchingSearchComics(
  String keyword,
  Iterable<Comic> localCandidates,
  Iterable<Comic> serverResults, {
  Set<String>? activeSourceIds,
}) {
  final word = keyword.trim().toLowerCase();
  if (word.isEmpty) return [];
  final seen = <String>{};
  return [
    ...localCandidates.where(
      (comic) =>
          comic.title.toLowerCase().contains(word) ||
          comic.tags.any((tag) => tag.name.toLowerCase().contains(word)) ||
          comic.synopsis.toLowerCase().contains(word) ||
          (comic.sourceId == 'peppercarrot-ja' &&
              'david revoy pepper carrot'.contains(word)),
    ),
    // A simplified query can match a traditional title on the server.
    ...serverResults.where(
      (comic) =>
          activeSourceIds == null || activeSourceIds.contains(comic.sourceId),
    ),
  ].where((comic) => seen.add('${comic.sourceId}:${comic.id}')).toList();
}

int onlineSearchShare(int remaining, int sourcesLeft) =>
    ((remaining + sourcesLeft - 1) ~/ sourcesLeft).clamp(1, 10);

({Chapter chapter, int page}) resumeTarget(
  List<Chapter> available,
  String? savedChapterId,
  int savedPage,
) {
  final chapter = available.firstWhere(
    (item) => item.id == savedChapterId,
    orElse: () => available.first,
  );
  return (chapter: chapter, page: chapter.id == savedChapterId ? savedPage : 0);
}

class ComicCover extends StatefulWidget {
  const ComicCover({
    super.key,
    required this.comic,
    this.imageProviderBuilder,
    this.cachedFileBuilderForTest,
    this.fit = BoxFit.cover,
  });

  final Comic comic;
  final ImageProvider Function(int retry)? imageProviderBuilder;
  final Future<File> Function(Comic comic, int retry)? cachedFileBuilderForTest;
  final BoxFit fit;

  @override
  State<ComicCover> createState() => _ComicCoverState();
}

class _ComicCoverState extends State<ComicCover> {
  int retry = 0;
  Future<File>? _coverFile;
  String? _coverFileKey;

  Future<File> _cachedCover(String url, Map<String, String> headers) {
    final key = '$url:${headers.toString()}:$retry';
    if (_coverFileKey != key || _coverFile == null) {
      _coverFileKey = key;
      _coverFile = _sharedCoverCache().then(
        (cache) => cache.get(url, headers: headers),
      );
    }
    return _coverFile!;
  }

  @override
  void didUpdateWidget(covariant ComicCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.comic.cover != widget.comic.cover ||
        oldWidget.comic.id != widget.comic.id ||
        oldWidget.comic.sourceId != widget.comic.sourceId ||
        !mapEquals(oldWidget.comic.coverHeaders, widget.comic.coverHeaders)) {
      retry = 0;
      _coverFile = null;
      _coverFileKey = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final comic = widget.comic;
    final cover = comic.cover;
    if (cover == null || cover.isEmpty) {
      return ColoredBox(
        color: StreetColor.forest,
        child: Center(
          child: Icon(
            Icons.menu_book_rounded,
            color: StreetColor.brightAccent,
            size: 36,
          ),
        ),
      );
    }
    Widget frame(BuildContext context, Widget child, int? frame, bool sync) =>
        BubbleImageFrame(
          resourceKey: '${comic.sourceId}:${comic.id}:$cover:$retry',
          frame: frame,
          wasSynchronouslyLoaded: sync,
          placeholder: const BubbleSkeleton(
            baseColor: StreetColor.forest,
            highlightColor: StreetColor.paleGreen,
          ),
          child: child,
        );
    Widget failed(ImageProvider? provider) => LayoutBuilder(
      builder: (context, constraints) {
        final compact =
            constraints.maxWidth < 110 || constraints.maxHeight < 110;
        return ColoredBox(
          color: StreetColor.forest,
          child: Center(
            child: GestureDetector(
              onTap: () async {
                await provider?.evict();
                if (provider is FileImage && await provider.file.exists()) {
                  await provider.file.delete();
                }
                if (mounted) {
                  setState(() {
                    retry++;
                    _coverFile = null;
                    _coverFileKey = null;
                  });
                }
              },
              child: Semantics(
                button: true,
                label: '封面加载失败，点击重试',
                child: compact
                    ? SizedBox(
                        width: 44,
                        height: 44,
                        child: Center(
                          child: Icon(
                            Icons.refresh_rounded,
                            color: StreetColor.brightAccent,
                            size: 28,
                          ),
                        ),
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.refresh_rounded,
                            color: StreetColor.brightAccent,
                            size: 28,
                          ),
                          SizedBox(height: 5),
                          Text(
                            '封面加载失败，点击重试',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: StreetColor.cream,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
              ),
            ),
          ),
        );
      },
    );
    Widget image(ImageProvider provider) => Image(
      image: provider,
      key: ValueKey('$cover:$retry'),
      fit: widget.fit,
      frameBuilder: frame,
      errorBuilder: (context, error, stack) => failed(provider),
    );
    final injected = widget.imageProviderBuilder;
    if (injected != null) return image(injected(retry));
    if (comic.sourceId == 'local-zip') return image(FileImage(File(cover)));
    return FutureBuilder<File>(
      future:
          widget.cachedFileBuilderForTest?.call(comic, retry) ??
          _cachedCover(cover, comic.coverHeaders),
      builder: (context, snapshot) {
        if (snapshot.hasError) return failed(null);
        final file = snapshot.data;
        if (file == null) {
          return const BubbleSkeleton(
            baseColor: StreetColor.forest,
            highlightColor: StreetColor.paleGreen,
          );
        }
        return image(FileImage(file));
      },
    );
  }
}

/// The card opens the work. Only its separate action resumes the reader.
class ShelfComicCard extends StatelessWidget {
  const ShelfComicCard({
    super.key,
    required this.title,
    required this.source,
    required this.progress,
    required this.cover,
    required this.showContinue,
    required this.onOpenDetail,
    required this.onContinue,
    this.onDelete,
  });

  final String title;
  final String source;
  final String progress;
  final Widget cover;
  final bool showContinue;
  final VoidCallback onOpenDetail;
  final VoidCallback onContinue;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final tall = MediaQuery.textScalerOf(context).scale(1) >= 1.25;
    return Material(
      color: StreetColor.panel,
      borderRadius: BorderRadius.circular(23),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, constraints) => SizedBox(
          height: tall ? 224 : 206,
          child: Stack(
            children: [
              Positioned.fill(
                child: InkWell(
                  key: const Key('shelfDetail'),
                  onTap: onOpenDetail,
                  child: Row(
                    children: [
                      SizedBox(
                        width: constraints.maxWidth * 0.38,
                        height: double.infinity,
                        child: cover,
                      ),
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            12,
                            14,
                            onDelete == null ? 12 : 58,
                            66,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: StreetColor.paper,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                              SizedBox(height: 7),
                              Text(
                                source,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: StreetColor.muted,
                                  fontSize: 12,
                                ),
                              ),
                              const Spacer(),
                              Text(
                                progress,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: StreetColor.paper,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Positioned(
                right: 12,
                bottom: 12,
                child: showContinue
                    ? FilledButton.icon(
                        key: const Key('shelfContinue'),
                        onPressed: onContinue,
                        icon: Icon(Icons.play_arrow_rounded, size: 18),
                        label: Text('继续阅读'),
                        style: FilledButton.styleFrom(
                          backgroundColor: StreetColor.brightAccent,
                          foregroundColor: StreetColor.reader,
                          shape: const StadiumBorder(),
                          textStyle: TextStyle(fontWeight: FontWeight.w900),
                        ),
                      )
                    : TextButton.icon(
                        onPressed: onOpenDetail,
                        icon: Icon(Icons.arrow_outward_rounded, size: 16),
                        label: Text('查看详情'),
                      ),
              ),
              if (onDelete != null)
                Positioned(
                  right: 10,
                  top: 10,
                  child: SizedBox(
                    width: 48,
                    height: 48,
                    child: IconButton(
                      key: const Key('shelfRemoveSaved'),
                      tooltip: '移除收藏',
                      onPressed: onDelete,
                      icon: const Icon(Icons.delete_outline_rounded),
                      color: StreetColor.paper,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Only actual licensed online comics can enter the featured rail.
class DiscoveryHeroCarousel extends StatefulWidget {
  const DiscoveryHeroCarousel({
    super.key,
    required this.comics,
    required this.onOpen,
    required this.loading,
    this.onRetry,
    this.sourceNames = const {},
  });
  final List<Comic> comics;
  final ValueChanged<Comic> onOpen;
  final bool loading;
  final VoidCallback? onRetry;
  final Map<String, String> sourceNames;

  @override
  State<DiscoveryHeroCarousel> createState() => _DiscoveryHeroCarouselState();
}

class _DiscoveryHeroCarouselState extends State<DiscoveryHeroCarousel> {
  final PageController _pages = PageController(viewportFraction: 0.91);
  Offset? _touchStart;
  DateTime? _lastDrag;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.comics.length;
    final mediaWidth = MediaQuery.sizeOf(context).width;
    final viewportWidth = mediaWidth > 0
        ? mediaWidth
        : View.of(context).physicalSize.width /
              View.of(context).devicePixelRatio;
    final height = (viewportWidth - 32).clamp(280.0, 600.0) * 1.25;
    final card = count == 0
        ? _emptyCard(height)
        : count == 1
        ? SizedBox(height: height, child: _card(widget.comics.first))
        : SizedBox(
            height: height,
            child: Listener(
              onPointerDown: (event) => _touchStart = event.position,
              onPointerMove: (event) {
                final start = _touchStart;
                if (start == null) return;
                final delta = event.position - start;
                if (delta.dx.abs() > 8 && delta.dx.abs() > delta.dy.abs()) {
                  _lastDrag = DateTime.now();
                }
              },
              onPointerUp: (_) => _touchStart = null,
              onPointerCancel: (_) => _touchStart = null,
              child: PageView.builder(
                controller: _pages,
                padEnds: false,
                itemCount: count,
                onPageChanged: (_) => _lastDrag = DateTime.now(),
                itemBuilder: (context, index) => Padding(
                  padding: const EdgeInsets.only(right: 9),
                  child: _card(widget.comics[index]),
                ),
              ),
            ),
          );
    return KeyedSubtree(key: const Key('discoveryHeroCarousel'), child: card);
  }

  Widget _emptyCard(double height) => Container(
    height: height,
    padding: const EdgeInsets.all(20),
    decoration: BoxDecoration(
      color: const Color(0xffdbecc4),
      borderRadius: BorderRadius.circular(25),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Icon(Icons.menu_book_rounded, size: 38, color: StreetColor.reader),
        SizedBox(height: 12),
        Text(
          widget.loading ? '正在连接漫画源' : '暂无在线漫画',
          style: TextStyle(
            color: StreetColor.reader,
            fontSize: 20,
            fontWeight: FontWeight.w900,
          ),
        ),
        SizedBox(height: 5),
        Text(
          widget.loading ? '请稍候，正在读取在线来源。' : '连接失败或内容暂不可用，可稍后重试。',
          style: TextStyle(color: Color(0xff31513a), fontSize: 12),
        ),
        if (!widget.loading && widget.onRetry != null)
          TextButton(
            onPressed: widget.onRetry,
            child: Text('重试连接 ↗', style: TextStyle(fontSize: 12)),
          ),
      ],
    ),
  );

  Widget _card(Comic comic) {
    final isPepper = comic.sourceId == 'peppercarrot-ja';
    final sourceLabel = isPepper
        ? '法国原创 · 官方日文译本'
        : widget.sourceNames[comic.sourceId] ?? '';
    return Semantics(
      button: true,
      label: '${comic.title}，$sourceLabel，查看作品详情',
      child: ClipRRect(
        borderRadius: BorderRadius.circular(25),
        child: Material(
          color: StreetColor.panel,
          child: InkWell(
            onTap: () {
              final last = _lastDrag;
              if (last != null &&
                  DateTime.now().difference(last) <
                      const Duration(milliseconds: 300)) {
                return;
              }
              widget.onOpen(comic);
            },
            child: Stack(
              children: [
                Positioned.fill(
                  child: ColoredBox(
                    color: StreetColor.panel,
                    child: _comicCover(comic, fit: BoxFit.cover),
                  ),
                ),
                const Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.bottomCenter,
                        end: Alignment.topCenter,
                        stops: [0, 0.24, 0.48],
                        colors: [
                          Color(0xc907100c),
                          Color(0x7207100c),
                          Color(0x0007100c),
                        ],
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 16,
                  right: 18,
                  bottom: 20,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (sourceLabel.isNotEmpty) ...[
                        Text(
                          sourceLabel,
                          style: TextStyle(
                            color: StreetColor.brightAccent,
                            fontSize: 12,
                            fontWeight: FontWeight.w900,
                            shadows: _coverTextShadows,
                          ),
                        ),
                        SizedBox(height: 7),
                      ],
                      Text(
                        comic.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: const Color(0xffeff8ef),
                          fontSize: 30,
                          height: 1.05,
                          fontWeight: FontWeight.w900,
                          shadows: _coverTextShadows,
                        ),
                      ),
                      SizedBox(height: 8),
                      Text(
                        '查看可读章节 ↗',
                        style: TextStyle(
                          color: const Color(0xffeff8ef),
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          shadows: _coverTextShadows,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A displayable online work keeps its source identity across pages.
class DiscoveryFeedItem {
  const DiscoveryFeedItem(this.comic);
  final Comic comic;

  String get key => '${comic.sourceId}:${comic.id}';
}

class DiscoveryFeedBatch {
  const DiscoveryFeedBatch(this.items, this.nextCursor);
  final List<DiscoveryFeedItem> items;
  final String? nextCursor;
}

class CategoryThemeOption {
  const CategoryThemeOption(this.sourceId, this.slug, this.label);
  final String sourceId;
  final String slug;
  final String label;
}

/// Three measured rows preserve readable labels on narrow, scaled screens.
class CategoryThemePicker extends StatelessWidget {
  const CategoryThemePicker({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelect,
  });
  final List<CategoryThemeOption> options;
  final String selected;
  final ValueChanged<String> onSelect;

  String _name(String value) => value == '全部' ? value : value.split(' · ').last;

  void _openAll(BuildContext context) {
    final mediaWidth = MediaQuery.sizeOf(context).width;
    final viewWidth =
        View.of(context).physicalSize.width / View.of(context).devicePixelRatio;
    final screenWidth = mediaWidth > 0 ? mediaWidth : viewWidth;
    final panelWidth = screenWidth * .88 - 32;
    Widget choice(int index, String value) => SizedBox(
      height: 44,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: panelWidth),
        child: ChoiceChip(
          key: Key('categoryThemeOption-$index'),
          label: Text(
            _name(value),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          selected: selected == value,
          selectedColor: StreetColor.brightAccent,
          backgroundColor: StreetColor.panel,
          labelStyle: TextStyle(
            color: selected == value ? StreetColor.reader : StreetColor.paper,
            fontSize: 12,
            fontWeight: FontWeight.w800,
          ),
          side: BorderSide(color: StreetColor.line),
          onSelected: (_) {
            Navigator.pop(context);
            onSelect(value);
          },
        ),
      ),
    );
    final sourceIds = options.map((option) => option.sourceId).toSet();
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭题材列表',
      barrierColor: Colors.black54,
      transitionDuration: BubbleMotion.duration(context, 220),
      pageBuilder: (dialogContext, _, _) => Align(
        alignment: Alignment.centerRight,
        child: Material(
          color: Colors.transparent,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: StreetTheme.isLight
                  ? const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Color(0xfffbfdf9), Color(0xffe9f4e6)],
                    )
                  : StreetColor.panelGradient,
            ),
            child: SafeArea(
              child: SizedBox(
                width: screenWidth * .88,
                height: double.infinity,
                child: Column(
                  children: [
                    ListTile(
                      title: Text(
                        '全部题材',
                        style: TextStyle(
                          color: StreetColor.paper,
                          fontSize: 19,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      trailing: IconButton(
                        key: const Key('categoryThemeClose'),
                        tooltip: '关闭',
                        icon: Icon(
                          Icons.close_rounded,
                          color: StreetColor.paper,
                        ),
                        onPressed: () => Navigator.pop(dialogContext),
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        key: const Key('categoryThemeAllList'),
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                        children: [
                          Wrap(children: [choice(0, '全部')]),
                          for (final sourceId in sourceIds) ...[
                            Padding(
                              padding: const EdgeInsets.only(
                                top: 22,
                                bottom: 10,
                              ),
                              child: Text(
                                options
                                    .firstWhere(
                                      (option) => option.sourceId == sourceId,
                                    )
                                    .label
                                    .split(' · ')
                                    .first,
                                style: TextStyle(
                                  color: StreetColor.paper,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                for (final entry in options.asMap().entries)
                                  if (entry.value.sourceId == sourceId)
                                    choice(entry.key + 1, entry.value.label),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
      transitionBuilder: (context, animation, _, child) => SlideTransition(
        position: Tween(begin: const Offset(1, 0), end: Offset.zero).animate(
          CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
        ),
        child: child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final values = ['全部', ...options.map((option) => option.label)];
      final available = constraints.maxWidth;
      final scaler = MediaQuery.textScalerOf(context);
      double widthOf(String value) {
        final painter = TextPainter(
          text: TextSpan(
            text: _name(value),
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
          ),
          textDirection: TextDirection.ltr,
          textScaler: scaler,
        )..layout();
        return (painter.width + 26).clamp(44.0, available);
      }

      final rows = <List<String>>[[], [], []];
      final widths = <double>[0, 0, 0];
      var consumed = 0;
      for (final value in values) {
        final itemWidth = widthOf(value);
        var placed = false;
        for (var row = 0; row < 3; row++) {
          final gap = rows[row].isEmpty ? 0.0 : 6.0;
          final reserve = row == 2 && consumed < values.length - 1 ? 50.0 : 0.0;
          if (widths[row] + gap + itemWidth + reserve <= available) {
            rows[row].add(value);
            widths[row] += gap + itemWidth;
            consumed++;
            placed = true;
            break;
          }
        }
        if (!placed) break;
      }
      final overflow = consumed < values.length;
      if (overflow) {
        while (rows[2].isNotEmpty && widths[2] + 6 + 44 > available) {
          final removed = rows[2].removeLast();
          widths[2] -= widthOf(removed) + (rows[2].isEmpty ? 0 : 6);
        }
      }
      Widget chip(String value) => Expanded(
        flex: widthOf(value).round(),
        child: Padding(
          padding: const EdgeInsets.only(right: 6),
          child: TextButton(
            key: Key('categoryThemeChip-$value'),
            onPressed: () => onSelect(value),
            style: TextButton.styleFrom(
              minimumSize: const Size(44, 44),
              backgroundColor: selected == value
                  ? StreetColor.brightAccent
                  : StreetColor.panel,
              foregroundColor: selected == value
                  ? StreetColor.reader
                  : StreetColor.paper,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(22),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 5),
            ),
            child: Text(
              _name(value),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
            ),
          ),
        ),
      );
      return Column(
        key: const Key('categoryThemeRows'),
        children: [
          for (var row = 0; row < 3; row++)
            if (rows[row].isNotEmpty || row == 2 && overflow)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: [
                    for (final value in rows[row]) chip(value),
                    if (row == 2 && overflow)
                      SizedBox(
                        width: 44,
                        height: 44,
                        child: IconButton.filled(
                          key: const Key('categoryThemeMore'),
                          tooltip: '全部题材',
                          onPressed: () => _openAll(context),
                          icon: const Icon(Icons.add_rounded),
                        ),
                      ),
                  ],
                ),
              ),
        ],
      );
    },
  );
}

typedef DiscoveryPageLoader = Future<DiscoveryFeedBatch> Function(
  String? cursor,
  int limit,
);

/// Keeps chapter navigation in groups of ten without opening a row on a swipe.
class ChapterPager extends StatefulWidget {
  const ChapterPager({
    super.key,
    required this.chapters,
    required this.initialChapterId,
    required this.onRead,
    this.onCredits,
  });

  final List<Chapter> chapters;
  final String? initialChapterId;
  final ValueChanged<Chapter> onRead;
  final ValueChanged<Chapter>? onCredits;

  @override
  State<ChapterPager> createState() => _ChapterPagerState();
}

class _ChapterPagerState extends State<ChapterPager> {
  late PageController _controller;
  late int _page;

  int get _pageCount => (widget.chapters.length + 9) ~/ 10;

  @override
  void initState() {
    super.initState();
    _page = 0;
    _controller = PageController(initialPage: 0);
  }

  @override
  void didUpdateWidget(covariant ChapterPager oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chapters != widget.chapters) {
      _controller.dispose();
      _page = 0;
      _controller = PageController(initialPage: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _go(int page) {
    if (page < 0 || page >= _pageCount) return;
    if (BubbleMotion.duration(context, 240) == Duration.zero) {
      _controller.jumpToPage(page);
    } else {
      _controller.animateToPage(
        page,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
      );
    }
  }

  Future<void> _choosePage() async {
    final picked = await showModalBottomSheet<int>(
      context: context,
      builder: (context) => SafeArea(
        child: SizedBox(
          height: (_pageCount * 48.0 + 20).clamp(72.0, 320.0),
          child: SingleChildScrollView(
            child: Column(
              children: [
                for (var page = 0; page < _pageCount; page++)
                  ListTile(
                    key: Key('chapterPageChoice-$page'),
                    title: Text('第 ${page + 1} 页'),
                    subtitle: Text(
                      '章节 ${page * 10 + 1}–${(page * 10 + 10).clamp(1, widget.chapters.length)}',
                    ),
                    selected: page == _page,
                    onTap: () => Navigator.pop(context, page),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (picked != null && mounted) _go(picked);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.chapters.isEmpty) return const SizedBox.shrink();
    final rowHeight = MediaQuery.textScalerOf(context).scale(1) >= 1.25
        ? 69.0
        : 63.0;
    return Column(
      children: [
        SizedBox(
          key: const Key('chapterPager'),
          height: rowHeight * widget.chapters.length.clamp(1, 10),
          child: PageView.builder(
            controller: _controller,
            itemCount: _pageCount,
            onPageChanged: (page) => setState(() => _page = page),
            itemBuilder: (context, page) {
              final items = widget.chapters.skip(page * 10).take(10).toList();
              return Column(
                key: Key('chapterPage-$page'),
                children: [
                  for (final chapter in items)
                    SizedBox(
                      height: rowHeight,
                      child: InkWell(
                        key: Key('chapterRow-${chapter.id}'),
                        onTap: () => widget.onRead(chapter),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 42,
                              child: Text(
                                chapter.number.toString().padLeft(2, '0'),
                                style: TextStyle(
                                  color: StreetColor.acid,
                                  fontSize: 20,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                chapter.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                            if (widget.onCredits != null)
                              IconButton(
                                tooltip: '查看本章版权与原章',
                                onPressed: () => widget.onCredits!(chapter),
                                icon: Icon(
                                  Icons.info_outline_rounded,
                                  color: StreetColor.acid,
                                  size: 20,
                                ),
                              ),
                            Icon(
                              Icons.arrow_forward_rounded,
                              color: StreetColor.acid,
                              size: 18,
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              key: const Key('chapterPreviousPage'),
              onPressed: _page == 0 ? null : () => _go(_page - 1),
              icon: Icon(Icons.chevron_left_rounded),
              tooltip: '上一页章节',
            ),
            TextButton(
              key: const Key('chapterPageIndicator'),
              onPressed: _choosePage,
              style: TextButton.styleFrom(minimumSize: const Size(60, 44)),
              child: Text(
                '${_page + 1} / $_pageCount',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
              ),
            ),
            IconButton(
              key: const Key('chapterNextPage'),
              onPressed: _page >= _pageCount - 1 ? null : () => _go(_page + 1),
              icon: Icon(Icons.chevron_right_rounded),
              tooltip: '下一页章节',
            ),
          ],
        ),
      ],
    );
  }
}

Widget discoveryActionCard(
  BuildContext context,
  String title,
  String subtitle,
  VoidCallback? onTap, {
  bool light = false,
  bool loading = false,
  String? loadingLabel,
  Key? loadingKey,
}) {
  final foreground = light ? StreetColor.reader : const Color(0xffeff8ef);
  return LayoutBuilder(
    builder: (context, constraints) {
      final compact =
          constraints.maxWidth < 150 ||
          (MediaQuery.textScalerOf(context).scale(1) >= 1.25 &&
              constraints.maxWidth < 185);
      return BubblePressable(
        onTap: onTap,
        borderRadius: BorderRadius.circular(23),
        pulseColor: light ? StreetColor.reader : StreetColor.acid,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(23),
          child: Container(
            height: 130,
            decoration: BoxDecoration(
              color: light ? const Color(0xffe7efd6) : const Color(0xff245334),
              border: Border.all(
                color: light
                    ? (StreetTheme.isLight
                          ? StreetColor.line
                          : const Color(0xffeff8ef))
                    : const Color(0xff477148),
                width: 1.5,
              ),
              borderRadius: BorderRadius.circular(23),
            ),
            child: Stack(
              children: [
                Positioned.fill(
                  child: StreetActionArt(
                    light
                        ? StreetActionArtKind.sample
                        : StreetActionArtKind.import,
                  ),
                ),
                if (loading)
                  Positioned(
                    left: 12,
                    top: 12,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        BubbleLoadingDots(key: loadingKey, color: foreground),
                        SizedBox(width: 6),
                        Text(
                          loadingLabel ?? '正在加载',
                          maxLines: 1,
                          style: TextStyle(
                            color: foreground,
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ),
                Positioned(
                  right: 12,
                  top: compact ? 12 : null,
                  bottom: compact ? null : 13,
                  child: Icon(
                    Icons.arrow_outward_rounded,
                    size: 18,
                    color: foreground,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 10, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Text(
                        title,
                        key: const Key('importActionTitle'),
                        maxLines: compact ? 2 : 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: foreground,
                          fontSize: compact ? 11 : 13,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      SizedBox(height: 3),
                      AnimatedSwitcher(
                        duration: BubbleMotion.duration(context, 160),
                        switchInCurve: const Interval(0.5, 1),
                        switchOutCurve: const Interval(0.5, 1),
                        child: Text(
                          subtitle,
                          key: ValueKey(subtitle),
                          maxLines: compact ? 2 : 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: light
                                ? const Color(0xff31513a)
                                : const Color(0xffd5e8d4),
                            fontSize: compact ? 10 : 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class DiscoveryPopularRail extends StatefulWidget {
  const DiscoveryPopularRail({
    super.key,
    required this.rankings,
    this.sourceIds,
    required this.sourceNames,
    required this.onOpen,
    this.loadingSourceIds = const {},
    this.sourceErrors = const {},
    this.onRetry,
  });

  final Map<String, List<CopyPopularItem>> rankings;
  final List<String>? sourceIds;
  final Map<String, String> sourceNames;
  final ValueChanged<Comic> onOpen;
  final Set<String> loadingSourceIds;
  final Map<String, String> sourceErrors;
  final ValueChanged<String>? onRetry;

  @override
  State<DiscoveryPopularRail> createState() => _DiscoveryPopularRailState();
}

int popularGroupCount(int itemCount) => itemCount <= 0
    ? 0
    : itemCount <= 3
    ? 1
    : 1 + (itemCount - 3 + 3) ~/ 4;

List<CopyPopularItem> popularGroupItems(List<CopyPopularItem> items, int page) {
  final start = page == 0 ? 0 : 3 + (page - 1) * 4;
  return items.skip(start).take(page == 0 ? 3 : 4).toList();
}

/// Appends newly confirmed cards without moving cards already on screen.
List<Comic> appendConfirmedOnlineComics(
  List<Comic> visible,
  Iterable<Comic> confirmed,
) {
  final seen = visible.map((comic) => '${comic.sourceId}:${comic.id}').toSet();
  return [
    ...visible,
    ...confirmed.where((comic) => seen.add('${comic.sourceId}:${comic.id}')),
  ];
}

class _DiscoveryPopularRailState extends State<DiscoveryPopularRail> {
  String? selectedSource;
  int currentPage = 0;
  final PageController pager = PageController(viewportFraction: 0.96);

  @override
  void didUpdateWidget(covariant DiscoveryPopularRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rankings != widget.rankings) {
      currentPage = 0;
      final ids = widget.sourceIds ?? widget.rankings.keys.toList();
      if (!ids.contains(selectedSource)) selectedSource = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (pager.hasClients) pager.jumpToPage(0);
      });
    }
  }

  @override
  void dispose() {
    pager.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ids = widget.sourceIds ?? widget.rankings.keys.toList();
    if (ids.isEmpty) return const SizedBox.shrink();
    final sourceId = ids.contains(selectedSource) ? selectedSource! : ids.first;
    final items = widget.rankings[sourceId] ?? const <CopyPopularItem>[];
    final pageCount = popularGroupCount(items.length);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              '站内热门',
              style: TextStyle(
                color: StreetColor.paper,
                fontSize: 19,
                fontWeight: FontWeight.w900,
              ),
            ),
            const Spacer(),
            if (ids.length > 1)
              DropdownButtonHideUnderline(
                child: Container(
                  key: const Key('popularSourceControl'),
                  width:
                      ((widget.sourceNames[sourceId] ?? sourceId).runes.length *
                                  14 +
                              60)
                          .clamp(110, 168)
                          .toDouble(),
                  height: 44,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    gradient: StreetColor.panelGradient,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: StreetColor.line),
                  ),
                  child: DropdownButton<String>(
                    key: const Key('popularSourcePicker'),
                    value: sourceId,
                    isExpanded: true,
                    isDense: true,
                    iconEnabledColor: StreetColor.paper,
                    dropdownColor: StreetColor.panel,
                    style: TextStyle(
                      color: StreetColor.paper,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                    items: [
                      for (final id in ids)
                        DropdownMenuItem(
                          value: id,
                          child: Text(
                            widget.sourceNames[id] ?? id,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (id) {
                      if (id == null) return;
                      setState(() {
                        selectedSource = id;
                        currentPage = 0;
                      });
                      if (pager.hasClients) pager.jumpToPage(0);
                    },
                  ),
                ),
              )
            else
              Flexible(
                child: Container(
                  key: const Key('popularSourceLabel'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: StreetColor.panel,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: StreetColor.line),
                  ),
                  child: Text(
                    widget.sourceNames[sourceId] ?? sourceId,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: StreetColor.paper,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 9),
        LayoutBuilder(
          builder: (context, constraints) {
            return KeyedSubtree(
              key: ValueKey('popularSource-$sourceId'),
              child: SizedBox(
                key: const Key('popularRail'),
                height: MediaQuery.textScalerOf(context).scale(1) >= 1.25
                    ? 280
                    : 238,
                child: items.isEmpty
                    ? widget.loadingSourceIds.contains(sourceId)
                          ? BubbleSkeleton(
                              baseColor: StreetColor.forest,
                              highlightColor: StreetColor.paleGreen,
                            )
                          : StreetEmptyPanel(
                              key: Key('popularSourceState-$sourceId'),
                              title: widget.sourceErrors[sourceId] != null
                                  ? '榜单暂时无法读取'
                                  : '这个来源暂无可读榜单',
                              message:
                                  widget.sourceErrors[sourceId] ?? '稍后可重试此来源',
                              actionLabel: '重试此来源',
                              onAction: widget.onRetry == null
                                  ? null
                                  : () => widget.onRetry!(sourceId),
                            )
                    : PageView.builder(
                        controller: pager,
                        itemCount: pageCount,
                        onPageChanged: (page) =>
                            setState(() => currentPage = page),
                        itemBuilder: (context, page) {
                          final visible = popularGroupItems(items, page);
                          return Padding(
                            key: Key('popularGroup-$sourceId-$page'),
                            padding: const EdgeInsets.only(right: 9),
                            child: page == 0
                                ? _firstWideGroup(visible)
                                : _wideGridGroup(visible),
                          );
                        },
                      ),
              ),
            );
          },
        ),
        const SizedBox(height: 8),
        if (items.isNotEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: Text(
              '${currentPage.clamp(0, pageCount - 1) + 1} / $pageCount',
              key: const Key('popularPage'),
              style: TextStyle(
                color: StreetColor.muted,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
      ],
    );
  }

  Widget _firstWideGroup(List<CopyPopularItem> visible) {
    if (visible.length == 1) return _feature(visible.first);
    return Row(
      children: [
        Expanded(flex: 43, child: _feature(visible.first)),
        const SizedBox(width: 8),
        Expanded(
          flex: 57,
          child: Column(
            children: [
              Expanded(child: _compact(visible[1])),
              if (visible.length > 2) ...[
                const SizedBox(height: 8),
                Expanded(child: _compact(visible[2])),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _wideGridGroup(List<CopyPopularItem> visible) => Column(
    children: [
      Expanded(child: _wideGridRow(visible.take(2).toList())),
      if (visible.length > 2) ...[
        const SizedBox(height: 8),
        Expanded(child: _wideGridRow(visible.skip(2).toList())),
      ],
    ],
  );

  Widget _wideGridRow(List<CopyPopularItem> row) => Row(
    children: [
      Expanded(child: _compact(row.first)),
      const SizedBox(width: 8),
      if (row.length > 1) Expanded(child: _compact(row[1])) else const Spacer(),
    ],
  );

  Widget _feature(CopyPopularItem item) => ClipRRect(
    borderRadius: BorderRadius.circular(22),
    child: Material(
      color: StreetColor.panel,
      child: InkWell(
        onTap: () => widget.onOpen(item.comic),
        child: Stack(
          children: [
            Positioned.fill(
              child: ColoredBox(
                color: StreetTheme.isLight
                    ? const Color(0xffe2eddf)
                    : const Color(0xff1b2d22),
                child: _comicCover(item.comic, fit: BoxFit.cover),
              ),
            ),
            const Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [Color(0xb3071c12), Color(0x00071c12)],
                  ),
                ),
              ),
            ),
            Positioned(top: 9, left: 9, child: _rank(item.rank)),
            Positioned(
              left: 10,
              right: 10,
              bottom: 12,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    item.comic.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xffeff8ef),
                      fontSize: 14,
                      fontWeight: FontWeight.w900,
                      shadows: _coverTextShadows,
                    ),
                  ),
                  if (item.author != null)
                    Text(
                      item.author!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xffeff8ef),
                        fontSize: 12,
                        shadows: _coverTextShadows,
                      ),
                    ),
                  if (item.tags.isNotEmpty)
                    Text(
                      item.tags.first,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xffeff8ef),
                        fontSize: 12,
                        shadows: _coverTextShadows,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _compact(CopyPopularItem item) => ClipRRect(
    borderRadius: BorderRadius.circular(18),
    child: Material(
      color: StreetTheme.isLight
          ? const Color(0xffe7f2e7)
          : const Color(0xff1e3a2b),
      child: InkWell(
        onTap: () => widget.onOpen(item.comic),
        child: Row(
          children: [
            SizedBox(
              width: MediaQuery.sizeOf(context).width >= 370 ? 62 : 48,
              height: double.infinity,
              child: _comicCover(item.comic),
            ),
            Expanded(
              child: Container(
                padding: const EdgeInsets.fromLTRB(8, 7, 5, 7),
                decoration: BoxDecoration(
                  gradient: StreetColor.popularCompactGradient,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _rank(item.rank),
                    const SizedBox(height: 5),
                    Text(
                      item.comic.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: StreetColor.paper,
                        fontSize: 12,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    if (item.author != null)
                      Text(
                        item.author!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: StreetTheme.isLight
                              ? const Color(0xff44644e)
                              : const Color(0xffb7d3bf),
                          fontSize: 12,
                        ),
                      ),
                    if (item.tags.isNotEmpty)
                      Text(
                        item.tags.first,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: StreetTheme.isLight
                              ? const Color(0xff44644e)
                              : const Color(0xffb7d3bf),
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _rank(int number) => DecoratedBox(
    decoration: BoxDecoration(
      color: StreetColor.brightAccent,
      borderRadius: BorderRadius.circular(8),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      child: Text(
        'TOP $number',
        style: TextStyle(
          color: StreetColor.reader,
          fontSize: 10,
          fontWeight: FontWeight.w900,
        ),
      ),
    ),
  );
}

/// Full ranking view; the compact rail on Discover keeps its own layout.
class RankingShowcase extends StatefulWidget {
  const RankingShowcase({
    super.key,
    required this.rankings,
    required this.sourceNames,
    required this.onOpen,
    this.sourceIds,
    this.loadingSourceIds = const {},
    this.sourceErrors = const {},
    this.hasMoreSourceIds = const {},
    this.onSourceSelected,
    this.onLoadMore,
  });

  final Map<String, List<CopyPopularItem>> rankings;
  final Map<String, String> sourceNames;
  final ValueChanged<Comic> onOpen;
  final List<String>? sourceIds;
  final Set<String> loadingSourceIds;
  final Map<String, String> sourceErrors;
  final Set<String> hasMoreSourceIds;
  final ValueChanged<String>? onSourceSelected;
  final ValueChanged<String>? onLoadMore;

  @override
  State<RankingShowcase> createState() => _RankingShowcaseState();
}

class _RankingShowcaseState extends State<RankingShowcase> {
  String? _sourceId;

  @override
  Widget build(BuildContext context) {
    final ids =
        widget.sourceIds ??
        widget.rankings.keys
            .where((id) => widget.rankings[id]?.isNotEmpty == true)
            .toList();
    if (ids.isEmpty) return const SizedBox.shrink();
    final sourceId = ids.contains(_sourceId) ? _sourceId! : ids.first;
    final items = widget.rankings[sourceId] ?? const <CopyPopularItem>[];
    final top = {
      for (final item in items.where((item) => item.rank <= 3)) item.rank: item,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              '站内排行',
              style: TextStyle(
                color: StreetColor.paper,
                fontSize: 20,
                fontWeight: FontWeight.w900,
              ),
            ),
            const Spacer(),
            if (ids.length > 1)
              SizedBox(
                width: 126,
                child: DropdownButton<String>(
                  key: const Key('rankingSourcePicker'),
                  value: sourceId,
                  isExpanded: true,
                  underline: const SizedBox.shrink(),
                  items: [
                    for (final id in ids)
                      DropdownMenuItem(
                        value: id,
                        child: Text(
                          widget.sourceNames[id] ?? id,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (id) {
                    if (id == null) return;
                    setState(() => _sourceId = id);
                    widget.onSourceSelected?.call(id);
                  },
                ),
              )
            else
              Text(
                widget.sourceNames[sourceId] ?? sourceId,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: StreetColor.muted, fontSize: 12),
              ),
          ],
        ),
        const SizedBox(height: 16),
        if (items.isEmpty)
          StreetEmptyPanel(
            key: Key('rankingSourceState-$sourceId'),
            title: widget.loadingSourceIds.contains(sourceId)
                ? '正在读取榜单'
                : widget.sourceErrors[sourceId] != null
                ? '榜单暂时无法读取'
                : '这个来源暂无榜单作品',
            message: widget.loadingSourceIds.contains(sourceId)
                ? '正在核对可阅览作品'
                : widget.sourceErrors[sourceId] ?? '可以切换其他来源查看',
            actionLabel: widget.loadingSourceIds.contains(sourceId)
                ? null
                : widget.sourceErrors[sourceId] != null
                ? '重试本批'
                : widget.hasMoreSourceIds.contains(sourceId)
                ? '继续查找下一批'
                : null,
            onAction: () => widget.onLoadMore?.call(sourceId),
          ),
        if (items.isNotEmpty) ...[
          SizedBox(
            key: const Key('rankingPodium'),
            height: MediaQuery.textScalerOf(context).scale(1) >= 1.25
                ? 244
                : 220,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final rank in [2, 1, 3]) ...[
                  if (rank != 2) const SizedBox(width: 8),
                  Expanded(
                    flex: rank == 1 ? 12 : 9,
                    child: top[rank] != null
                        ? _podiumCard(top[rank]!, rank == 1)
                        : Container(
                            key: Key('rankingMissing-$sourceId-$rank'),
                            height: rank == 1 ? 220 : 184,
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: StreetColor.panel,
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(color: StreetColor.line),
                            ),
                            child: widget.loadingSourceIds.contains(sourceId)
                                ? BubbleSkeleton(
                                    baseColor: StreetColor.forest,
                                    highlightColor: StreetColor.paleGreen,
                                  )
                                : Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Text(
                                        'NO.$rank',
                                        style: TextStyle(
                                          color: StreetColor.muted,
                                          fontWeight: FontWeight.w900,
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        '该名次暂不可读',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          color: StreetColor.muted,
                                          fontSize: 11,
                                        ),
                                      ),
                                    ],
                                  ),
                          ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 19),
          for (final item in items.where((item) => item.rank > 3)) ...[
            _rankRow(item),
            const SizedBox(height: 10),
          ],
          if (widget.hasMoreSourceIds.contains(sourceId) &&
              widget.sourceErrors[sourceId] == null)
            Center(
              child: TextButton(
                key: Key('rankingLoadMore-$sourceId'),
                onPressed: widget.loadingSourceIds.contains(sourceId)
                    ? null
                    : () => widget.onLoadMore?.call(sourceId),
                child: Text(
                  widget.loadingSourceIds.contains(sourceId) ? '正在加载' : '加载更多',
                ),
              ),
            ),
          if (widget.sourceErrors[sourceId] case final error?)
            Center(
              child: TextButton(
                key: Key('rankingRetry-$sourceId'),
                onPressed: () => widget.onLoadMore?.call(sourceId),
                child: Text('$error · 点击重试'),
              ),
            ),
          if (!widget.hasMoreSourceIds.contains(sourceId) &&
              !widget.loadingSourceIds.contains(sourceId))
            const Center(child: Text('已经到底')),
        ],
      ],
    );
  }

  Widget _podiumCard(CopyPopularItem item, bool champion) => InkWell(
    key: Key('rankingPodium-${item.rank}'),
    onTap: () => widget.onOpen(item.comic),
    borderRadius: BorderRadius.circular(19),
    child: Column(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        SizedBox(
          key: Key('rankingCover-${item.rank}'),
          height: champion ? 161 : 125,
          width: double.infinity,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(champion ? 20 : 17),
            child: Stack(
              fit: StackFit.expand,
              children: [
                _comicCover(item.comic),
                Positioned(top: 7, left: 7, child: _rankBadge(item.rank)),
              ],
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          item.comic.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: StreetColor.paper,
            fontSize: champion ? 14 : 12,
            fontWeight: FontWeight.w900,
          ),
        ),
        if (item.author != null)
          Text(
            item.author!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: StreetColor.muted, fontSize: 11),
          ),
      ],
    ),
  );

  Widget _rankRow(CopyPopularItem item) => Material(
    key: Key('rankingRow-${item.rank}'),
    color: StreetColor.panel,
    borderRadius: BorderRadius.circular(20),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: () => widget.onOpen(item.comic),
      child: SizedBox(
        height: MediaQuery.textScalerOf(context).scale(1) >= 1.25 ? 116 : 106,
        child: Row(
          children: [
            SizedBox(
              width: 78,
              height: double.infinity,
              child: _comicCover(item.comic),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _rankBadge(item.rank),
                    const SizedBox(height: 4),
                    Text(
                      item.comic.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: StreetColor.paper,
                        fontSize: 14,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    if (item.author != null || item.tags.isNotEmpty)
                      Text(
                        [
                          if (item.author != null) item.author!,
                          if (item.tags.isNotEmpty) item.tags.first,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: StreetColor.muted,
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Icon(Icons.chevron_right_rounded, color: StreetColor.acid),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _rankBadge(int rank) => DecoratedBox(
    decoration: BoxDecoration(
      color: rank == 1 ? StreetColor.brightAccent : StreetColor.paleGreen,
      borderRadius: BorderRadius.circular(9),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      child: Text(
        'TOP $rank',
        style: TextStyle(
          color: StreetColor.reader,
          fontSize: 11,
          fontWeight: FontWeight.w900,
        ),
      ),
    ),
  );
}

class ExperienceScreen extends StatefulWidget {
  const ExperienceScreen({
    super.key,
    required this.readerLauncher,
    this.discoveryPageLoader,
    this.categorySourceForTest,
    this.categorySourcesForTest,
    this.searchSourcesForTest,
    this.searchHistorySaverForTest,
    this.rankingSourcesForTest,
    this.categoryThemesForTest,
    this.savedBooksForTest,
    this.restoredRecentForTest,
  });
  final ReaderLauncher readerLauncher;

  /// Optional data adapter/test seam. It must return no more than [limit]
  /// entries and a cursor only when another page exists.
  final DiscoveryPageLoader? discoveryPageLoader;
  final ConfiguredOnlineSource? categorySourceForTest;
  final List<ConfiguredOnlineSource>? categorySourcesForTest;
  final List<ConfiguredOnlineSource>? searchSourcesForTest;
  final Future<void> Function(String)? searchHistorySaverForTest;
  final List<ConfiguredOnlineSource>? rankingSourcesForTest;
  final List<CategoryThemeOption>? categoryThemesForTest;
  final List<Comic>? savedBooksForTest;
  final List<({Comic comic, ReaderPosition position})>? restoredRecentForTest;

  @override
  State<ExperienceScreen> createState() => _ExperienceScreenState();
}

class _ExperienceScreenState extends State<ExperienceScreen> {
  LocalZipSource? local;
  PepperCarrotSource remote = PepperCarrotSource();
  SharedPreferences? prefs;
  AppDatabase? store;
  final Map<String, ReaderPosition> _positions = {};
  Set<String> _savedKeys = {};
  List<String> _searches = [];
  String _defaultMode = 'ltr';
  bool _showPageNumber = true;
  int _pageGap = 0;
  String _readerBackground = 'deepGreen';
  double _readerBrightness = 1.0;
  bool _storeStateReady = false;
  bool _storeLoading = true;
  String? _storeError;
  int _storeRefreshGeneration = 0;
  int? _onlineCacheBytes;
  bool _cacheBusy = false;
  String? _cacheError;
  List<Comic> localBooks = [];
  List<Comic> remoteBooks = [];
  List<Comic> configuredBooks = [];
  List<Comic> retainedOnlineBooks = [];
  final Map<String, List<Comic>> _configuredBooksBySource = {};
  final Map<String, ConfiguredOnlineSource> _activeSources = {};
  final Map<String, List<CopyPopularItem>> _popularBySource = {};
  final Set<String> _popularLoadingSources = {};
  final Map<String, String> _popularErrors = {};
  final Map<String, List<CopyPopularItem>> _rankingBySource = {};
  final Map<String, String?> _rankingCursors = {};
  final Set<String> _rankingStarted = {};
  final Set<String> _rankingLoading = {};
  final Map<String, String> _rankingErrors = {};
  String? _rankingSelectedSourceId;
  final ScrollController _rankingScroll = ScrollController();
  int _rankingGeneration = 0;
  int _popularGeneration = 0;
  final Map<String, String?> _configuredCursors = {};
  int _configuredGeneration = 0;
  List<Chapter> chapters = [];
  Comic? detailComic;
  StreetTab currentTab = StreetTab.discover;
  bool searching = false, preferencesOpen = false;
  bool sourcesOpen = false, creditsOpen = false, aboutOpen = false;
  bool disclaimerOpen = false;
  bool _creditsReturnToAbout = false;
  bool _aboutReturnToPreferences = false;
  double _aboutReturnOffset = 0;
  final ScrollController _aboutScroll = ScrollController();
  List<SourceConfiguration> sourceConfigs = [];
  final Map<String, String> _sourceChecks = {};
  bool sourcesBusy = false;
  String? sourcesError;
  final Map<String, String> _configuredSourceErrors = {};
  final Set<String> _configuredLoadingSources = {};
  bool loadingLocal = true, loadingRemote = true;
  bool loadingChapters = false, importing = false;
  bool attributionLoading = false;
  String? attributionError, attributionChapterId;
  String? localError, remoteError, chapterError;
  String categorySource = '全部';
  String categoryTheme = '全部';
  SourcePublicationStatus categoryStatus = SourcePublicationStatus.all;
  List<CategoryThemeOption> _categoryThemes = [];
  List<CategoryThemeOption> _categoryOriginalThemes = [];
  Map<String, int> _categoryThemeCoverage = {};
  int _themeOrderGeneration = 0;
  List<Comic> _categoryThemeBooks = [];
  String? _categoryThemeCursor;
  bool _categoryThemeStarted = false;
  List<Comic> _categorySourceBooks = [];
  String? _categorySourceCursor;
  bool _categorySourceStarted = false;
  final Map<String, ({List<Comic> books, String? cursor, bool started})>
  _categorySourceSessions = {};
  int _categoryThemeGeneration = 0;
  bool _categoryThemesLoading = false;
  String categorySort = '来源热门', shelfGroup = '继续阅读';
  final search = TextEditingController();
  final searchFocus = FocusNode();
  String searchSource = '全部';
  List<Comic> _onlineSearchResults = [];
  final Map<String, String?> _onlineSearchCursors = {};
  bool _onlineSearching = false;
  final Set<String> _onlineSearchPendingSources = {};
  String? _onlineSearchError;
  int _searchGeneration = 0;
  Timer? _searchDebounce;
  final ScrollController _discoveryScroll = ScrollController();
  final ScrollController _categoryScroll = ScrollController();
  bool _categoryLoadingMore = false;
  String? _categoryLoadError;
  final ScrollController _searchScroll = ScrollController();
  final ScrollController _shelfScroll = ScrollController();
  int _shelfVisibleCount = 20;
  String? _savedOnlineCursor;
  bool _savedOnlineLoading = false;
  List<SavedOnlineComicItem> _savedOnlineItems = [];
  Set<String> _missingSavedSnapshots = {};
  double _discoveryReturnOffset = 0;
  double _categoryReturnOffset = 0;
  double _searchReturnOffset = 0;
  double _shelfReturnOffset = 0;
  bool _detailOriginSearch = false;
  bool _showDiscoverySearch = false;
  bool _showDiscoveryTop = false;
  bool _showCategorySearch = false;
  bool _showCategoryTop = false;
  double _lastDiscoveryPixels = 0;
  double _lastCategoryPixels = 0;
  double _towardTopDistance = 0;
  double _towardBottomDistance = 0;
  double _categoryTowardTopDistance = 0;
  double _categoryTowardBottomDistance = 0;
  final List<DiscoveryFeedItem> _discoveryItems = [];
  String? _discoveryCursor, _discoveryError;
  bool _discoveryLoading = false, _discoveryEnd = false;
  bool _discoverySourceDirty = false;
  int _discoveryGeneration = 0;
  int loadToken = 0;

  @override
  void initState() {
    super.initState();
    _discoveryScroll.addListener(_onDiscoveryScroll);
    _categoryScroll.addListener(_onCategoryScroll);
    _shelfScroll.addListener(_onShelfScroll);
    final restoredRecent = widget.restoredRecentForTest;
    if (restoredRecent != null) {
      currentTab = StreetTab.shelf;
      loadingLocal = false;
      loadingRemote = false;
      _storeStateReady = true;
      _storeLoading = false;
      retainedOnlineBooks = [for (final entry in restoredRecent) entry.comic];
      _positions.addEntries(
        restoredRecent.map(
          (entry) => MapEntry(_keyFor(entry.comic), entry.position),
        ),
      );
      return;
    }
    final shelfTestBooks = widget.savedBooksForTest;
    if (shelfTestBooks != null) {
      currentTab = StreetTab.shelf;
      shelfGroup = '收藏';
      loadingLocal = false;
      loadingRemote = false;
      _storeStateReady = true;
      _storeLoading = false;
      _savedKeys = shelfTestBooks.map(_keyFor).toSet();
      final first = shelfTestBooks.take(10).toList();
      _savedOnlineItems = [
        for (var index = 0; index < first.length; index++)
          SavedOnlineComicItem(first[index], first.length - index, false),
      ];
      retainedOnlineBooks = first;
      _savedOnlineCursor = shelfTestBooks.length > first.length
          ? '${first.length}'
          : null;
      return;
    }
    final rankingTestSources = widget.rankingSourcesForTest;
    if (rankingTestSources != null) {
      currentTab = StreetTab.ranking;
      loadingLocal = false;
      loadingRemote = false;
      sourceConfigs = [
        for (final source in rankingTestSources) source.configuration,
      ];
      _activeSources.addEntries(
        rankingTestSources.map((source) => MapEntry(source.id, source)),
      );
      _rankingSelectedSourceId = _rankableSourceIds.firstOrNull;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _rankingSelectedSourceId != null) {
          unawaited(_loadNextRankingPage(_rankingSelectedSourceId!));
        }
      });
      return;
    }
    final searchTestSources = widget.searchSourcesForTest;
    if (searchTestSources != null) {
      loadingLocal = false;
      loadingRemote = false;
      sourceConfigs = [
        for (final source in searchTestSources) source.configuration,
      ];
      _activeSources.addEntries(
        searchTestSources.map((source) => MapEntry(source.id, source)),
      );
      return;
    }
    final categoryTestSources =
        widget.categorySourcesForTest ??
        (widget.categorySourceForTest == null
            ? null
            : [widget.categorySourceForTest!]);
    if (categoryTestSources != null && categoryTestSources.isNotEmpty) {
      sourceConfigs = [
        for (final source in categoryTestSources) source.configuration,
      ];
      _activeSources.addEntries(
        categoryTestSources.map((source) => MapEntry(source.id, source)),
      );
      categorySource = categoryTestSources.first.id;
      categorySort = _categorySortOptions.first;
      _categoryThemes = widget.categoryThemesForTest ?? [];
      _categoryOriginalThemes = _categoryThemes;
      currentTab = StreetTab.categories;
      loadingLocal = false;
      loadingRemote = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadMoreCategory();
      });
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadNextDiscoveryPage();
    });
    _init();
  }

  @override
  void dispose() {
    final database = store;
    for (final source in _activeSources.values) {
      source.dispose();
    }
    if (database != null) {
      // The reader route has returned before this page is removed.
      database.close();
    }
    search.dispose();
    searchFocus.dispose();
    _searchDebounce?.cancel();
    _discoveryScroll.dispose();
    _categoryScroll.dispose();
    _rankingScroll.dispose();
    _searchScroll.dispose();
    _shelfScroll.dispose();
    _aboutScroll.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    try {
      final support = await getApplicationSupportDirectory();
      prefs = await SharedPreferences.getInstance();
      try {
        store = await openAppDatabase(legacyPrefs: prefs);
      } catch (error) {
        // Keep the previous on-device store available if SQLite cannot open.
        store = null;
        debugPrint('Paopao database open failed: $error');
        if (mounted) {
          setState(() {
            _storeLoading = false;
            _storeError = '本机书架暂时无法读取';
          });
        }
      }
      String? savedTheme;
      try {
        savedTheme =
            await store?.readStringPreference('app:theme') ??
            prefs?.getString('paopao:app:theme');
      } catch (_) {
        savedTheme = prefs?.getString('paopao:app:theme');
      }
      StreetTheme.setMode(savedTheme == 'light' ? 'light' : 'dark');
      remote = PepperCarrotSource(
        metadataRoot: Directory(p.join(support.path, 'peppercarrot-metadata')),
        database: store,
      );
      await _loadReaderPreferences();
      local = await openLocalSource(database: store);
      await _refreshStoreState();
      unawaited(_loadLocal());
      unawaited(_loadRemote());
      await _loadSourceConfigs();
      unawaited(_loadConfiguredBooks());
    } catch (e) {
      if (mounted) {
        setState(() {
          loadingLocal = false;
          loadingRemote = false;
          localError = '$e';
          remoteError = '$e';
          _storeLoading = false;
          _storeError ??= '本机书架暂时无法读取';
        });
      }
    }
  }

  Future<void> _loadLocal() async {
    if (local == null) return;
    setState(() {
      loadingLocal = true;
      localError = null;
    });
    try {
      final books = await local!.comics();
      if (mounted) {
        setState(() {
          localBooks = books;
          loadingLocal = false;
        });
        _onDiscoverySourceChanged();
        await _refreshStoreState();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          loadingLocal = false;
          localError = '$e';
        });
      }
    }
  }

  Future<void> _loadRemote() async {
    setState(() {
      loadingRemote = true;
      remoteError = null;
    });
    try {
      final books = await remote.comics();
      if (mounted) {
        setState(() {
          remoteBooks = books;
          loadingRemote = false;
        });
        for (final comic in books) {
          _persistOnlineComic(comic);
        }
        _onDiscoverySourceChanged();
        await _refreshStoreState();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          loadingRemote = false;
          remoteError = '$e';
        });
      }
    }
  }

  Future<void> _refresh() async {
    await _loadLocal();
    await _loadRemote();
    await _loadConfiguredBooks();
    if (currentTab == StreetTab.discover) _resetDiscoveryFeed();
    if (currentTab == StreetTab.ranking) await _loadPopular();
    if (currentTab == StreetTab.ranking && _rankingSelectedSourceId != null) {
      _resetRanking();
    }
  }

  void _onShelfScroll() {
    if (!_shelfScroll.hasClients ||
        currentTab != StreetTab.shelf ||
        detailComic != null ||
        _shelfScroll.position.extentAfter >= 360) {
      return;
    }
    final count = switch (shelfGroup) {
      '本地漫画' => localBooks.length,
      '收藏' => _savedShelfBooks.length,
      _ => recentBooks.length,
    };
    if (_shelfVisibleCount < count) {
      setState(() => _shelfVisibleCount += 20);
    } else if (shelfGroup == '收藏' && _savedOnlineCursor != null) {
      _loadMoreSavedOnline();
    }
  }

  Future<void> _loadMoreSavedOnline() async {
    final testBooks = widget.savedBooksForTest;
    if (testBooks != null) {
      final start = int.tryParse(_savedOnlineCursor ?? '');
      if (start == null) return;
      final next = testBooks.skip(start).take(10).toList();
      setState(() {
        _savedOnlineItems.addAll([
          for (var index = 0; index < next.length; index++)
            SavedOnlineComicItem(
              next[index],
              testBooks.length - start - index,
              false,
            ),
        ]);
        retainedOnlineBooks.addAll(next);
        final end = start + next.length;
        _savedOnlineCursor = end < testBooks.length ? '$end' : null;
        _shelfVisibleCount += 10;
      });
      return;
    }
    final database = store;
    final cursor = _savedOnlineCursor;
    if (database == null || cursor == null || _savedOnlineLoading) return;
    _savedOnlineLoading = true;
    try {
      final page = await database.savedOnlineComicPage(
        cursor: cursor,
        limit: 10,
      );
      if (!mounted || cursor != _savedOnlineCursor) return;
      final seen = _savedOnlineItems.map((item) => _keyFor(item.comic)).toSet();
      setState(() {
        for (final item in page.items) {
          if (seen.add(_keyFor(item.comic))) _savedOnlineItems.add(item);
          if (item.snapshotMissing) {
            _missingSavedSnapshots.add(_keyFor(item.comic));
          }
        }
        _savedOnlineCursor = page.nextCursor;
        retainedOnlineBooks = [
          ...retainedOnlineBooks,
          ...page.items.map((item) => item.comic),
        ];
        _shelfVisibleCount += 10;
      });
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('收藏加载失败，请重试')));
      }
    } finally {
      _savedOnlineLoading = false;
    }
  }

  void _onDiscoveryScroll() {
    if (!_discoveryScroll.hasClients ||
        currentTab != StreetTab.discover ||
        searching ||
        detailComic != null ||
        _discoveryError != null) {
      return;
    }
    if (_discoveryScroll.position.extentAfter < 360) _loadNextDiscoveryPage();
    final position = _discoveryScroll.position;
    final delta = position.pixels - _lastDiscoveryPixels;
    _lastDiscoveryPixels = position.pixels;
    final showTop = _showDiscoveryTop
        ? position.pixels >= 450
        : position.pixels > 520;
    var showSearch = _showDiscoverySearch;
    if (position.pixels <= 180) {
      showSearch = false;
      _towardTopDistance = 0;
      _towardBottomDistance = 0;
    } else if (position.userScrollDirection == ScrollDirection.forward &&
        delta < 0) {
      _towardTopDistance += -delta;
      _towardBottomDistance = 0;
      if (_towardTopDistance >= 28) showSearch = true;
    } else if (position.userScrollDirection == ScrollDirection.reverse &&
        delta > 0) {
      _towardBottomDistance += delta;
      _towardTopDistance = 0;
      if (_towardBottomDistance >= 28) showSearch = false;
    }
    if (_showDiscoveryTop != showTop || _showDiscoverySearch != showSearch) {
      setState(() {
        _showDiscoveryTop = showTop;
        _showDiscoverySearch = showSearch;
      });
    }
  }

  void _onCategoryScroll() {
    if (currentTab != StreetTab.categories ||
        !_categoryScroll.hasClients ||
        searching ||
        detailComic != null) {
      return;
    }
    final position = _categoryScroll.position;
    if (position.extentAfter < 320) _loadMoreCategory();
    final delta = position.pixels - _lastCategoryPixels;
    _lastCategoryPixels = position.pixels;
    final showTop = _showCategoryTop
        ? position.pixels >= 450
        : position.pixels > 520;
    var showSearch = _showCategorySearch;
    if (position.pixels <= 180) {
      showSearch = false;
      _categoryTowardTopDistance = 0;
      _categoryTowardBottomDistance = 0;
    } else if (position.userScrollDirection == ScrollDirection.forward &&
        delta < 0) {
      _categoryTowardTopDistance += -delta;
      _categoryTowardBottomDistance = 0;
      if (_categoryTowardTopDistance >= 28) showSearch = true;
    } else if (position.userScrollDirection == ScrollDirection.reverse &&
        delta > 0) {
      _categoryTowardBottomDistance += delta;
      _categoryTowardTopDistance = 0;
      if (_categoryTowardBottomDistance >= 28) showSearch = false;
    }
    if (showTop != _showCategoryTop || showSearch != _showCategorySearch) {
      setState(() {
        _showCategoryTop = showTop;
        _showCategorySearch = showSearch;
      });
    }
  }

  bool get _categoryHasMore {
    if (categoryTheme != '全部') {
      return !_categoryThemeStarted || _categoryThemeCursor != null;
    }
    if (categorySource != '全部') {
      return _activeSources.containsKey(categorySource) &&
          (!_categorySourceStarted || _categorySourceCursor != null);
    }
    return _activeSources.entries.any(
      (entry) =>
          (categorySource == '全部' || categorySource == entry.key) &&
          _configuredCursors[entry.key] != null,
    );
  }

  String _categorySourceSessionKey(
    String sourceId,
    String sort,
    SourcePublicationStatus status,
  ) => '$sourceId|$sort|${status.name}';

  void _stashCategorySourceSession() {
    if (categorySource == '全部' || categoryTheme != '全部') return;
    final key = _categorySourceSessionKey(
      categorySource,
      categorySort,
      categoryStatus,
    );
    _categorySourceSessions[key] = (
      books: List<Comic>.of(_categorySourceBooks),
      cursor: _categorySourceCursor,
      started: _categorySourceStarted,
    );
    if (_categorySourceSessions.length > 8) {
      _categorySourceSessions.remove(_categorySourceSessions.keys.first);
    }
  }

  void _restoreCategorySourceSession() {
    final saved =
        _categorySourceSessions[_categorySourceSessionKey(
          categorySource,
          categorySort,
          categoryStatus,
        )];
    _categorySourceBooks = List<Comic>.of(saved?.books ?? const []);
    _categorySourceCursor = saved?.cursor;
    _categorySourceStarted = saved?.started ?? false;
  }

  // Readability checks can finish out of order. Keep each page in the source's
  // order while showing confirmed items as soon as they arrive.
  void _insertConfirmedCategoryComic(
    List<Comic> visible,
    List<Comic> pageItems,
    Comic comic,
  ) {
    final pageIndex = pageItems.indexWhere(
      (item) => _keyFor(item) == _keyFor(comic),
    );
    if (pageIndex < 0) return;
    final insertBefore = visible.indexWhere((item) {
      final itemPageIndex = pageItems.indexWhere(
        (candidate) => _keyFor(candidate) == _keyFor(item),
      );
      return itemPageIndex > pageIndex;
    });
    if (insertBefore < 0) {
      visible.add(comic);
    } else {
      visible.insert(insertBefore, comic);
    }
  }

  Future<void> _loadMoreCategory() async {
    final selectedTheme = _categoryThemes
        .where((theme) => theme.label == categoryTheme)
        .firstOrNull;
    if (_categoryLoadingMore || !_categoryHasMore) {
      return;
    }
    final generation = _configuredGeneration;
    final themeGeneration = _categoryThemeGeneration;
    setState(() {
      _categoryLoadingMore = true;
      _categoryLoadError = null;
    });
    try {
      if (selectedTheme != null) {
        final source = _activeSources[selectedTheme.sourceId];
        final page = switch (source) {
          CopyMangaWebSource copy => await copy.themeCatalogPage(
            selectedTheme.slug,
            cursor: _categoryThemeCursor,
            limit: 10,
            sort: categorySort == '最近更新'
                ? SourceCategorySort.recentlyUpdated
                : SourceCategorySort.sourcePopular,
          ),
          ZaimanhuaSource zai => await zai.themeCatalogPage(
            int.parse(selectedTheme.slug),
            cursor: _categoryThemeCursor,
            limit: 10,
            sort: SourceCategorySort.recentlyUpdated,
            publicationStatus: categoryStatus,
          ),
          _ => null,
        };
        if (page == null) return;
        if (!mounted ||
            generation != _configuredGeneration ||
            themeGeneration != _categoryThemeGeneration) {
          return;
        }
        final seen = _categoryThemeBooks.map(_keyFor).toSet();
        final readable = await source!.confirmedReadableComics(
          page.items,
          onChecked: (comic, status) {
            if (status != ComicReadability.readable ||
                !mounted ||
                generation != _configuredGeneration ||
                themeGeneration != _categoryThemeGeneration ||
                !seen.add(_keyFor(comic))) {
              return;
            }
            setState(
              () => _insertConfirmedCategoryComic(
                _categoryThemeBooks,
                page.items,
                comic,
              ),
            );
          },
        );
        if (!mounted ||
            generation != _configuredGeneration ||
            themeGeneration != _categoryThemeGeneration) {
          return;
        }
        setState(() {
          _categoryThemeBooks.addAll(
            readable.where((comic) => seen.add(_keyFor(comic))),
          );
          _categoryThemeCursor = page.nextCursor;
          _categoryThemeStarted = true;
        });
        return;
      }
      if (categorySource != '全部') {
        final source = _activeSources[categorySource];
        if (source == null) return;
        final page =
            source is ZaimanhuaSource &&
                categoryStatus != SourcePublicationStatus.all
            ? await source.publicationCatalogPage(
                cursor: _categorySourceCursor,
                limit: 10,
                publicationStatus: categoryStatus,
              )
            : source is CopyMangaWebSource && categorySort == '来源热门'
            ? await source.categoryCatalogPage(
                cursor: _categorySourceCursor,
                limit: 10,
              )
            : await source.catalogPage(
                cursor: _categorySourceCursor,
                limit: 10,
              );
        if (!mounted ||
            generation != _configuredGeneration ||
            themeGeneration != _categoryThemeGeneration) {
          return;
        }
        final seen = _categorySourceBooks.map(_keyFor).toSet();
        final readable = await source.confirmedReadableComics(
          page.items,
          onChecked: (comic, status) {
            if (status != ComicReadability.readable ||
                !mounted ||
                generation != _configuredGeneration ||
                themeGeneration != _categoryThemeGeneration ||
                !seen.add(_keyFor(comic))) {
              return;
            }
            setState(
              () => _insertConfirmedCategoryComic(
                _categorySourceBooks,
                page.items,
                comic,
              ),
            );
          },
        );
        if (!mounted ||
            generation != _configuredGeneration ||
            themeGeneration != _categoryThemeGeneration) {
          return;
        }
        setState(() {
          _categorySourceBooks.addAll(
            readable.where((comic) => seen.add(_keyFor(comic))),
          );
          _categorySourceCursor = page.nextCursor;
          _categorySourceStarted = true;
        });
        return;
      }
      for (final entry in _activeSources.entries) {
        if (categorySource != '全部' && categorySource != entry.key) {
          continue;
        }
        final cursor = _configuredCursors[entry.key];
        if (cursor == null) continue;
        try {
          final page = await entry.value.catalogPage(cursor: cursor, limit: 10);
          final sourceGeneration = _configuredGeneration;
          final readable = await entry.value.confirmedReadableComics(
            page.items,
            onChecked: (comic, status) {
              if (status != ComicReadability.readable ||
                  !mounted ||
                  sourceGeneration != _configuredGeneration ||
                  !identical(_activeSources[entry.key], entry.value)) {
                return;
              }
              setState(() => _appendConfiguredBooks(entry.key, [comic]));
              _onDiscoverySourceChanged();
            },
          );
          if (!mounted ||
              generation != _configuredGeneration ||
              !identical(_activeSources[entry.key], entry.value)) {
            return;
          }
          setState(() {
            _appendConfiguredBooks(entry.key, readable);
            _configuredCursors[entry.key] = page.nextCursor;
          });
          _onDiscoverySourceChanged();
          break;
        } catch (_) {
          continue;
        }
      }
    } catch (_) {
      if (mounted &&
          generation == _configuredGeneration &&
          themeGeneration == _categoryThemeGeneration) {
        setState(() => _categoryLoadError = '更多漫画加载失败，请重试。');
      }
    } finally {
      if (mounted &&
          generation == _configuredGeneration &&
          themeGeneration == _categoryThemeGeneration) {
        setState(() => _categoryLoadingMore = false);
      }
    }
  }

  Future<void> _loadCategoryThemes() async {
    final generation = _configuredGeneration;
    setState(() => _categoryThemesLoading = true);
    final sources = _activeSources.values.toList();
    final bySource = <String, List<CategoryThemeOption>>{};
    await Future.wait(
      sources.map((source) async {
        try {
          final options = <CategoryThemeOption>[];
          if (source is CopyMangaWebSource) {
            final themes = await source.themes();
            for (final theme in themes) {
              options.add(
                CategoryThemeOption(
                  source.id,
                  theme.slug,
                  '${source.name} · ${theme.name}',
                ),
              );
            }
          } else if (source is ZaimanhuaSource) {
            for (final theme in ZaimanhuaSource.verifiedThemes) {
              options.add(
                CategoryThemeOption(
                  source.id,
                  '${theme.id}',
                  '${source.name} · ${theme.name}',
                ),
              );
            }
          }
          bySource[source.id] = options;
        } catch (_) {
          // The catalogue remains usable when the optional tag endpoint fails.
        }
        if (!mounted || generation != _configuredGeneration) return;
        setState(() {
          _categoryOriginalThemes = [
            for (final item in sources) ...?bySource[item.id],
          ];
          _categoryThemes = _categoryOriginalThemes;
        });
      }),
    );
    if (!mounted || generation != _configuredGeneration) return;
    setState(() => _categoryThemesLoading = false);
    unawaited(_loadCategoryThemeCoverage(generation));
  }

  Future<void> _loadCategoryThemeCoverage(int generation) async {
    final coverage = <String, int>{};
    await Future.wait(
      _activeSources.values.map((source) async {
        try {
          if (source is CopyMangaWebSource) {
            final values = await source.popularThemeCoverage();
            for (final entry in values.entries) {
              coverage['${source.id}:${entry.key}'] = entry.value;
            }
          } else if (source is ZaimanhuaSource) {
            final values = await source.dailyChartThemeCoverage();
            for (final entry in values.entries) {
              coverage['${source.id}:${entry.key}'] = entry.value;
            }
          }
        } catch (_) {
          // A missing chart keeps the source's original theme order.
        }
      }),
    );
    if (!mounted || generation != _configuredGeneration) return;
    _categoryThemeCoverage = coverage;
    await _reorderCategoryThemes();
  }

  Future<void> _reorderCategoryThemes() async {
    final generation = ++_themeOrderGeneration;
    final ordered = <CategoryThemeOption>[];
    final database = store;
    for (final sourceId
        in _categoryOriginalThemes.map((theme) => theme.sourceId).toSet()) {
      final sourceThemes = _categoryOriginalThemes
          .where((theme) => theme.sourceId == sourceId)
          .toList();
      final sourceCoverage = {
        for (final theme in sourceThemes)
          theme.slug: _categoryThemeCoverage['$sourceId:${theme.slug}'] ?? 0,
      };
      if (database != null) {
        try {
          ordered.addAll(
            await orderSourceThemes(
              sourceThemes,
              sourceId: sourceId,
              slugOf: (theme) => theme.slug,
              database: database,
              chartCoverage: sourceCoverage,
            ),
          );
          continue;
        } catch (_) {
          // Keep the source's order if local preference storage is unavailable.
        }
      }
      ordered.addAll(sourceThemes);
    }
    if (mounted && generation == _themeOrderGeneration) {
      setState(() => _categoryThemes = ordered);
    }
  }

  List<CategoryThemeOption> get _visibleCategoryThemes => _categoryThemes
      .where(
        (theme) => categorySource == '全部' || theme.sourceId == categorySource,
      )
      .toList();

  void _chooseCategoryTheme(String value) {
    if (value == categoryTheme) return;
    _stashCategorySourceSession();
    final selected = _categoryThemes
        .where((theme) => theme.label == value)
        .firstOrNull;
    setState(() {
      categoryTheme = value;
      _categoryThemeBooks = [];
      _categoryThemeCursor = null;
      _categoryThemeStarted = false;
      _categoryLoadError = null;
      _categoryLoadingMore = false;
      ++_categoryThemeGeneration;
      if (selected != null) {
        categorySource = selected.sourceId;
      }
      categorySort = _categorySortOptions.first;
      _restoreCategorySourceSession();
    });
    if (selected != null) {
      final database = store;
      if (database != null) {
        unawaited(
          database
              .recordThemeSelection(selected.sourceId, selected.slug)
              .then((_) => _reorderCategoryThemes())
              .catchError((Object _) {}),
        );
      }
    }
    if (value != '全部' || !_categorySourceStarted) _loadMoreCategory();
  }

  void _chooseCategorySort(String value) {
    if (value == categorySort) return;
    _stashCategorySourceSession();
    setState(() {
      categorySort = value;
      _categoryThemeBooks = [];
      _categoryThemeCursor = null;
      _categoryThemeStarted = false;
      _restoreCategorySourceSession();
      _categoryLoadError = null;
      _categoryLoadingMore = false;
      ++_categoryThemeGeneration;
    });
    if (categoryTheme != '全部' || !_categorySourceStarted) _loadMoreCategory();
  }

  void _chooseCategoryStatus(String value) {
    final next = switch (value) {
      '连载中' => SourcePublicationStatus.ongoing,
      '已完结' => SourcePublicationStatus.completed,
      _ => SourcePublicationStatus.all,
    };
    if (next == categoryStatus) return;
    _stashCategorySourceSession();
    setState(() {
      categoryStatus = next;
      _categoryThemeBooks = [];
      _categoryThemeCursor = null;
      _categoryThemeStarted = false;
      _restoreCategorySourceSession();
      _categoryLoadError = null;
      _categoryLoadingMore = false;
      ++_categoryThemeGeneration;
    });
    if (categoryTheme != '全部' || !_categorySourceStarted) _loadMoreCategory();
  }

  List<String> get _categorySortOptions {
    final source = _activeSources[categorySource];
    if (source is CopyMangaWebSource) {
      return const ['来源热门', '最近更新'];
    }
    if (source is ZaimanhuaSource) {
      return const ['最近更新'];
    }
    return const ['来源顺序'];
  }

  List<DiscoveryFeedItem> _currentDiscoveryCandidates() =>
      discoverableOnlineComics(
        _featuredConfiguredBooks,
        sourceConfigs,
      ).map(DiscoveryFeedItem.new).toList();

  List<Comic> get _featuredConfiguredBooks {
    final domesticSourceIds = sourceConfigs
        .where((config) => config.type == ConfiguredSourceType.dm5Domestic)
        .map((config) => config.id)
        .toSet();
    final domestic = <Comic>[];
    final other = <Comic>[];
    for (final comic in configuredBooks) {
      (domesticSourceIds.contains(comic.sourceId) ? domestic : other).add(
        comic,
      );
    }
    return [...domestic, ...other];
  }

  Future<DiscoveryFeedBatch> _localDiscoveryPage(String? _, int limit) async {
    final seen = _discoveryItems.map((item) => item.key).toSet();
    var unseen = _currentDiscoveryCandidates()
        .where((item) => !seen.contains(item.key))
        .toList();
    if (unseen.length < limit) {
      for (final entry in _activeSources.entries) {
        final cursor = _configuredCursors[entry.key];
        if (cursor == null) continue;
        try {
          final result = await entry.value.catalogPage(
            cursor: cursor,
            limit: limit - unseen.length,
          );
          final sourceGeneration = _configuredGeneration;
          final readable = await entry.value.confirmedReadableComics(
            result.items,
            onChecked: (comic, status) {
              if (status != ComicReadability.readable ||
                  !mounted ||
                  sourceGeneration != _configuredGeneration ||
                  !identical(_activeSources[entry.key], entry.value)) {
                return;
              }
              setState(() => _appendConfiguredBooks(entry.key, [comic]));
              _onDiscoverySourceChanged();
            },
          );
          if (!mounted ||
              sourceGeneration != _configuredGeneration ||
              !identical(_activeSources[entry.key], entry.value)) {
            continue;
          }
          _configuredCursors[entry.key] = result.nextCursor;
          _appendConfiguredBooks(entry.key, readable);
          unseen = _currentDiscoveryCandidates()
              .where((item) => !seen.contains(item.key))
              .toList();
          if (unseen.length >= limit) break;
        } catch (_) {
          continue;
        }
      }
    }
    final page = unseen.take(limit).toList();
    final hasMore =
        unseen.length > limit ||
        _configuredCursors.values.any((cursor) => cursor != null);
    return DiscoveryFeedBatch(
      page,
      hasMore
          ? '${_discoveryItems.length + page.length}:${_configuredCursors.entries.map((entry) => '${entry.key}=${entry.value}').join('|')}'
          : null,
    );
  }

  Future<void> _loadNextDiscoveryPage() async {
    if (_discoveryLoading || _discoveryEnd || !mounted) return;
    final generation = _discoveryGeneration;
    setState(() {
      _discoveryLoading = true;
      _discoveryError = null;
    });
    try {
      const limit = 10;
      final batch =
          await (widget.discoveryPageLoader?.call(_discoveryCursor, limit) ??
              _localDiscoveryPage(_discoveryCursor, limit));
      if (batch.items.length > limit) {
        throw StateError('A discovery page exceeded the 10 item limit.');
      }
      if (!mounted || generation != _discoveryGeneration) return;
      final seen = _discoveryItems.map((item) => item.key).toSet();
      final unique = <DiscoveryFeedItem>[];
      for (final item in batch.items) {
        if (seen.add(item.key)) unique.add(item);
      }
      setState(() {
        _discoveryItems.addAll(unique);
        _discoveryEnd =
            batch.nextCursor == null || batch.nextCursor == _discoveryCursor;
        _discoveryCursor = batch.nextCursor;
        _discoveryLoading = false;
      });
    } catch (_) {
      if (!mounted || generation != _discoveryGeneration) return;
      setState(() {
        _discoveryError = '漫画列表加载失败，请重试。';
        _discoveryLoading = false;
      });
    } finally {
      if (mounted &&
          generation == _discoveryGeneration &&
          _discoverySourceDirty) {
        _discoverySourceDirty = false;
        _onDiscoverySourceChanged();
      }
    }
  }

  void _onDiscoverySourceChanged() {
    if (widget.discoveryPageLoader != null || !mounted) return;
    if (_discoveryLoading) {
      _discoverySourceDirty = true;
      return;
    }
    final seen = _discoveryItems.map((item) => item.key).toSet();
    if (_currentDiscoveryCandidates().every(
      (item) => seen.contains(item.key),
    )) {
      return;
    }
    setState(() => _discoveryEnd = false);
    _loadNextDiscoveryPage();
  }

  void _resetDiscoveryFeed() {
    ++_discoveryGeneration;
    setState(() {
      _discoveryItems.clear();
      _discoveryCursor = null;
      _discoveryError = null;
      _discoveryEnd = false;
      _discoveryLoading = false;
    });
    _loadNextDiscoveryPage();
  }

  MangaSource _sourceFor(Comic comic) => comic.sourceId == 'local-zip'
      ? local!
      : comic.sourceId == remote.id
      ? remote
      : _activeSources[comic.sourceId] ?? (throw StateError('来源已停用或配置已删除'));
  String _keyFor(Comic comic) => '${comic.sourceId}:${comic.id}';
  String _sourceLabel(Comic comic) => comic.sourceId == 'local-zip'
      ? '本地 ZIP / CBZ'
      : comic.sourceId == 'peppercarrot-ja'
      ? '法国原创 · 官方日文译本'
      : sourceConfigs
                .where((config) => config.id == comic.sourceId)
                .map((config) => config.displayName)
                .firstOrNull ??
            comic.sourceId;
  String _progressKey(Comic comic, String suffix) =>
      'paopao:progress:${_keyFor(comic)}:$suffix';
  String? _progressChapter(Comic comic) => _storeStateReady
      ? _positions[_keyFor(comic)]?.chapterId
      : prefs?.getString(_progressKey(comic, 'chapter'));
  int _progressPage(Comic comic) => _storeStateReady
      ? _positions[_keyFor(comic)]?.pageIndex ?? 0
      : prefs?.getInt(_progressKey(comic, 'page')) ?? 0;
  int _progressTime(Comic comic) => _storeStateReady
      ? _positions[_keyFor(comic)]?.updatedAt ?? 0
      : prefs?.getInt(_progressKey(comic, 'time')) ?? 0;
  List<Comic> get allReal {
    final seen = <String>{};
    return [
      ...localBooks,
      ...configuredBooks,
      ...remoteBooks,
      ...retainedOnlineBooks,
    ].where((comic) => seen.add(_keyFor(comic))).toList();
  }

  void _persistOnlineComic(Comic comic) {
    if (comic.sourceId == 'local-zip') return;
    final database = store;
    if (database == null) return;
    unawaited(database.saveOnlineComic(comic).catchError((_) {}));
  }

  void _appendConfiguredBooks(String sourceId, Iterable<Comic> incoming) {
    final books = _configuredBooksBySource.putIfAbsent(sourceId, () => []);
    final updated = appendConfirmedOnlineComics(configuredBooks, incoming);
    final added = updated.skip(configuredBooks.length).toList();
    books.addAll(added);
    configuredBooks = updated;
    for (final comic in added) {
      _persistOnlineComic(comic);
    }
  }

  List<Comic> get recentBooks =>
      allReal.where((b) => _progressChapter(b) != null).toList()
        ..sort((a, b) => _progressTime(b).compareTo(_progressTime(a)));

  List<Comic> get _savedShelfBooks => !_storeStateReady
      ? allReal.where(_isSaved).toList()
      : [
          ...localBooks.where(_isSaved),
          ..._savedOnlineItems.map((item) => item.comic),
        ];

  String _shelfProgressLabel(Comic comic) {
    if (_progressChapter(comic) == null) return '尚未开始阅读';
    final chapterNumber = _positions[_keyFor(comic)]?.chapterNumber;
    final page = _progressPage(comic) + 1;
    return chapterNumber == null
        ? '从第 $page 页继续'
        : '第 $chapterNumber 章 · 第 $page 页';
  }

  bool _isSaved(Comic comic) => _storeStateReady
      ? _savedKeys.contains(_keyFor(comic))
      : (prefs?.getStringList('paopao:saved') ?? []).contains(_keyFor(comic));

  Future<void> _refreshStoreState() async {
    final database = store;
    if (database == null) {
      if (mounted) {
        setState(() {
          _storeLoading = false;
          _storeError = '本机书架暂时无法读取';
        });
      }
      return;
    }
    final generation = ++_storeRefreshGeneration;
    if (mounted) setState(() => _storeLoading = true);
    List<({Comic comic, ReaderPosition position})> recentOnline;
    final positions = <String, ReaderPosition>{};
    try {
      recentOnline = await database.recentOnlineComics();
      for (final entry in recentOnline) {
        positions[_keyFor(entry.comic)] = entry.position;
      }
      for (final comic in [...localBooks, ...configuredBooks, ...remoteBooks]) {
        if (positions.containsKey(_keyFor(comic))) continue;
        try {
          final position = await database.readPosition(
            comic.sourceId,
            comic.id,
          );
          if (position != null) positions[_keyFor(comic)] = position;
        } catch (error) {
          debugPrint('Paopao shelf position read failed: $error');
        }
      }
      if (!mounted || generation != _storeRefreshGeneration) return;
      final retained = <Comic>[];
      final retainedKeys = <String>{};
      for (final comic in [
        ...retainedOnlineBooks,
        ...recentOnline.map((entry) => entry.comic),
      ]) {
        if (retainedKeys.add(_keyFor(comic))) retained.add(comic);
      }
      setState(() {
        retainedOnlineBooks = retained;
        _positions
          ..clear()
          ..addAll(positions);
        _storeStateReady = true;
        _storeError = null;
      });
    } catch (error) {
      debugPrint('Paopao shelf progress restore failed: $error');
      if (mounted && generation == _storeRefreshGeneration) {
        setState(() {
          _storeLoading = false;
          _storeError = '本机阅读记录暂时无法读取';
        });
      }
      return;
    }

    try {
      final saved = await database.savedComicKeys();
      final searches = await database.recentSearches();
      final mode = await database.readDefaultMode();
      final savedPage = await database.savedOnlineComicPage(limit: 10);
      if (!mounted || generation != _storeRefreshGeneration) return;
      final retained = <Comic>[];
      final retainedKeys = <String>{};
      for (final comic in [
        ...savedPage.items.map((item) => item.comic),
        ..._savedOnlineItems
            .where((item) => saved.contains(_keyFor(item.comic)))
            .map((item) => item.comic),
        ...recentOnline.map((entry) => entry.comic),
      ]) {
        if (retainedKeys.add(_keyFor(comic))) retained.add(comic);
      }
      setState(() {
        final loaded = <String, SavedOnlineComicItem>{
          for (final item in _savedOnlineItems)
            if (saved.contains(_keyFor(item.comic))) _keyFor(item.comic): item,
        };
        for (final item in savedPage.items) {
          loaded[_keyFor(item.comic)] = item;
        }
        _savedOnlineItems = loaded.values.toList()
          ..sort((a, b) {
            final byTime = b.savedAt.compareTo(a.savedAt);
            if (byTime != 0) return byTime;
            final bySource = a.comic.sourceId.compareTo(b.comic.sourceId);
            return bySource != 0 ? bySource : a.comic.id.compareTo(b.comic.id);
          });
        _missingSavedSnapshots = {
          for (final item in _savedOnlineItems)
            if (item.snapshotMissing) _keyFor(item.comic),
        };
        _savedOnlineCursor = savedPage.nextCursor;
        retainedOnlineBooks = retained;
        _savedKeys = saved.toSet();
        _searches = searches;
        _defaultMode = mode;
        _storeLoading = false;
        _storeError = null;
      });
    } catch (error) {
      debugPrint('Paopao shelf saved-page restore failed: $error');
      if (mounted && generation == _storeRefreshGeneration) {
        setState(() {
          _storeLoading = false;
          _storeError = '收藏列表暂时无法完整读取';
        });
      }
    }
  }

  Future<void> _toggleSaved(Comic comic) async {
    final database = store;
    final shouldSave = !_isSaved(comic);
    if (database != null) {
      try {
        if (shouldSave && comic.sourceId != 'local-zip') {
          await database.saveOnlineComic(comic);
        }
        await database.setSaved(comic.sourceId, comic.id, shouldSave);
        await _refreshStoreState();
        return;
      } catch (_) {
        // Existing preference data remains available as a fallback.
        if (mounted) setState(() => _storeStateReady = false);
      }
    }
    final saved = (prefs?.getStringList('paopao:saved') ?? []).toList();
    saved.remove(_keyFor(comic));
    if (shouldSave) saved.add(_keyFor(comic));
    await prefs?.setStringList('paopao:saved', saved);
    if (mounted) setState(() {});
  }

  Future<void> _removeSavedFromShelf(Comic comic) async {
    final confirmed = await _confirmLocalDelete(
      '移除《${comic.title}》的收藏？',
      '只移除收藏标记，不删除漫画或阅读进度。',
      confirmLabel: '移除',
    );
    if (!confirmed || !mounted) return;
    final database = store;
    try {
      if (database != null) {
        await database.setSaved(comic.sourceId, comic.id, false);
      } else if (widget.savedBooksForTest == null) {
        final saved = (prefs?.getStringList('paopao:saved') ?? []).toList();
        saved.remove(_keyFor(comic));
        await prefs?.setStringList('paopao:saved', saved);
      }
      if (!mounted) return;
      setState(() {
        _savedKeys.remove(_keyFor(comic));
        _savedOnlineItems.removeWhere(
          (item) => _keyFor(item.comic) == _keyFor(comic),
        );
        _missingSavedSnapshots.remove(_keyFor(comic));
      });
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('移除收藏失败，请重试')));
    }
  }

  Future<void> _openDetail(Comic comic) async {
    if (_missingSavedSnapshots.contains(_keyFor(comic))) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('收藏记录仍在本机；请先连接内容源以恢复作品详情')));
      return;
    }
    _searchDebounce?.cancel();
    FocusManager.instance.primaryFocus?.unfocus();
    _detailOriginSearch = searching;
    if (searching && _searchScroll.hasClients) {
      _searchReturnOffset = _searchScroll.offset;
    }
    if (currentTab == StreetTab.discover && _discoveryScroll.hasClients) {
      _discoveryReturnOffset = _discoveryScroll.offset;
    }
    if (currentTab == StreetTab.categories && _categoryScroll.hasClients) {
      _categoryReturnOffset = _categoryScroll.offset;
    }
    if (currentTab == StreetTab.shelf && _shelfScroll.hasClients) {
      _shelfReturnOffset = _shelfScroll.offset;
    }
    final token = ++loadToken;
    setState(() {
      detailComic = comic;
      searching = false;
      sourcesOpen = false;
      creditsOpen = false;
      aboutOpen = false;
      disclaimerOpen = false;
      preferencesOpen = false;
      chapters = [];
      chapterError = null;
      loadingChapters = true;
      attributionLoading = false;
      attributionError = null;
      attributionChapterId = null;
    });
    try {
      final source = _sourceFor(comic);
      if (source is ConfiguredOnlineSource) {
        final full = await source.detail(comic);
        if (!mounted || token != loadToken) return;
        _persistOnlineComic(full);
        setState(() => detailComic = full);
      }
      final loaded = await source.chapters(comic);
      if (mounted && token == loadToken) {
        setState(() {
          chapters = loaded;
          loadingChapters = false;
        });
        if (comic.sourceId == 'peppercarrot-ja') {
          _loadCurrentAttribution(comic, loaded, token);
        }
      }
    } catch (e) {
      if (mounted && token == loadToken) {
        setState(() {
          chapterError = '$e';
          loadingChapters = false;
        });
      }
    }
  }

  Future<void> _loadCurrentAttribution(
    Comic comic,
    List<Chapter> available,
    int token,
  ) async {
    if (available.isEmpty) return;
    final saved = _progressChapter(comic);
    final chapter = available.firstWhere(
      (item) => item.id == saved,
      orElse: () => available.first,
    );
    setState(() {
      attributionChapterId = chapter.id;
      attributionLoading = true;
      attributionError = null;
    });
    try {
      await remote.pages(comic, chapter);
      if (mounted && token == loadToken && attributionChapterId == chapter.id) {
        setState(() => attributionLoading = false);
      }
    } catch (_) {
      if (mounted && token == loadToken && attributionChapterId == chapter.id) {
        setState(() {
          attributionLoading = false;
          attributionError = '本章署名待核实，可查看原章。';
        });
      }
    }
  }

  Future<void> _read(Chapter chapter, {int initialPage = 0}) async {
    final comic = detailComic;
    if (comic == null) return;
    final database = store;
    if (initialPage == 0 && _progressChapter(comic) == chapter.id) {
      initialPage = _progressPage(comic);
    }
    if (!mounted) return;
    final result = await widget.readerLauncher(
      context,
      _sourceFor(comic),
      comic,
      chapters,
      chapter,
      prefs,
      initialPage,
      database,
    );
    if (!mounted) return;
    await _loadReaderPreferences();
    await _refreshStoreState();
    if (!mounted) return;
    setState(() {});
    if (result == null &&
        comic.sourceId == 'peppercarrot-ja' &&
        chapters.isNotEmpty) {
      _loadCurrentAttribution(comic, chapters, loadToken);
    }
    if (result == 'local-zip') {
      _selectTab(StreetTab.shelf);
    } else if (result == 'peppercarrot-ja') {
      _selectTab(StreetTab.discover);
    }
  }

  Future<void> _continue(Comic comic) async {
    await _refreshStoreState();
    await _openDetail(comic);
    if (!mounted || chapters.isEmpty) return;
    final target = resumeTarget(
      chapters,
      _progressChapter(comic),
      _progressPage(comic),
    );
    await _read(target.chapter, initialPage: target.page);
  }

  Future<void> _resumeFromHome(Comic comic) async {
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      if (comic.sourceId != 'local-zip' &&
          comic.sourceId != remote.id &&
          !_activeSources.containsKey(comic.sourceId)) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('来源已停用，请到内容源管理启用后继续阅读。')));
        return;
      }
      await _refreshStoreState();
      final source = _sourceFor(comic);
      final available = await source.chapters(comic);
      if (!mounted || available.isEmpty) return;
      final target = resumeTarget(
        available,
        _progressChapter(comic),
        _progressPage(comic),
      );
      await widget.readerLauncher(
        context,
        source,
        comic,
        available,
        target.chapter,
        prefs,
        target.page,
        store,
      );
      if (!mounted) return;
      await _refreshStoreState();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('继续阅读暂时无法打开，请稍后重试。')));
    }
  }

  void _selectTab(StreetTab tab) {
    _searchDebounce?.cancel();
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      currentTab = tab;
      searching = false;
      preferencesOpen = false;
      sourcesOpen = false;
      creditsOpen = false;
      aboutOpen = false;
      disclaimerOpen = false;
      detailComic = null;
    });
    if (tab == StreetTab.categories) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            _categoryScroll.hasClients &&
            _categoryScroll.position.extentAfter < 320) {
          _loadMoreCategory();
        }
      });
    }
    if (tab == StreetTab.ranking) {
      final id = _rankingSelectedSourceId ?? _rankableSourceIds.firstOrNull;
      if (id != null && !_rankingStarted.contains(id)) {
        unawaited(_loadNextRankingPage(id));
      }
    }
  }

  List<String> get _rankableSourceIds => [
    for (final config in sourceConfigs)
      if (config.enabled &&
          _activeSources.containsKey(config.id) &&
          {
            ConfiguredSourceType.copyMangaWeb,
            ConfiguredSourceType.zaimanhua,
            ConfiguredSourceType.dm5,
            ConfiguredSourceType.dm5Domestic,
            ConfiguredSourceType.guazi,
          }.contains(config.type))
        config.id,
  ];

  void _resetRanking() {
    ++_rankingGeneration;
    _rankingBySource.clear();
    _rankingCursors.clear();
    _rankingStarted.clear();
    _rankingLoading.clear();
    _rankingErrors.clear();
    if (!_rankableSourceIds.contains(_rankingSelectedSourceId)) {
      _rankingSelectedSourceId = _rankableSourceIds.firstOrNull;
    }
    if (currentTab == StreetTab.ranking && _rankingSelectedSourceId != null) {
      unawaited(_loadNextRankingPage(_rankingSelectedSourceId!));
    }
  }

  Future<void> _loadNextRankingPage(String id) async {
    final source = _activeSources[id];
    if (source == null ||
        _rankingLoading.contains(id) ||
        (_rankingStarted.contains(id) && _rankingCursors[id] == null)) {
      return;
    }
    final generation = _rankingGeneration;
    final cursor = _rankingCursors[id];
    setState(() {
      _rankingLoading.add(id);
      _rankingErrors.remove(id);
    });
    try {
      final page = await source.rankPage(cursor: cursor, limit: 10);
      final readable = await source.confirmedReadableComics(
        page.items.map((item) => item.comic),
      );
      if (!mounted ||
          generation != _rankingGeneration ||
          !identical(_activeSources[id], source)) {
        return;
      }
      final readableIds = readable.map((comic) => comic.id).toSet();
      final previous = _rankingBySource[id] ?? const <CopyPopularItem>[];
      if (previous.length >= 50) return;
      final seen = previous.map((item) => item.comic.id).toSet();
      final additions = <CopyPopularItem>[
        for (final item in page.items)
          if (readableIds.contains(item.comic.id) && seen.add(item.comic.id))
            CopyPopularItem(
              comic: item.comic,
              rank: item.rank,
              popularity: item.sourceValue,
              author: item.author,
              tags: item.tags,
            ),
      ];
      setState(() {
        _rankingBySource[id] = [
          ...previous,
          ...additions.take(50 - previous.length),
        ];
        _rankingCursors[id] = _rankingBySource[id]!.length >= 50
            ? null
            : page.nextCursor;
        _rankingStarted.add(id);
      });
    } catch (_) {
      if (mounted && generation == _rankingGeneration) {
        setState(() => _rankingErrors[id] = '榜单加载失败，请重试');
      }
    } finally {
      if (mounted && generation == _rankingGeneration) {
        setState(() => _rankingLoading.remove(id));
      }
    }
  }

  void _openSearch() {
    if (currentTab == StreetTab.discover && _discoveryScroll.hasClients) {
      _discoveryReturnOffset = _discoveryScroll.offset;
    }
    if (currentTab == StreetTab.categories && _categoryScroll.hasClients) {
      _categoryReturnOffset = _categoryScroll.offset;
    }
    if (currentTab == StreetTab.shelf && _shelfScroll.hasClients) {
      _shelfReturnOffset = _shelfScroll.offset;
    }
    search.clear();
    searchSource = '全部';
    setState(() {
      searching = true;
      preferencesOpen = false;
      sourcesOpen = false;
      creditsOpen = false;
      aboutOpen = false;
      disclaimerOpen = false;
      detailComic = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) searchFocus.requestFocus();
    });
  }

  void _back() {
    if (disclaimerOpen) {
      setState(() {
        disclaimerOpen = false;
        aboutOpen = true;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_aboutScroll.hasClients) return;
        _aboutScroll.jumpTo(
          _aboutReturnOffset.clamp(0, _aboutScroll.position.maxScrollExtent),
        );
      });
      return;
    }
    if (creditsOpen && _creditsReturnToAbout) {
      setState(() {
        creditsOpen = false;
        aboutOpen = true;
        _creditsReturnToAbout = false;
      });
      return;
    }
    if (aboutOpen) {
      setState(() {
        aboutOpen = false;
        preferencesOpen = _aboutReturnToPreferences;
      });
      return;
    }
    _searchDebounce?.cancel();
    FocusManager.instance.primaryFocus?.unfocus();
    final restoreSearch = detailComic != null && _detailOriginSearch;
    setState(() {
      detailComic = null;
      searching = restoreSearch;
      preferencesOpen = false;
      sourcesOpen = false;
      creditsOpen = false;
      aboutOpen = false;
      disclaimerOpen = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final controller = restoreSearch
          ? _searchScroll
          : currentTab == StreetTab.categories
          ? _categoryScroll
          : currentTab == StreetTab.shelf
          ? _shelfScroll
          : _discoveryScroll;
      final offset = restoreSearch
          ? _searchReturnOffset
          : currentTab == StreetTab.categories
          ? _categoryReturnOffset
          : currentTab == StreetTab.shelf
          ? _shelfReturnOffset
          : _discoveryReturnOffset;
      if (!controller.hasClients) return;
      if (controller == _shelfScroll) {
        controller.jumpTo(offset);
      } else {
        controller.jumpTo(offset.clamp(0, controller.position.maxScrollExtent));
      }
    });
  }

  Future<void> _importZip() async {
    if (importing || local == null) return;
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['zip', 'cbz'],
      );
      if (file == null || !mounted) return;
      final controller = TextEditingController(
        text: file.name.replaceFirst(
          RegExp(r'\.(zip|cbz)$', caseSensitive: false),
          '',
        ),
      );
      final title = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('导入本地漫画'),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLength: 100,
            decoration: InputDecoration(labelText: '漫画名称'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, controller.text.trim()),
              child: Text('导入'),
            ),
          ],
        ),
      );
      controller.dispose();
      if (title == null || title.isEmpty || !mounted) return;
      setState(() {
        importing = true;
        localError = null;
      });
      final cached = File(
        '${(await getTemporaryDirectory()).path}/paopao-${DateTime.now().microsecondsSinceEpoch}.zip',
      );
      try {
        final size = await file.length();
        if (size != null && size > 200 * 1024 * 1024) {
          throw const FormatException('ZIP 超过 200 MB');
        }
        final sink = cached.openWrite();
        var bytes = 0;
        try {
          await for (final chunk in file.readAsByteStream()) {
            bytes += chunk.length;
            if (bytes > 200 * 1024 * 1024) {
              throw const FormatException('ZIP 超过 200 MB');
            }
            sink.add(chunk);
          }
        } finally {
          await sink.close();
        }
        final comic = await local!.importZip(cached.path, title);
        await _loadLocal();
        if (mounted) await _openDetail(comic);
      } finally {
        if (await cached.exists()) await cached.delete();
      }
    } catch (e) {
      if (mounted) setState(() => localError = '导入失败：$e');
    } finally {
      if (mounted) setState(() => importing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final overlay =
        searching ||
        detailComic != null ||
        preferencesOpen ||
        sourcesOpen ||
        creditsOpen ||
        aboutOpen ||
        disclaimerOpen;
    final pageKey = disclaimerOpen
        ? 'disclaimer'
        : aboutOpen
        ? 'about'
        : sourcesOpen
        ? 'sources'
        : creditsOpen
        ? 'credits'
        : preferencesOpen
        ? 'preferences'
        : searching
        ? 'search'
        : detailComic != null
        ? 'comic:${_keyFor(detailComic!)}'
        : 'tab:${currentTab.name}';
    return PopScope(
      canPop: !overlay,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && overlay) _back();
      },
      child: Scaffold(
        backgroundColor: StreetColor.canvas,
        body: SafeArea(
          bottom: overlay,
          child: BubblePageSwap(
            milliseconds: overlay ? 220 : 180,
            rise: overlay ? 12 : 6,
            child: KeyedSubtree(
              key: ValueKey(pageKey),
              child: StreetBackdrop(
                variant: overlay
                    ? (searching
                          ? 5
                          : preferencesOpen ||
                                sourcesOpen ||
                                creditsOpen ||
                                aboutOpen ||
                                disclaimerOpen
                          ? 7
                          : 6)
                    : currentTab.index,
                child: overlay
                    ? disclaimerOpen
                          ? _disclaimerPage()
                          : aboutOpen
                          ? _aboutPage()
                          : sourcesOpen
                          ? _sourcesPage()
                          : creditsOpen
                          ? _creditsPage()
                          : preferencesOpen
                          ? _preferencesPage()
                          : searching
                          ? _searchPage()
                          : _detailPage()
                    : switch (currentTab) {
                        StreetTab.discover => _discoverPage(),
                        StreetTab.categories => _categoriesPage(),
                        StreetTab.ranking => _rankingPage(),
                        StreetTab.shelf => _shelfPage(),
                        StreetTab.mine => _minePage(),
                      },
              ),
            ),
          ),
        ),
        bottomNavigationBar: overlay
            ? null
            : StreetNavBar(current: currentTab, onSelect: _selectTab),
      ),
    );
  }

  Widget _pageList(
    List<Widget> children, {
    bool refresh = false,
    ScrollController? controller,
  }) {
    final list = ListView(
      controller: controller,
      padding: const EdgeInsets.fromLTRB(16, 17, 16, 96),
      children: children,
    );
    return refresh ? RefreshIndicator(onRefresh: _refresh, child: list) : list;
  }

  Widget _discoverySearch() => Semantics(
    button: true,
    label: '搜索作品、作者',
    child: InkWell(
      onTap: _openSearch,
      borderRadius: BorderRadius.circular(28),
      child: Container(
        constraints: BoxConstraints(minHeight: 44),
        padding: const EdgeInsets.fromLTRB(8, 5, 8, 5),
        decoration: BoxDecoration(
          color: StreetTheme.isLight
              ? StreetColor.panel
              : const Color(0xff193a25),
          borderRadius: BorderRadius.circular(28),
          border: Border.all(color: StreetColor.acid, width: 1.4),
          boxShadow: [
            BoxShadow(
              color: StreetColor.acid.withValues(alpha: 0.1),
              blurRadius: 13,
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: StreetColor.acid.withValues(alpha: 0.14),
              ),
              child: Icon(
                Icons.search_rounded,
                color: StreetColor.acid,
                size: 19,
              ),
            ),
            SizedBox(width: 5),
            Text(
              '搜作品、作者',
              style: TextStyle(
                color: StreetColor.paper,
                fontSize: 12,
                fontWeight: FontWeight.w800,
              ),
            ),
            SizedBox(width: 7),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              decoration: BoxDecoration(
                color: StreetColor.warm,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '搜',
                style: TextStyle(
                  color: StreetColor.reader,
                  fontSize: 10,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _heroCarousel() => DiscoveryHeroCarousel(
    comics: discoverableOnlineComics(
      _featuredConfiguredBooks,
      sourceConfigs,
    ).take(5).toList(),
    onOpen: _openDetail,
    loading: _configuredLoadingSources.isNotEmpty && configuredBooks.isEmpty,
    onRetry: _loadConfiguredBooks,
    sourceNames: {
      for (final config in sourceConfigs) config.id: config.displayName,
    },
  );

  Widget _rankingPage() {
    final ids = _rankableSourceIds;
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification is ScrollUpdateNotification &&
            notification.dragDetails != null &&
            notification.scrollDelta != null &&
            notification.scrollDelta! > 0 &&
            notification.metrics.extentAfter < 300) {
          final id = _rankingSelectedSourceId ?? ids.firstOrNull;
          if (id != null && !_rankingErrors.containsKey(id)) {
            unawaited(_loadNextRankingPage(id));
          }
        }
        return false;
      },
      child: _pageList(
        [
          const SizedBox(height: 4),
          if (ids.isNotEmpty)
            RankingShowcase(
              rankings: _rankingBySource,
              sourceIds: ids,
              loadingSourceIds: _rankingLoading,
              sourceErrors: _rankingErrors,
              hasMoreSourceIds: {
                for (final id in ids)
                  if (_rankingStarted.contains(id) &&
                      _rankingCursors[id] != null)
                    id,
              },
              sourceNames: {
                for (final config in sourceConfigs)
                  config.id: config.displayName,
              },
              onOpen: _openDetail,
              onSourceSelected: (id) {
                _rankingSelectedSourceId = id;
                if (_rankingScroll.hasClients) _rankingScroll.jumpTo(0);
                if (!_rankingStarted.contains(id)) {
                  unawaited(_loadNextRankingPage(id));
                }
              },
              onLoadMore: (id) => unawaited(_loadNextRankingPage(id)),
            )
          else
            _popularSection(),
          const SizedBox(height: 24),
        ],
        refresh: true,
        controller: _rankingScroll,
      ),
    );
  }

  Widget _popularSection() {
    final ids = _rankableSourceIds;
    if (ids.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '站内热门',
            style: TextStyle(
              color: StreetColor.paper,
              fontSize: 19,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 8),
          KeyedSubtree(
            key: const Key('popularSourceEmpty'),
            child: StreetEmptyPanel(
              title: '还没有热门榜单',
              message: '前往内容源启用支持榜单的来源后，这里会显示该来源的热门作品。',
              actionLabel: '前往内容源',
              onAction: _openSources,
              spotlight: true,
            ),
          ),
        ],
      );
    }
    return DiscoveryPopularRail(
      rankings: _popularBySource,
      sourceIds: ids,
      sourceNames: {
        for (final config in sourceConfigs) config.id: config.displayName,
      },
      loadingSourceIds: _popularLoadingSources,
      sourceErrors: _popularErrors,
      onRetry: (id) => unawaited(_loadPopularSource(id, _popularGeneration)),
      onOpen: _openDetail,
    );
  }

  Widget _discoverPage() {
    final recent = recentBooks;
    final largeText = MediaQuery.textScalerOf(context).scale(1) >= 1.25;
    return Stack(
      children: [
        RefreshIndicator(
          onRefresh: _refresh,
          child: CustomScrollView(
            key: const Key('discoveryScroll'),
            controller: _discoveryScroll,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 17, 16, 0),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      StreetPageHead(trailing: _discoverySearch()),
                      SizedBox(height: 13),
                      _heroCarousel(),
                      const SizedBox(height: 16),
                      _popularSection(),
                      StreetSectionHead(
                        recent.isEmpty ? '开始阅读' : '继续阅读',
                        number: '',
                      ),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (recent.isNotEmpty) ...[
                            Expanded(
                              flex: 7,
                              child: _continueTile(recent.first),
                            ),
                            SizedBox(width: 9),
                          ],
                          Expanded(
                            flex: recent.isNotEmpty ? 3 : 1,
                            child: discoveryActionCard(
                              context,
                              '导入本地漫画',
                              importing ? '正在导入 · 请稍候' : 'ZIP / CBZ',
                              importing || local == null ? null : _importZip,
                              loading: importing,
                              loadingLabel: '正在导入',
                              loadingKey: const Key('importLoading'),
                            ),
                          ),
                        ],
                      ),
                      for (final failure in _configuredSourceErrors.entries)
                        KeyedSubtree(
                          key: Key('sourceFailure-${failure.key}'),
                          child: _inlineError(
                            failure.value,
                            () => _retryConfiguredSource(failure.key),
                          ),
                        ),
                      SizedBox(height: 16),
                    ],
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverGrid(
                  key: const Key('discoveryFeedGrid'),
                  delegate: SliverChildBuilderDelegate(
                    (context, index) => _discoveryCard(
                      _discoveryItems[index],
                      coverHeight: largeText ? 172 : 165,
                    ),
                    childCount: _discoveryItems.length,
                    findChildIndexCallback: (key) {
                      if (key is! ValueKey<String>) return null;
                      final index = _discoveryItems.indexWhere(
                        (item) => key.value == 'discoveryCard:${item.key}',
                      );
                      return index < 0 ? null : index;
                    },
                  ),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    crossAxisSpacing: 9,
                    mainAxisSpacing: 11,
                    mainAxisExtent: largeText ? 280 : 248,
                  ),
                ),
              ),
              SliverToBoxAdapter(child: _discoveryFeedFooter()),
            ],
          ),
        ),
        Positioned(
          top: 8,
          left: 16,
          right: 16,
          child: IgnorePointer(
            ignoring: !_showDiscoverySearch,
            child: AnimatedSlide(
              offset: _showDiscoverySearch
                  ? Offset.zero
                  : const Offset(0, -1.4),
              duration: BubbleMotion.duration(context, 200),
              curve: Curves.easeOutCubic,
              child: AnimatedOpacity(
                opacity: _showDiscoverySearch ? 1 : 0,
                duration: BubbleMotion.duration(context, 180),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: KeyedSubtree(
                    key: const Key('discoveryFloatingSearch'),
                    child: _discoverySearch(),
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: 16,
          bottom: 18,
          child: IgnorePointer(
            ignoring: !_showDiscoveryTop,
            child: AnimatedOpacity(
              opacity: _showDiscoveryTop ? 1 : 0,
              duration: BubbleMotion.duration(context, 180),
              child: FloatingActionButton.small(
                key: const Key('discoveryBackToTop'),
                heroTag: 'discovery-back-to-top',
                tooltip: '返回顶部',
                backgroundColor: StreetColor.brightAccent,
                foregroundColor: StreetColor.reader,
                onPressed: () {
                  if (BubbleMotion.duration(context, 350) == Duration.zero) {
                    _discoveryScroll.jumpTo(0);
                  } else {
                    _discoveryScroll.animateTo(
                      0,
                      duration: const Duration(milliseconds: 350),
                      curve: Curves.easeOutCubic,
                    );
                  }
                },
                child: const Icon(Icons.arrow_upward_rounded),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _loadingComicGrid(int count, {required String keyPrefix}) =>
      GridView.builder(
        key: Key('${keyPrefix}Skeleton'),
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          mainAxisExtent: MediaQuery.textScalerOf(context).scale(1) >= 1.25
              ? 280
              : 248,
          mainAxisSpacing: 12,
          crossAxisSpacing: 9,
        ),
        itemCount: count,
        itemBuilder: (_, index) => ClipRRect(
          key: Key('$keyPrefix-skeleton-$index'),
          borderRadius: BorderRadius.circular(18),
          child: const BubbleSkeleton(),
        ),
      );

  Widget _loadingSearchRows() => Column(
    key: const Key('searchSkeletonRows'),
    children: [
      for (var index = 0; index < 2; index++)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              SizedBox(
                width: 64,
                height: 78,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: const BubbleSkeleton(),
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(height: 15, child: const BubbleSkeleton()),
                    const SizedBox(height: 9),
                    SizedBox(
                      width: 105,
                      height: 12,
                      child: const BubbleSkeleton(),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
    ],
  );

  Widget _discoveryCard(DiscoveryFeedItem item, {required double coverHeight}) {
    final comic = item.comic;
    final title = comic.title;
    final source = _sourceLabel(comic);
    return Material(
      key: ValueKey('discoveryCard:${item.key}'),
      color: StreetColor.panel,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openDetail(comic),
        child: Container(
          decoration: BoxDecoration(
            border: Border.all(color: StreetColor.line),
            borderRadius: BorderRadius.circular(18),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                image: true,
                label: '$title 封面',
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(15),
                  child: ColoredBox(
                    color: StreetTheme.isLight
                        ? const Color(0xffe9f4e6)
                        : const Color(0xff173428),
                    child: SizedBox(
                      height: coverHeight,
                      child: _realCover(
                        comic,
                        height: coverHeight,
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 7, 8, 0),
                child: Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: StreetColor.paper,
                    fontSize: 14,
                    fontWeight: FontWeight.w900,
                    height: 1.1,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 3, 8, 5),
                child: Text(
                  source,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: StreetColor.muted,
                    fontSize: 12,
                    height: 1.2,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _discoveryFeedFooter() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 15, 16, 96),
    child: _discoveryLoading
        ? SizedBox(
            key: const Key('discoveryFeedLoading'),
            height: 58,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                BubbleLoadingDots(color: StreetColor.acid),
                SizedBox(width: 8),
                Text(
                  '正在加载漫画',
                  style: TextStyle(color: StreetColor.paper, fontSize: 12),
                ),
              ],
            ),
          )
        : _discoveryError != null
        ? Container(
            key: const Key('discoveryFeedError'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: StreetColor.panel,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '漫画列表加载失败，请重试。',
                    style: TextStyle(color: StreetColor.paper, fontSize: 12),
                  ),
                ),
                TextButton(
                  onPressed: _loadNextDiscoveryPage,
                  child: Text('重试', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
          )
        : _discoveryEnd
        ? Center(
            key: const Key('discoveryFeedEnd'),
            child: Text(
              _discoveryItems.isEmpty
                  ? '当前没有可展示漫画'
                  : '已经到底 · 共 ${_discoveryItems.length} 条',
              style: TextStyle(color: StreetColor.paper, fontSize: 12),
            ),
          )
        : Center(
            child: Text(
              '继续下拉加载',
              style: TextStyle(color: StreetColor.muted, fontSize: 12),
            ),
          ),
  );

  Widget _inlineError(String message, VoidCallback retry) => Padding(
    padding: const EdgeInsets.only(top: 9),
    child: Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: StreetTheme.isLight ? StreetColor.cream : StreetColor.forest,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: StreetColor.deepGreen),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: StreetColor.paper, fontSize: 12),
            ),
          ),
          TextButton(onPressed: retry, child: Text('重试')),
        ],
      ),
    ),
  );

  Widget _continueTile(Comic comic) => BubblePressable(
    borderRadius: BorderRadius.circular(21),
    pulseColor: StreetColor.acid,
    onTap: () => _resumeFromHome(comic),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(21),
      child: SizedBox(
        height: 130,
        width: double.infinity,
        child: Stack(
          children: [
            Positioned.fill(child: _realCover(comic, height: 130)),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    stops: [0, 0.54, 1],
                    colors: [
                      Color(0xb30c342c),
                      Color(0x580c342c),
                      Color(0x000c342c),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              right: -25,
              top: -37,
              child: Container(
                width: 130,
                height: 130,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: StreetColor.electric.withValues(alpha: 0.18),
                    width: 18,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Text(
                    '继续阅读  ↗',
                    style: TextStyle(
                      color: StreetColor.brightAccent,
                      fontSize: 12,
                      fontWeight: FontWeight.w900,
                      shadows: _coverTextShadows,
                    ),
                  ),
                  SizedBox(height: 8),
                  Text(
                    comic.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: const Color(0xffeff8ef),
                      fontSize: 17,
                      fontWeight: FontWeight.w900,
                      shadows: _coverTextShadows,
                    ),
                  ),
                  Text(
                    _shelfProgressLabel(comic),
                    style: TextStyle(
                      color: const Color(0xffeff8ef),
                      fontSize: 12,
                      shadows: _coverTextShadows,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _realCover(
    Comic comic, {
    double height = 190,
    BoxFit fit = BoxFit.cover,
  }) {
    return SizedBox(
      height: height,
      width: double.infinity,
      child: _comicCover(comic, fit: fit),
    );
  }

  Widget _detailPortraitCover(Comic comic, double width) => Container(
    key: const Key('detailPortraitCover'),
    width: width,
    height: width / .68,
    decoration: BoxDecoration(
      gradient: StreetColor.detailCoverWell,
      borderRadius: BorderRadius.circular(20),
    ),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: _comicCover(comic, fit: BoxFit.cover),
    ),
  );

  Widget _choice(
    String value,
    String selected,
    ValueChanged<String> choose, {
    String? label,
  }) => InkWell(
    onTap: () => choose(value),
    child: AnimatedContainer(
      duration: BubbleMotion.duration(context, 180),
      curve: BubbleMotion.curve,
      height: 39,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: value == selected ? StreetColor.brightAccent : StreetColor.panel,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: value == selected
              ? StreetColor.brightAccent
              : StreetColor.line,
        ),
      ),
      child: Text(
        label ?? value,
        textAlign: TextAlign.center,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w800,
          color: value == selected ? StreetColor.reader : StreetColor.paper,
        ),
      ),
    ),
  );

  Widget _choices(
    List<String> values,
    String selected,
    ValueChanged<String> choose,
  ) => SizedBox(
    height: 39,
    child: ListView.separated(
      scrollDirection: Axis.horizontal,
      itemCount: values.length,
      separatorBuilder: (_, _) => SizedBox(width: 6),
      itemBuilder: (_, index) => _choice(values[index], selected, choose),
    ),
  );

  Widget _categoriesPage() {
    final enabledNames = {
      for (final config in sourceConfigs.where((config) => config.enabled))
        config.id: config.displayName,
    };
    final candidates = discoverableOnlineComics(
      categoryTheme != '全部'
          ? _categoryThemeBooks
          : categorySource == '全部'
          ? configuredBooks
          : _categorySourceBooks,
      sourceConfigs,
    );

    final real = candidates.where((comic) {
      if (!enabledNames.containsKey(comic.sourceId)) return false;
      return categorySource == '全部' || categorySource == comic.sourceId;
    }).toList();
    return Stack(
      children: [
        _pageList(
          [
            SizedBox(height: 4),
            InkWell(
              onTap: _openSearch,
              child: Container(
                height: 56,
                padding: const EdgeInsets.symmetric(horizontal: 13),
                decoration: BoxDecoration(
                  color: const Color(0xffe7efd6),
                  borderRadius: BorderRadius.circular(28),
                ),
                child: Row(
                  children: [
                    Icon(Icons.search_rounded, color: StreetColor.reader),
                    SizedBox(width: 10),
                    Text(
                      '搜索作品、作者、题材',
                      style: TextStyle(
                        color: Color(0xff24442b),
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              decoration: BoxDecoration(
                gradient: StreetColor.panelGradient,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: StreetColor.line, width: 1.5),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const StreetSectionHead('来源', number: '01 / SOURCE'),
                  KeyedSubtree(
                    key: const Key('categorySourceFilters'),
                    child: _categorySourceChoices(),
                  ),
                  if (_categoryThemes.isNotEmpty || _categoryThemesLoading) ...[
                    const StreetSectionHead('题材', number: ''),
                    if (_categoryThemesLoading)
                      const Padding(
                        padding: EdgeInsets.all(8),
                        child: Text('正在读取题材'),
                      )
                    else
                      KeyedSubtree(
                        key: const Key('categoryThemeFilters'),
                        child: CategoryThemePicker(
                          options: _visibleCategoryThemes,
                          selected: categoryTheme,
                          onSelect: _chooseCategoryTheme,
                        ),
                      ),
                  ],
                  if (_activeSources[categorySource] is ZaimanhuaSource) ...[
                    const StreetSectionHead('状态', number: ''),
                    KeyedSubtree(
                      key: const Key('categoryStatusFilters'),
                      child: _choices(
                        const ['全部', '连载中', '已完结'],
                        switch (categoryStatus) {
                          SourcePublicationStatus.ongoing => '连载中',
                          SourcePublicationStatus.completed => '已完结',
                          SourcePublicationStatus.all => '全部',
                        },
                        _chooseCategoryStatus,
                      ),
                    ),
                  ],
                  const StreetSectionHead('排序', number: ''),
                  _choices(
                    _categorySortOptions,
                    categorySort,
                    _chooseCategorySort,
                  ),
                ],
              ),
            ),
            StreetSectionHead('全部作品', number: '${real.length} BOOKS'),
            if (real.isEmpty && !_categoryLoadingMore)
              StreetEmptyPanel(
                title: '没有匹配作品。',
                message: '试试其他来源，或到内容源管理启用在线来源。',
                actionLabel: '清空筛选',
                onAction: () => setState(() {
                  categorySource = '全部';
                  categoryTheme = '全部';
                  categoryStatus = SourcePublicationStatus.all;
                  _categoryThemeBooks = [];
                  _categoryThemeCursor = null;
                  _categoryThemeStarted = false;
                  _categorySourceBooks = [];
                  _categorySourceCursor = null;
                  _categorySourceStarted = false;
                  ++_categoryThemeGeneration;
                  categorySort = _categorySortOptions.first;
                }),
              ),
            if (real.isNotEmpty)
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisExtent:
                      MediaQuery.textScalerOf(context).scale(1) >= 1.25
                      ? 280
                      : 248,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 9,
                ),
                itemCount: real.length,
                itemBuilder: (_, index) => _discoveryCard(
                  DiscoveryFeedItem(real[index]),
                  coverHeight: MediaQuery.textScalerOf(context).scale(1) >= 1.25
                      ? 172
                      : 165,
                ),
              ),
            if (_categoryLoadingMore)
              KeyedSubtree(
                key: const Key('categoryLoadingMore'),
                child: _loadingComicGrid(
                  real.isEmpty ? 4 : 2,
                  keyPrefix: 'categoryResult',
                ),
              ),
            if (_categoryLoadError != null)
              KeyedSubtree(
                key: const Key('categoryLoadRetry'),
                child: _inlineError(_categoryLoadError!, _loadMoreCategory),
              ),
            if (!_categoryLoadingMore &&
                _categoryLoadError == null &&
                !_categoryHasMore)
              const Padding(
                padding: EdgeInsets.all(12),
                child: Center(child: Text('已经到底')),
              ),
            for (final failure in _configuredSourceErrors.entries)
              KeyedSubtree(
                key: Key('sourceFailure-${failure.key}'),
                child: _inlineError(
                  failure.value,
                  () => _retryConfiguredSource(failure.key),
                ),
              ),
          ],
          refresh: true,
          controller: _categoryScroll,
        ),
        Positioned(
          top: 8,
          right: 16,
          child: IgnorePointer(
            ignoring: !_showCategorySearch,
            child: AnimatedSlide(
              offset: _showCategorySearch ? Offset.zero : const Offset(0, -1.4),
              duration: BubbleMotion.duration(context, 200),
              child: AnimatedOpacity(
                opacity: _showCategorySearch ? 1 : 0,
                duration: BubbleMotion.duration(context, 180),
                child: KeyedSubtree(
                  key: const Key('categoryFloatingSearch'),
                  child: _discoverySearch(),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: 16,
          bottom: 18,
          child: IgnorePointer(
            ignoring: !_showCategoryTop,
            child: AnimatedOpacity(
              opacity: _showCategoryTop ? 1 : 0,
              duration: BubbleMotion.duration(context, 180),
              child: FloatingActionButton.small(
                key: const Key('categoryBackToTop'),
                heroTag: 'category-back-to-top',
                tooltip: '返回顶部',
                backgroundColor: StreetColor.brightAccent,
                foregroundColor: StreetColor.reader,
                onPressed: () {
                  if (BubbleMotion.duration(context, 350) == Duration.zero) {
                    _categoryScroll.jumpTo(0);
                  } else {
                    _categoryScroll.animateTo(
                      0,
                      duration: const Duration(milliseconds: 350),
                      curve: Curves.easeOutCubic,
                    );
                  }
                },
                child: const Icon(Icons.arrow_upward_rounded),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _categorySourceChoices() {
    final enabled = sourceConfigs.where((config) => config.enabled).toList()
      ..sort((a, b) {
        final domesticA = a.type == ConfiguredSourceType.dm5Domestic ? 0 : 1;
        final domesticB = b.type == ConfiguredSourceType.dm5Domestic ? 0 : 1;
        return domesticA.compareTo(domesticB);
      });
    return SizedBox(
      height: 39,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: enabled.length + 1,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (_, index) {
          final id = index == 0 ? '全部' : enabled[index - 1].id;
          final label = index == 0
              ? '全部'
              : switch (enabled[index - 1].type) {
                  ConfiguredSourceType.dm5Domestic => '国漫',
                  ConfiguredSourceType.dm5 => '日韩漫画',
                  _ => enabled[index - 1].displayName,
                };
          return _choice(id, categorySource, (value) {
            if (value == categorySource && categoryTheme == '全部') return;
            _stashCategorySourceSession();
            setState(() {
              categorySource = value;
              categoryTheme = '全部';
              categoryStatus = SourcePublicationStatus.all;
              categorySort = _categorySortOptions.first;
              _categoryThemeBooks = [];
              _categoryThemeCursor = null;
              _categoryThemeStarted = false;
              _restoreCategorySourceSession();
              _categoryLoadError = null;
              _categoryLoadingMore = false;
              ++_categoryThemeGeneration;
            });
            if (!_categorySourceStarted ||
                (_categorySourceBooks.isEmpty &&
                    _categorySourceCursor != null)) {
              _loadMoreCategory();
            }
            if (_categoryScroll.hasClients) {
              _categoryScroll.jumpTo(0);
            }
          }, label: label);
        },
      ),
    );
  }

  Future<void> _rememberSearch(String value) async {
    final word = value.trim();
    if (word.isEmpty) return;
    if (widget.searchHistorySaverForTest case final save?) {
      await save(word);
      return;
    }
    final database = store;
    if (database != null) {
      try {
        await database.addSearch(word);
        final recentSearches = await database.recentSearches();
        if (mounted) setState(() => _searches = recentSearches);
        return;
      } catch (_) {
        // The old preference entry remains a fallback.
        if (mounted) setState(() => _storeStateReady = false);
      }
    }
    final recent = (prefs?.getStringList('paopao:searches') ?? []).toList()
      ..remove(word);
    recent.insert(0, word);
    await prefs?.setStringList('paopao:searches', recent.take(8).toList());
    if (mounted) setState(() {});
  }

  Future<void> _clearSearchHistory() async {
    final database = store;
    if (database != null) {
      try {
        await database.clearSearchHistory();
        await _refreshStoreState();
        return;
      } catch (_) {
        if (mounted) setState(() => _storeStateReady = false);
      }
    }
    await prefs?.remove('paopao:searches');
    if (mounted) setState(() {});
  }

  Future<void> _confirmClearSearchHistory() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清空搜索历史？'),
        content: const Text('这会删除本机保存的搜索记录。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await _clearSearchHistory();
  }

  Future<void> _performSearch(String query, {bool remember = true}) async {
    final word = query.trim();
    if (word.isEmpty) return;
    final generation = ++_searchGeneration;
    setState(() {
      _onlineSearchError = null;
      _onlineSearchResults = [];
      _onlineSearchCursors.clear();
      _onlineSearching = false;
      _onlineSearchPendingSources.clear();
    });
    if (remember) {
      // Saving local history must not delay the first online request.
      unawaited(
        _rememberSearch(word).catchError((Object error) {
          debugPrint('Paopao search history save failed: $error');
        }),
      );
    }
    if (!mounted ||
        generation != _searchGeneration ||
        search.text.trim() != word) {
      return;
    }
    await _loadMoreOnlineSearch(word);
  }

  void _chooseSearchSource(String sourceId) {
    if (sourceId == searchSource) return;
    setState(() {
      searchSource = sourceId;
      ++_searchGeneration;
      _onlineSearchResults = [];
      _onlineSearchCursors.clear();
      _onlineSearching = false;
      _onlineSearchPendingSources.clear();
      _onlineSearchError = null;
    });
    final word = search.text.trim();
    if (word.isNotEmpty) _performSearch(word, remember: false);
  }

  bool get _hasMoreOnlineSearch => _activeSources.values
      .where(
        (source) =>
            source is ZaimanhuaSource ||
            source is CopyMangaWebSource ||
            source is GuaziSource,
      )
      .where((source) => searchSource == '全部' || source.id == searchSource)
      .any(
        (source) =>
            !_onlineSearchCursors.containsKey(source.id) ||
            _onlineSearchCursors[source.id] != null,
      );

  Future<void> _loadMoreOnlineSearch(String word) async {
    if (_onlineSearching || !_hasMoreOnlineSearch) return;
    final generation = _searchGeneration;
    String? error;
    final available = _activeSources.values
        .where(
          (source) =>
              source is ZaimanhuaSource ||
              source is CopyMangaWebSource ||
              source is GuaziSource,
        )
        .where((source) => searchSource == '全部' || source.id == searchSource)
        .where(
          (source) =>
              !_onlineSearchCursors.containsKey(source.id) ||
              _onlineSearchCursors[source.id] != null,
        )
        .toList();
    setState(() {
      _onlineSearching = true;
      _onlineSearchPendingSources
        ..clear()
        ..addAll(available.map((source) => source.id));
      _onlineSearchError = null;
    });
    await Future.wait(
      List.generate(available.length, (index) async {
        final source = available[index];
        try {
          final cursor = _onlineSearchCursors[source.id];
          final limit =
              10 ~/ available.length + (index < 10 % available.length ? 1 : 0);
          if (limit == 0) return;
          final page = switch (source) {
            ZaimanhuaSource zai => await zai.searchPage(
              word,
              cursor: cursor,
              limit: limit,
            ),
            CopyMangaWebSource copy => await copy.searchPage(
              word,
              cursor: cursor,
              limit: limit,
            ),
            GuaziSource guazi => await guazi.searchPage(
              word,
              cursor: cursor,
              limit: limit,
            ),
            _ => throw StateError('不支持该来源的搜索'),
          };
          final readable = await source.confirmedReadableComics(
            page.items,
            onChecked: (comic, status) {
              if (status != ComicReadability.readable ||
                  !mounted ||
                  search.text.trim() != word ||
                  generation != _searchGeneration ||
                  !identical(_activeSources[source.id], source)) {
                return;
              }
              final seen = _onlineSearchResults.map(_keyFor).toSet();
              if (!seen.add(_keyFor(comic))) {
                return;
              }
              setState(() => _onlineSearchResults.add(comic));
            },
          );
          if (!mounted ||
              search.text.trim() != word ||
              generation != _searchGeneration ||
              !identical(_activeSources[source.id], source)) {
            return;
          }
          final seen = _onlineSearchResults.map(_keyFor).toSet();
          setState(() {
            _onlineSearchCursors[source.id] = page.nextCursor;
            _onlineSearchResults.addAll(
              readable.where((comic) => seen.add(_keyFor(comic))),
            );
          });
        } catch (_) {
          error = '在线搜索暂时不可用，请重试';
        } finally {
          if (mounted && generation == _searchGeneration) {
            setState(() => _onlineSearchPendingSources.remove(source.id));
          }
        }
      }),
    );
    if (!mounted ||
        search.text.trim() != word ||
        generation != _searchGeneration) {
      return;
    }
    setState(() {
      _onlineSearching = false;
      _onlineSearchPendingSources.clear();
      _onlineSearchError = error;
    });
  }

  Widget _searchPage() {
    final keyword = search.text.trim().toLowerCase();
    final candidates = [
      ...localBooks,
      ...discoverableOnlineComics(configuredBooks, sourceConfigs),
    ].where((comic) => searchSource == '全部' || comic.sourceId == searchSource);
    final real = matchingSearchComics(
      keyword,
      candidates,
      _onlineSearchResults,
      activeSourceIds: searchSource == '全部'
          ? _activeSources.keys.toSet()
          : {searchSource},
    );
    final recent = _storeStateReady
        ? _searches
        : prefs?.getStringList('paopao:searches') ?? [];
    return _pageList([
      Row(
        children: [
          IconButton(
            onPressed: _back,
            tooltip: '返回',
            icon: Icon(Icons.arrow_back_rounded, color: StreetColor.acid),
          ),
          const Spacer(),
        ],
      ),
      SizedBox(height: 12),
      TextField(
        controller: search,
        focusNode: searchFocus,
        onChanged: (word) {
          _searchDebounce?.cancel();
          setState(() {
            ++_searchGeneration;
            _onlineSearchResults = [];
            _onlineSearchCursors.clear();
            _onlineSearching = false;
            _onlineSearchPendingSources.clear();
            _onlineSearchError = null;
          });
          if (word.trim().isNotEmpty) {
            _searchDebounce = Timer(
              const Duration(milliseconds: 280),
              () => _performSearch(word, remember: false),
            );
          }
        },
        onSubmitted: (word) {
          _searchDebounce?.cancel();
          _performSearch(word);
        },
        textInputAction: TextInputAction.search,
        style: TextStyle(color: StreetColor.paper),
        decoration: InputDecoration(
          prefixIcon: Icon(Icons.search_rounded, color: StreetColor.acid),
          hintText: '搜索作品、作者、题材',
          suffixIcon: keyword.isEmpty
              ? null
              : IconButton(
                  onPressed: () {
                    _searchDebounce?.cancel();
                    ++_searchGeneration;
                    search.clear();
                    setState(() {
                      _onlineSearchResults = [];
                      _onlineSearchCursors.clear();
                      _onlineSearching = false;
                      _onlineSearchPendingSources.clear();
                      _onlineSearchError = null;
                    });
                  },
                  icon: Icon(Icons.close_rounded),
                ),
          filled: true,
          fillColor: StreetColor.panel,
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.all(Radius.circular(28)),
            borderSide: BorderSide(color: StreetColor.acid, width: 2),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.all(Radius.circular(28)),
            borderSide: BorderSide(color: StreetColor.acid, width: 2),
          ),
        ),
      ),
      if (keyword.isNotEmpty) ...[
        const SizedBox(height: 12),
        SizedBox(
          key: const Key('searchSourceFilters'),
          height: 39,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: _activeSources.length + 2,
            separatorBuilder: (_, _) => const SizedBox(width: 6),
            itemBuilder: (_, index) {
              final id = index == 0
                  ? '全部'
                  : index == 1
                  ? 'local-zip'
                  : _activeSources.keys.elementAt(index - 2);
              final label = id == '全部'
                  ? '全部'
                  : id == 'local-zip'
                  ? '本地'
                  : sourceConfigs
                            .where((config) => config.id == id)
                            .map((config) => config.displayName)
                            .firstOrNull ??
                        id;
              return _choice(
                id,
                searchSource,
                _chooseSearchSource,
                label: label,
              );
            },
          ),
        ),
      ],
      AnimatedSwitcher(
        duration: BubbleMotion.duration(context, 160),
        child: SizedBox(
          key: ValueKey(
            keyword.isEmpty
                ? 'idle'
                : real.isEmpty
                ? 'empty'
                : 'results',
          ),
          width: double.infinity,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (keyword.isEmpty) ...[
                const StreetSectionHead('最近搜索', number: 'LOCAL'),
                if (recent.isEmpty)
                  Text(
                    '还没有搜索记录。',
                    style: TextStyle(color: StreetColor.muted, fontSize: 12),
                  ),
                ...recent.map(
                  (word) => ListTile(
                    title: Text(word),
                    leading: Icon(Icons.history, color: StreetColor.acid),
                    onTap: () {
                      search.text = word;
                      setState(() {});
                      _performSearch(word);
                    },
                  ),
                ),
                if (recent.isNotEmpty)
                  TextButton(
                    onPressed: _confirmClearSearchHistory,
                    child: Text('清空搜索记录'),
                  ),
              ] else ...[
                if (_onlineSearching)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      '正在核对 ${_onlineSearchPendingSources.map((id) => sourceConfigs.where((config) => config.id == id).map((config) => config.displayName).firstOrNull ?? id).join('、')} 的可阅览作品…',
                      key: const Key('searchPendingSources'),
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                if (_onlineSearchError != null)
                  _inlineError(
                    _onlineSearchError!,
                    () => _performSearch(search.text),
                  ),
                StreetSectionHead('搜索结果', number: '${real.length} BOOKS'),
                if (real.isEmpty &&
                    !_onlineSearching &&
                    _onlineSearchError == null)
                  StreetEmptyPanel(
                    title: '没有匹配作品。',
                    message: '换个关键词，或清空后重新搜索。',
                    actionLabel: '清空关键词',
                    onAction: () {
                      search.clear();
                      setState(() {});
                    },
                  ),
                ...real.map((comic) => _searchRealRow(comic)),
                if (_onlineSearching)
                  KeyedSubtree(
                    key: const Key('searchResultSkeleton'),
                    child: _loadingSearchRows(),
                  ),
                if (_hasMoreOnlineSearch && !_onlineSearching)
                  TextButton(
                    key: const Key('searchLoadMore'),
                    onPressed: () => _loadMoreOnlineSearch(search.text.trim()),
                    child: Text('加载更多'),
                  ),
              ],
            ],
          ),
        ),
      ),
    ], controller: _searchScroll);
  }

  Widget _searchRealRow(Comic comic) => InkWell(
    onTap: () {
      _rememberSearch(search.text);
      _openDetail(comic);
    },
    child: Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: StreetColor.line)),
      ),
      child: Row(
        children: [
          SizedBox(width: 64, child: _realCover(comic, height: 78)),
          SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  comic.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontWeight: FontWeight.w900),
                ),
                Text(
                  _sourceLabel(comic),
                  style: TextStyle(color: StreetColor.muted, fontSize: 12),
                ),
              ],
            ),
          ),
          Icon(Icons.north_east, color: StreetColor.acid),
        ],
      ),
    ),
  );

  Widget _detailPage() {
    final comic = detailComic!;
    final seenTagNames = <String>{};
    final visibleTags = comic.tags
        .where(
          (tag) =>
              tag.name.trim().isNotEmpty && seenTagNames.add(tag.name.trim()),
        )
        .toList();
    final title = comic.title;
    final sourceName = comic.sourceId == 'peppercarrot-ja'
        ? '法国原创 · 官方日文译本 · CC BY 4.0'
        : _sourceLabel(comic);
    final resumedId = _progressChapter(comic);
    final start = chapters.isEmpty
        ? null
        : chapters.firstWhere(
            (c) => c.id == resumedId,
            orElse: () => chapters.first,
          );
    return _pageList([
      Row(
        children: [
          IconButton(
            onPressed: _back,
            tooltip: '返回',
            icon: Icon(Icons.arrow_back_rounded, color: StreetColor.acid),
          ),
          const Spacer(),
          if (comic.sourceId == 'peppercarrot-ja')
            TextButton(
              onPressed: () => _showAttributionSheet(comic, start),
              child: Text(
                '本章版权 ↗',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
              ),
            )
          else
            const SizedBox.shrink(),
        ],
      ),
      SizedBox(height: 8),
      LayoutBuilder(
        builder: (context, bounds) {
          final coverWidth = (bounds.maxWidth * .45).clamp(120.0, 186.0);
          return Container(
            key: const Key('detailRealComic'),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              gradient: StreetColor.panelGradient,
              borderRadius: BorderRadius.circular(24),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _detailPortraitCover(comic, coverWidth),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        title,
                        key: const Key('detailTitle'),
                        style: const TextStyle(
                          fontSize: 21,
                          fontWeight: FontWeight.w900,
                          height: 1.15,
                        ),
                      ),
                      const SizedBox(height: 7),
                      Text(
                        sourceName,
                        style: TextStyle(
                          color: StreetColor.muted,
                          fontSize: 12,
                        ),
                      ),
                      if (visibleTags.isNotEmpty) ...[
                        const SizedBox(height: 9),
                        Wrap(
                          key: const Key('detailRealTags'),
                          spacing: 5,
                          runSpacing: 5,
                          children: [
                            for (final tag in visibleTags)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  color: StreetTheme.isLight
                                      ? const Color(0xffdcefd9)
                                      : const Color(0xff2b5135),
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: Text(
                                  tag.name,
                                  style: TextStyle(
                                    color: StreetColor.paper,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 12),
                      Row(
                        key: const Key('detailActionsRow'),
                        children: [
                          Expanded(
                            flex: 6,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: start == null
                                    ? null
                                    : StreetColor.primaryAction,
                                borderRadius: BorderRadius.circular(24),
                              ),
                              child: FilledButton(
                                key: const Key('detailReadButton'),
                                onPressed: start == null
                                    ? null
                                    : () => _read(
                                        start,
                                        initialPage: resumedId == start.id
                                            ? _progressPage(comic)
                                            : 0,
                                      ),
                                style: FilledButton.styleFrom(
                                  backgroundColor: Colors.transparent,
                                  shadowColor: Colors.transparent,
                                  foregroundColor: StreetColor.reader,
                                  minimumSize: const Size(0, 46),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 2,
                                  ),
                                  shape: const StadiumBorder(),
                                ),
                                child: Text(
                                  resumedId == null ? '开始阅读' : '继续阅读',
                                  maxLines: 1,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            flex: 4,
                            child: OutlinedButton(
                              key: const Key('detailSaveButton'),
                              onPressed: () => _toggleSaved(comic),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: StreetColor.paper,
                                minimumSize: const Size(0, 46),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 1,
                                ),
                                shape: const StadiumBorder(),
                              ),
                              child: Text(
                                _isSaved(comic) ? '已收藏' : '收藏',
                                maxLines: 1,
                                style: const TextStyle(fontSize: 11),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
      if (comic.sourceId == 'peppercarrot-ja') _sampleCredits(start),
      const SizedBox(height: 16),
      if (comic.synopsis.trim().isNotEmpty) ...[
        StreetSectionHead('漫画简介', number: ''),
        Container(
          key: const Key('detailSynopsis'),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            gradient: StreetColor.panelGradient,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(
            comic.synopsis.trim(),
            style: TextStyle(
              color: StreetColor.paper,
              fontSize: 13,
              height: 1.55,
            ),
          ),
        ),
      ],
      StreetSectionHead('章节目录', number: ''),
      if (loadingChapters)
        Padding(
          padding: EdgeInsets.all(20),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              BubbleLoadingDots(
                key: Key('chapterLoading'),
                color: StreetColor.acid,
              ),
              SizedBox(width: 8),
              Text(
                '正在加载章节',
                style: TextStyle(
                  color: StreetColor.paper,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
      if (chapterError != null)
        _inlineError(_detailErrorMessage(comic, chapterError!), () {
          _openDetail(comic);
        }),
      if (!loadingChapters && chapterError == null && chapters.isEmpty)
        const StreetEmptyPanel(title: '暂无章节。', message: '请稍后重试。'),
      if (!loadingChapters && chapterError == null && chapters.isNotEmpty)
        ChapterPager(
          key: Key('chapterPager:${_keyFor(comic)}'),
          chapters: chapters,
          initialChapterId: resumedId,
          onRead: _read,
          onCredits: comic.sourceId == 'peppercarrot-ja'
              ? (chapter) => _showAttributionSheet(comic, chapter)
              : null,
        ),
    ]);
  }

  Widget _sampleCredits(Chapter? chapter, {String? creditsOverride}) =>
      Container(
        key: const Key('detailChapterAttribution'),
        margin: const EdgeInsets.only(top: 14),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: StreetTheme.isLight
              ? const Color(0xffedf5e8)
              : const Color(0xff245334),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '本章版权与译者',
              style: TextStyle(
                color: StreetColor.paper,
                fontSize: 16,
                fontWeight: FontWeight.w900,
              ),
            ),
            SizedBox(height: 7),
            Text(
              chapter == null ? '正在读取章节目录' : '当前章节 · ${chapter.title}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: StreetColor.paper, fontSize: 12),
            ),
            SizedBox(height: 7),
            Text(
              '原作 David Revoy · 官方日文译本 · CC BY 4.0',
              style: TextStyle(color: StreetColor.paper, fontSize: 12),
            ),
            SizedBox(height: 5),
            Text(
              creditsOverride ??
                  (attributionLoading && attributionChapterId == chapter?.id
                      ? '正在读取本章译者与协作者…'
                      : attributionError != null &&
                            attributionChapterId == chapter?.id
                      ? attributionError!
                      : chapter == null
                      ? '章节加载后显示本章译者与协作者。'
                      : remote.chapterCredits(chapter)?.isNotEmpty == true
                      ? remote.chapterCredits(chapter)!
                      : '本章译者与协作者待核实，请查看原章。'),
              key: const Key('detailChapterCredits'),
              style: TextStyle(
                color: StreetColor.paper,
                fontSize: 12,
                height: 1.45,
              ),
            ),
            SizedBox(height: 7),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (chapter != null && remote.chapterUrl(chapter) != null)
                  _creditLink('查看原章', remote.chapterUrl(chapter)!),
                _creditLink(
                  '官网作品页',
                  'https://www.peppercarrot.com/ja/webcomic.html',
                ),
                _creditLink(
                  'CC BY 4.0 许可',
                  'https://creativecommons.org/licenses/by/4.0/',
                ),
              ],
            ),
          ],
        ),
      );

  void _showAttributionSheet(Comic comic, Chapter? chapter) {
    showModalBottomSheet<void>(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: SingleChildScrollView(
            child: FutureBuilder<List<ComicPage>>(
              future: chapter == null ? null : remote.pages(comic, chapter),
              builder: (context, snapshot) {
                final status = chapter == null
                    ? '正在读取章节目录。'
                    : snapshot.connectionState != ConnectionState.done
                    ? '正在读取本章译者与协作者…'
                    : snapshot.hasError
                    ? '本章署名待核实，请查看原章。'
                    : remote.chapterCredits(chapter)?.isNotEmpty == true
                    ? remote.chapterCredits(chapter)!
                    : '本章译者与协作者待核实，请查看原章。';
                return _sampleCredits(chapter, creditsOverride: status);
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _creditLink(String label, String url) => OutlinedButton.icon(
    onPressed: () => _openCreditUrl(Uri.parse(url)),
    style: OutlinedButton.styleFrom(
      foregroundColor: StreetColor.acid,
      side: BorderSide(color: StreetColor.line),
      minimumSize: const Size(0, 42),
      shape: const StadiumBorder(),
    ),
    icon: Icon(Icons.open_in_new_rounded, size: 16),
    label: Text(
      label,
      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
    ),
  );

  Future<void> _openCreditUrl(Uri url) async {
    final allowed =
        url.scheme == 'https' &&
        !url.hasQuery &&
        !url.hasFragment &&
        ((url.host == 'www.peppercarrot.com' &&
                (url.path == '/ja/webcomic.html' ||
                    RegExp(r'^/ja/webcomic/ep\d+_[A-Za-z0-9-]+\.html$')
                        .hasMatch(url.path))) ||
            (url.host == 'creativecommons.org' &&
                url.path == '/licenses/by/4.0/'));
    if (!allowed) return;
    try {
      if (await launchUrl(url, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      /* Keep the source reachable when no browser handles it. */
    }
    await Clipboard.setData(ClipboardData(text: url.toString()));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('链接已复制，可在浏览器打开。')));
    }
  }

  Widget _shelfChoiceCard(
    String value,
    String subtitle,
    Color start,
    Color end,
    String mascotAsset,
  ) {
    final selected = shelfGroup == value;
    final onLightCard =
        start == StreetColor.paleGreen || start == StreetColor.electric;
    final cardInk = onLightCard ? StreetColor.forest : StreetColor.cream;
    return Expanded(
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('shelfGroup:$value'),
          onTap: () {
            if (shelfGroup == value) return;
            setState(() {
              shelfGroup = value;
              _shelfVisibleCount = 20;
            });
            if (_shelfScroll.hasClients) _shelfScroll.jumpTo(0);
          },
          child: Ink(
            height: MediaQuery.textScalerOf(context).scale(1) >= 1.25
                ? 166
                : 148,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [start, end],
              ),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: selected
                    ? (onLightCard
                          ? StreetColor.deepGreen
                          : StreetColor.electric)
                    : (onLightCard
                          ? StreetColor.deepGreen.withValues(alpha: .35)
                          : Colors.white24),
                width: selected ? 2 : 1,
              ),
            ),
            child: Stack(
              children: [
                Positioned(
                  right: -32,
                  bottom: -54,
                  child: Container(
                    width: 122,
                    height: 122,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: cardInk.withValues(alpha: .16),
                        width: 18,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: 6,
                  child: IgnorePointer(
                    child: Image.asset(
                      mascotAsset,
                      width: MediaQuery.sizeOf(context).width <= 340 ? 64 : 72,
                      height: MediaQuery.sizeOf(context).width <= 340 ? 72 : 81,
                      fit: BoxFit.contain,
                    ),
                  ),
                ),
                Positioned(
                  left: 8,
                  right: 6,
                  bottom: 10,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        value,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: cardInk,
                          fontSize: 13,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      SizedBox(height: 4),
                      Text(
                        subtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: cardInk,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _shelfPage() {
    final books = switch (shelfGroup) {
      '本地漫画' => localBooks,
      '收藏' => _savedShelfBooks,
      _ => recentBooks,
    };
    return _pageList(
      [
        SizedBox(height: 4),
        Row(
          children: [
            _shelfChoiceCard(
              '继续阅读',
              '回到故事',
              StreetColor.deepGreen,
              StreetColor.forest,
              'assets/mascot-card-reading-dark.png',
            ),
            SizedBox(width: 7),
            _shelfChoiceCard(
              '本地漫画',
              '你的书库',
              StreetColor.paleGreen,
              StreetColor.cream,
              'assets/mascot-card-local.png',
            ),
            SizedBox(width: 7),
            _shelfChoiceCard(
              '收藏',
              '喜欢的作品',
              StreetColor.electric,
              StreetColor.paleGreen,
              'assets/mascot-card-saved.png',
            ),
          ],
        ),
        StreetSectionHead(
          shelfGroup == '继续阅读' ? '接着看' : shelfGroup,
          number: shelfGroup == '收藏' && _storeStateReady
              ? '${_savedKeys.length} 本'
              : '${books.length} 本',
        ),
        if (_storeStateReady)
          Text(
            shelfGroup == '收藏' ? '${_savedKeys.length} 本' : '${books.length} 本',
            style: TextStyle(color: StreetColor.muted, fontSize: 12),
          ),
        if (_storeLoading)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              '正在恢复本机书架…',
              style: TextStyle(color: StreetColor.muted, fontSize: 12),
            ),
          ),
        if (_storeError != null)
          _inlineError(
            _storeError!,
            () => unawaited(store == null ? _init() : _refreshStoreState()),
          ),
        if (books.isEmpty && !_storeLoading && _storeError == null) ...[
          Center(
            child: PaoMascot(
              key: Key('shelfEmptyMascot'),
              width: 88,
              scene: MascotScene.empty,
              onDark: true,
              idleBlink: false,
            ),
          ),
          SizedBox(height: 9),
          StreetEmptyPanel(
            title: shelfGroup == '继续阅读' ? '书架还没开张。' : '这里还是空的。',
            message: shelfGroup == '收藏'
                ? '从作品详情收藏喜欢的漫画。'
                : '导入你有权使用的 ZIP / CBZ，阅读进度会在本机保存。',
            spotlight: true,
            actionLabel: shelfGroup == '收藏' ? '去发现' : '导入 ZIP / CBZ',
            onAction: shelfGroup == '收藏'
                ? () => _selectTab(StreetTab.discover)
                : _importZip,
          ),
        ],
        ...books
            .take(_shelfVisibleCount)
            .map(
              (book) => Padding(
                padding: const EdgeInsets.only(bottom: 9),
                child: ShelfComicCard(
                  key: ValueKey('shelfCard:${_keyFor(book)}'),
                  title: book.title,
                  source: _sourceLabel(book),
                  progress: _shelfProgressLabel(book),
                  cover: _realCover(book, height: 206),
                  showContinue: shelfGroup == '继续阅读',
                  onOpenDetail: () => _openDetail(book),
                  onContinue: () => _continue(book),
                  onDelete: shelfGroup == '收藏'
                      ? () => _removeSavedFromShelf(book)
                      : null,
                ),
              ),
            ),
        if (books.length > _shelfVisibleCount ||
            (shelfGroup == '收藏' && _savedOnlineCursor != null))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Center(
              child: TextButton(
                key: const Key('shelfLoadMore'),
                onPressed: _savedOnlineLoading
                    ? null
                    : () {
                        if (books.length > _shelfVisibleCount) {
                          setState(() => _shelfVisibleCount += 20);
                        } else {
                          _loadMoreSavedOnline();
                        }
                      },
                child: const Text('加载更多'),
              ),
            ),
          ),
        if (localError != null) _inlineError(localError!, _loadLocal),
      ],
      refresh: true,
      controller: _shelfScroll,
    );
  }

  Widget _settingRow(String label, String value, VoidCallback? onTap) =>
      InkWell(
        onTap: onTap,
        child: Container(
          margin: const EdgeInsets.only(bottom: 8),
          constraints: BoxConstraints(minHeight: 56),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
          decoration: BoxDecoration(
            gradient: StreetColor.panelGradient,
            borderRadius: BorderRadius.circular(17),
          ),
          child: Row(
            children: [
              Expanded(
                flex: 5,
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
                ),
              ),
              Expanded(
                flex: 3,
                child: Text(
                  value,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    color: StreetColor.acid,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              SizedBox(width: 3),
              Icon(Icons.north_east_rounded, color: StreetColor.acid, size: 17),
            ],
          ),
        ),
      );

  void _showDefaultModePicker() => showModalBottomSheet<void>(
    context: context,
    builder: (sheetContext) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '默认阅读模式',
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900),
            ),
            for (final entry in [
              ('rtl', '从右向左'),
              ('ltr', '从左向右'),
              ('vertical', '纵向连续'),
            ])
              ListTile(
                title: Text(entry.$2),
                onTap: () async {
                  final database = store;
                  if (database != null) {
                    try {
                      await database.saveDefaultMode(entry.$1);
                      await _refreshStoreState();
                    } catch (_) {
                      await prefs?.setString('paopao:default-mode', entry.$1);
                      if (mounted) setState(() => _storeStateReady = false);
                    }
                  } else {
                    await prefs?.setString('paopao:default-mode', entry.$1);
                  }
                  if (sheetContext.mounted) Navigator.pop(sheetContext);
                  if (mounted) setState(() {});
                },
              ),
          ],
        ),
      ),
    ),
  );

  Future<void> _loadReaderPreferences() async {
    Future<String?> read(String key) async =>
        await store?.readStringPreference(key) ??
        prefs?.getString('paopao:$key');
    try {
      final pageNumber = await read('reader:show-page-number');
      final gap = int.tryParse(await read('reader:page-gap') ?? '0') ?? 0;
      final background = await read('reader:background');
      final brightness =
          double.tryParse(await read('reader:brightness') ?? '1') ?? 1.0;
      if (!mounted) return;
      setState(() {
        _showPageNumber = pageNumber != 'false';
        _pageGap = [0, 8, 16].contains(gap) ? gap : 0;
        _readerBackground =
            ['deepGreen', 'charcoal', 'warmPaper'].contains(background)
            ? background!
            : 'deepGreen';
        _readerBrightness = brightness.clamp(0.5, 1.0);
      });
    } catch (_) {
      // Keep the visible defaults if the preference store is unavailable.
    }
  }

  Future<void> _saveReaderPreference(String key, String value) async {
    try {
      if (store != null) {
        await store!.setStringPreference(key, value);
      } else {
        await prefs?.setString('paopao:$key', value);
      }
      await _loadReaderPreferences();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('设置保存失败，请重试。')));
      }
    }
  }

  Future<void> _saveAppTheme(String value) async {
    try {
      if (store != null) {
        await store!.setStringPreference('app:theme', value);
      } else {
        await prefs?.setString('paopao:app:theme', value);
      }
      if (!mounted) return;
      StreetTheme.setMode(value);
      setState(() {});
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('主题保存失败，请重试。')));
      }
    }
  }

  void _showAppThemePicker() => showModalBottomSheet<void>(
    context: context,
    builder: (sheetContext) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '应用主题',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
            ),
            ListTile(
              key: const Key('appThemeDark'),
              title: Text('黑绿'),
              trailing: StreetTheme.isLight ? null : Icon(Icons.check_rounded),
              onTap: () async {
                await _saveAppTheme('dark');
                if (sheetContext.mounted) Navigator.pop(sheetContext);
              },
            ),
            ListTile(
              key: const Key('appThemeLight'),
              title: Text('白绿'),
              trailing: StreetTheme.isLight ? Icon(Icons.check_rounded) : null,
              onTap: () async {
                await _saveAppTheme('light');
                if (sheetContext.mounted) Navigator.pop(sheetContext);
              },
            ),
          ],
        ),
      ),
    ),
  );

  void _showReaderChoice(
    String title,
    String key,
    List<(String, String)> choices,
  ) => showModalBottomSheet<void>(
    context: context,
    builder: (sheetContext) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
            ),
            for (final choice in choices)
              ListTile(
                title: Text(choice.$2),
                onTap: () async {
                  await _saveReaderPreference(key, choice.$1);
                  if (sheetContext.mounted) Navigator.pop(sheetContext);
                },
              ),
          ],
        ),
      ),
    ),
  );

  void _showBrightnessPicker() {
    var value = _readerBrightness;
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: StatefulBuilder(
          builder: (context, update) => Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '阅读画面亮度',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                ),
                Slider(
                  value: value,
                  min: 0.5,
                  max: 1.0,
                  divisions: 10,
                  label: '${(value * 100).round()}%',
                  onChanged: (next) => update(() => value = next),
                ),
                Text('只调整 APP 阅读画面', style: TextStyle(fontSize: 12)),
                FilledButton(
                  onPressed: () async {
                    await _saveReaderPreference(
                      'reader:brightness',
                      value.toStringAsFixed(2),
                    );
                    if (sheetContext.mounted) Navigator.pop(sheetContext);
                  },
                  child: Text('保存'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openPreferences() {
    setState(() {
      preferencesOpen = true;
      aboutOpen = false;
      _onlineCacheBytes = null;
      _cacheError = null;
    });
    _loadReaderPreferences();
    _loadOnlineCacheUsage();
  }

  Future<void> _loadSourceConfigs() async {
    final database = store;
    if (database == null) return;
    try {
      final configs = await database.sourceConfigurations();
      final checks = <String, String>{};
      for (final config in configs) {
        final result = await database.readStringPreference(
          'source-check:${config.id}',
        );
        if (result != null) checks[config.id] = result;
      }
      if (mounted) {
        setState(() {
          sourceConfigs = configs;
          _sourceChecks
            ..clear()
            ..addAll(checks);
          sourcesError = null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => sourcesError = '来源列表读取失败');
    }
  }

  Future<void> _loadConfiguredBooks() async {
    final generation = ++_configuredGeneration;
    ++_searchGeneration;
    _searchDebounce?.cancel();
    final enabled = sourceConfigs.where((config) => config.enabled).toList();
    final nextSources = <String, ConfiguredOnlineSource>{};
    final invalidSources = <String, String>{};
    for (final config in enabled) {
      try {
        nextSources[config.id] = sourceFromConfiguration(
          config,
          database: store,
        );
      } catch (_) {
        invalidSources[config.id] = '${config.displayName} 的地址或配置暂时无法读取';
      }
    }
    for (final source in _activeSources.values) {
      source.dispose();
    }
    _activeSources
      ..clear()
      ..addAll(nextSources);
    _categorySourceSessions.clear();
    _resetRanking();
    ++_categoryThemeGeneration;
    _configuredCursors.clear();
    setState(() {
      configuredBooks = [];
      _configuredBooksBySource.clear();
      _configuredSourceErrors
        ..clear()
        ..addAll(invalidSources);
      _configuredLoadingSources
        ..clear()
        ..addAll(nextSources.keys);
      _categoryThemes = [];
      _categoryOriginalThemes = [];
      _categoryThemeCoverage = {};
      ++_themeOrderGeneration;
      _categoryThemeBooks = [];
      _categoryThemeCursor = null;
      _categoryThemeStarted = false;
      _categorySourceBooks = [];
      _categorySourceCursor = null;
      _categorySourceStarted = false;
      _categoryLoadingMore = false;
      categoryTheme = '全部';
      if (categorySource != '全部' && !nextSources.containsKey(categorySource)) {
        categorySource = '全部';
        categoryStatus = SourcePublicationStatus.all;
      }
      categorySource = '全部';
      categorySort = _categorySortOptions.first;
      _onlineSearchResults.clear();
      _onlineSearchCursors.clear();
      _onlineSearching = false;
      _onlineSearchPendingSources.clear();
      _onlineSearchError = null;
    });
    unawaited(_loadCategoryThemes());
    if (searching && search.text.trim().isNotEmpty) {
      _performSearch(search.text, remember: false);
    }
    _loadPopular();
    _resetDiscoveryFeed();
    await Future.wait([
      for (final config in enabled)
        if (nextSources[config.id] case final source?)
          _loadOneConfiguredSource(config, source, generation),
    ]);
  }

  Future<void> _loadOneConfiguredSource(
    SourceConfiguration config,
    ConfiguredOnlineSource source,
    int generation,
  ) async {
    try {
      var cursor = _configuredCursors[config.id];
      for (var attempts = 0; attempts < 3; attempts++) {
        final page = await source.catalogPage(cursor: cursor, limit: 10);
        final readable = await source.confirmedReadableComics(
          page.items,
          onChecked: (comic, status) {
            if (status != ComicReadability.readable ||
                !mounted ||
                generation != _configuredGeneration ||
                !identical(_activeSources[config.id], source)) {
              return;
            }
            setState(() => _appendConfiguredBooks(config.id, [comic]));
            _onDiscoverySourceChanged();
          },
        );
        if (!mounted ||
            generation != _configuredGeneration ||
            !identical(_activeSources[config.id], source)) {
          return;
        }
        cursor = page.nextCursor;
        setState(() {
          _appendConfiguredBooks(config.id, readable);
          _configuredCursors[config.id] = cursor;
          _configuredSourceErrors.remove(config.id);
        });
        _onDiscoverySourceChanged();
        if (readable.isNotEmpty || cursor == null) break;
      }
      if (mounted &&
          generation == _configuredGeneration &&
          (_configuredBooksBySource[config.id]?.isEmpty ?? true)) {
        setState(() {
          _configuredSourceErrors[config.id] =
              '${config.displayName} 暂未找到可阅览作品，点击继续查找';
        });
      }
    } catch (_) {
      if (!mounted ||
          generation != _configuredGeneration ||
          !identical(_activeSources[config.id], source)) {
        return;
      }
      setState(() {
        _configuredSourceErrors[config.id] =
            '${config.displayName} 的目录或图片暂时无法读取';
      });
    } finally {
      if (mounted &&
          generation == _configuredGeneration &&
          identical(_activeSources[config.id], source)) {
        setState(() => _configuredLoadingSources.remove(config.id));
      }
    }
  }

  void _retryConfiguredSource(String id) {
    final source = _activeSources[id];
    final config = sourceConfigs.where((item) => item.id == id).firstOrNull;
    if (source == null || config == null) {
      unawaited(_loadConfiguredBooks());
      return;
    }
    setState(() {
      _configuredSourceErrors.remove(id);
      _configuredLoadingSources.add(id);
    });
    unawaited(_loadOneConfiguredSource(config, source, _configuredGeneration));
  }

  Future<void> _loadPopular() async {
    final generation = ++_popularGeneration;
    final sourceIds = _rankableSourceIds;
    setState(() {
      _popularBySource.clear();
      _popularLoadingSources.clear();
      _popularErrors.clear();
    });
    await Future.wait(
      sourceIds.map((id) => _loadPopularSource(id, generation)),
    );
  }

  Future<void> _loadPopularSource(String id, int generation) async {
    final source = _activeSources[id];
    if (source == null || _popularLoadingSources.contains(id)) return;
    setState(() {
      _popularLoadingSources.add(id);
      _popularErrors.remove(id);
    });
    try {
      final items = switch (source) {
        CopyMangaWebSource copy => await copy.popularTopTen(),
        ZaimanhuaSource zai =>
          (await zai.popularTopTen())
              .map(
                (item) => CopyPopularItem(
                  comic: item.comic,
                  rank: item.rank,
                  popularity: item.sourceValue,
                ),
              )
              .toList(),
        GuaziSource guazi =>
          (await guazi.rankPage(limit: 10)).items
              .map(
                (item) => CopyPopularItem(
                  comic: item.comic,
                  rank: item.rank,
                  popularity: item.sourceValue,
                  author: item.author,
                  tags: item.tags,
                ),
              )
              .toList(),
        Dm5Source dm5 =>
          (await dm5.rankPage(limit: 10)).items
              .map(
                (item) => CopyPopularItem(
                  comic: item.comic,
                  rank: item.rank,
                  popularity: item.sourceValue,
                  author: item.author,
                  tags: item.tags,
                ),
              )
              .toList(),
        _ => <CopyPopularItem>[],
      };
      if (items.isNotEmpty) {
        final confirmedIds = <String>{};
        final readable = await source.confirmedReadableComics(
          items.map((item) => item.comic),
          onChecked: (comic, status) {
            if (status != ComicReadability.readable ||
                !mounted ||
                generation != _popularGeneration ||
                !identical(_activeSources[id], source)) {
              return;
            }
            confirmedIds.add(comic.id);
            setState(
              () => _popularBySource[id] = items
                  .where((item) => confirmedIds.contains(item.comic.id))
                  .toList(),
            );
          },
        );
        final keys = readable.map(_keyFor).toSet();
        if (!mounted ||
            generation != _popularGeneration ||
            !identical(_activeSources[id], source)) {
          return;
        }
        setState(
          () => _popularBySource[id] = items
              .where((item) => keys.contains(_keyFor(item.comic)))
              .toList(),
        );
      } else if (mounted &&
          generation == _popularGeneration &&
          identical(_activeSources[id], source)) {
        setState(() => _popularBySource[id] = const []);
      }
    } catch (_) {
      if (mounted &&
          generation == _popularGeneration &&
          identical(_activeSources[id], source)) {
        setState(() => _popularErrors[id] = '热门榜单暂时无法读取');
      }
    } finally {
      if (mounted && generation == _popularGeneration) {
        setState(() => _popularLoadingSources.remove(id));
      }
    }
  }

  Future<void> _saveSourceEnabled(
    SourceConfiguration config,
    bool value,
  ) async {
    if (sourcesBusy || store == null) return;
    setState(() => sourcesBusy = true);
    try {
      await store!.setSourceEnabled(config.id, value);
      await _loadSourceConfigs();
      await _loadConfiguredBooks();
    } catch (error) {
      if (mounted) setState(() => sourcesError = _sourceErrorMessage('$error'));
    } finally {
      if (mounted) setState(() => sourcesBusy = false);
    }
  }

  Future<void> _testSource(SourceConfiguration config) async {
    setState(() {
      sourcesBusy = true;
      _sourceChecks[config.id] = '正在检查目录、详情、章节与首张页图…';
    });
    try {
      final result = await checkSourceConnection(config);
      final message = result.connected
          ? result.message
          : _sourceErrorMessage(result.message);
      await _persistSourceCheck(config.id, message);
      if (mounted) {
        setState(() => _sourceChecks[config.id] = message);
      }
    } catch (error) {
      final message = _sourceErrorMessage('$error');
      await _persistSourceCheck(config.id, message);
      if (mounted) setState(() => _sourceChecks[config.id] = message);
    } finally {
      if (mounted) setState(() => sourcesBusy = false);
    }
  }

  Future<void> _persistSourceCheck(String id, String message) async {
    try {
      await store?.setStringPreference('source-check:$id', message);
    } catch (_) {
      if (mounted) setState(() => sourcesError = '连接结果未能保存到本机');
    }
  }

  String _detailErrorMessage(Comic comic, String detail) {
    if (comic.sourceId == 'local-zip') {
      return '章节读取失败，请检查本地文件后重试。';
    }
    final lower = detail.toLowerCase();
    if (detail.contains('来源已停用')) {
      return '来源已停用，请到内容源管理启用后查看章节。';
    }
    if (RegExp(r'业务错误\s*2(?:：|:|\s|$)').hasMatch(detail) ||
        RegExp(r'errno\s*2(?:\s|$)').hasMatch(lower)) {
      return '作品不存在或已删除，请返回列表选择其他作品。';
    }
    if (lower.contains('socket') ||
        lower.contains('network') ||
        lower.contains('timeout') ||
        lower.contains('超时') ||
        lower.contains('handshake') ||
        lower.contains('tls')) {
      return '网络连接失败，请检查网络后重试。';
    }
    return '作品详情或章节暂时无法读取，请稍后重试。';
  }

  String _sourceErrorMessage(String detail) {
    final lower = detail.toLowerCase();
    if (lower.contains('handshake') ||
        lower.contains('tls') ||
        lower.contains('certificate')) {
      return 'TLS 安全连接失败，请检查网络或稍后重试';
    }
    if (detail.contains('空组')) {
      return '章节目录返回空组，无法确认完整章序；可稍后重试';
    }
    if (lower.contains('业务错误 210') ||
        lower.contains('业务码 210') ||
        lower.contains('业务码210')) {
      return '来源返回业务码 210，当前无法读取章节';
    }
    if (detail.contains('页图') &&
        (lower.contains('http 401') || lower.contains('http 403'))) {
      return '首张页图访问被拒绝，请稍后重试';
    }
    if (detail.contains('页图') || detail.contains('图片')) {
      return '首张页图读取或解码失败，请稍后重试';
    }
    if (detail.contains('章节') || detail.contains('详情')) {
      return detail.replaceFirst('可阅读检查失败：', '');
    }
    if (lower.contains('http 401') || lower.contains('http 403')) {
      return '来源拒绝访问，请检查地址或访问权限';
    }
    if (lower.contains('http 404')) {
      return '来源地址或目录不存在，请检查配置';
    }
    if (lower.contains('timeout') || lower.contains('超时')) {
      return '连接超时，请检查网络后重试';
    }
    if (lower.contains('socket') || lower.contains('network')) {
      return '网络连接失败，请检查网络后重试';
    }
    if (detail.contains('再漫画配置地址不受支持') || detail.contains('仅支持已验证的 API 地址')) {
      return '再漫画仅支持已验证的 API 地址';
    }
    if (lower.contains('url') ||
        lower.contains('地址') ||
        lower.contains('format')) {
      return '来源地址无效，请检查 HTTPS 地址';
    }
    if (lower.contains('empty') ||
        lower.contains('空') ||
        lower.contains('目录')) {
      return '目录暂不可读取，请检查来源地址';
    }
    return '连接失败，请检查来源与网络后重试';
  }

  void _openSources() {
    setState(() {
      sourcesOpen = true;
      creditsOpen = false;
      aboutOpen = false;
    });
    _loadSourceConfigs();
  }

  void _openCredits() => setState(() {
    _creditsReturnToAbout = aboutOpen;
    creditsOpen = true;
    sourcesOpen = false;
    aboutOpen = false;
  });

  void _openAbout() {
    _aboutReturnOffset = 0;
    setState(() {
      _aboutReturnToPreferences = preferencesOpen;
      aboutOpen = true;
      preferencesOpen = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _aboutScroll.hasClients) _aboutScroll.jumpTo(0);
    });
  }

  void _openDisclaimer() {
    _aboutReturnOffset = _aboutScroll.hasClients ? _aboutScroll.offset : 0;
    setState(() {
      disclaimerOpen = true;
      aboutOpen = false;
    });
  }

  Future<void> _editSource([
    SourceConfiguration? original,
    ConfiguredSourceType initialType = ConfiguredSourceType.jsonFeed,
  ]) async {
    final database = store;
    if (database == null) {
      setState(() => sourcesError = '本机数据库不可用，请稍后重试');
      return;
    }
    final sourceTypeAtOpen = original?.type ?? initialType;
    final name = TextEditingController(
      text:
          original?.displayName ??
          switch (sourceTypeAtOpen) {
            ConfiguredSourceType.copyMangaWeb => '拷贝漫画',
            ConfiguredSourceType.dm5 => '动漫屋',
            ConfiguredSourceType.dm5Domestic => '动漫屋国漫',
            ConfiguredSourceType.guazi => '瓜子漫画',
            _ => '',
          },
    );
    final url = TextEditingController(
      text:
          original?.baseUrl ??
          switch (sourceTypeAtOpen) {
            ConfiguredSourceType.copyMangaWeb => 'https://www.copy20.com',
            ConfiguredSourceType.dm5 => 'https://www.dm5.com',
            ConfiguredSourceType.dm5Domestic => 'https://www.dm5.com',
            ConfiguredSourceType.guazi => 'https://www.guazimanhua.com',
            _ => '',
          },
    );
    var sourceType = sourceTypeAtOpen;
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(original == null ? '添加内容源' : '编辑内容源'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<ConfiguredSourceType>(
                  initialValue: sourceType,
                  decoration: InputDecoration(labelText: '类型'),
                  items: const [
                    DropdownMenuItem(
                      value: ConfiguredSourceType.jsonFeed,
                      child: Text('JSON feed'),
                    ),
                    DropdownMenuItem(
                      value: ConfiguredSourceType.zaimanhua,
                      child: Text('再漫画'),
                    ),
                    DropdownMenuItem(
                      value: ConfiguredSourceType.copyMangaWeb,
                      child: Text('拷贝漫画网页'),
                    ),
                    DropdownMenuItem(
                      value: ConfiguredSourceType.dm5,
                      child: Text('动漫屋日漫周榜'),
                    ),
                    DropdownMenuItem(
                      value: ConfiguredSourceType.dm5Domestic,
                      child: Text('动漫屋国漫榜'),
                    ),
                    DropdownMenuItem(
                      value: ConfiguredSourceType.guazi,
                      child: Text('瓜子漫画 · 技术候选'),
                    ),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    update(() {
                      sourceType = value;
                      if (value == ConfiguredSourceType.copyMangaWeb) {
                        if (original == null) name.text = '拷贝漫画';
                        url.text = 'https://www.copy20.com';
                      } else if (value == ConfiguredSourceType.guazi) {
                        if (original == null) name.text = '瓜子漫画';
                        url.text = 'https://www.guazimanhua.com';
                      } else if (value == ConfiguredSourceType.dm5 ||
                          value == ConfiguredSourceType.dm5Domestic) {
                        if (original == null) {
                          name.text = value == ConfiguredSourceType.dm5
                              ? '动漫屋'
                              : '动漫屋国漫';
                        }
                        url.text = 'https://www.dm5.com';
                      }
                    });
                  },
                ),
                TextField(
                  controller: name,
                  decoration: InputDecoration(labelText: '名称'),
                ),
                TextField(
                  controller: url,
                  readOnly:
                      sourceType == ConfiguredSourceType.copyMangaWeb ||
                      sourceType == ConfiguredSourceType.guazi ||
                      sourceType == ConfiguredSourceType.dm5 ||
                      sourceType == ConfiguredSourceType.dm5Domestic,
                  keyboardType: TextInputType.url,
                  decoration: InputDecoration(
                    labelText: 'HTTPS 地址',
                    helperText: sourceType == ConfiguredSourceType.copyMangaWeb
                        ? '此类型固定使用 copy20.com；新增后默认停用'
                        : sourceType == ConfiguredSourceType.guazi
                        ? '技术候选，固定使用 guazimanhua.com；新增后默认停用，读取失败可重试'
                        : sourceType == ConfiguredSourceType.dm5 ||
                              sourceType == ConfiguredSourceType.dm5Domestic
                        ? '固定使用 dm5.com；保存后可测试连接'
                        : null,
                    helperMaxLines: 2,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text('保存'),
            ),
          ],
        ),
      ),
    );
    final sourceName = name.text;
    final sourceUrl = url.text;
    name.dispose();
    url.dispose();
    if (result != true || !mounted) return;
    setState(() => sourcesBusy = true);
    try {
      if (original == null) {
        await database.addSourceConfiguration(
          type: sourceType,
          baseUrl: sourceUrl,
          displayName: sourceName,
        );
      } else {
        await database.updateSourceConfiguration(
          SourceConfiguration(
            id: original.id,
            type: sourceType,
            baseUrl: sourceUrl,
            displayName: sourceName,
            enabled: original.enabled && sourceType == original.type,
          ),
        );
      }
      await _loadSourceConfigs();
      await _loadConfiguredBooks();
    } catch (error) {
      if (mounted) setState(() => sourcesError = _sourceErrorMessage('$error'));
    } finally {
      if (mounted) setState(() => sourcesBusy = false);
    }
  }

  Future<void> _deleteSource(SourceConfiguration config) async {
    final database = store;
    if (database == null) return;
    final confirmed = await _confirmLocalDelete(
      '删除 ${config.displayName}？',
      '仅删除该来源配置，不删除本地漫画、收藏或阅读记录。',
    );
    if (!confirmed || !mounted) return;
    try {
      await database.deleteSourceConfiguration(config.id);
      await _loadSourceConfigs();
      await _loadConfiguredBooks();
    } catch (error) {
      if (mounted) setState(() => sourcesError = _sourceErrorMessage('$error'));
    }
  }

  Widget _secondaryHead(
    String title,
    String key, {
    String backTooltip = '返回我的',
  }) => Row(
    children: [
      IconButton(
        onPressed: _back,
        tooltip: backTooltip,
        icon: Icon(Icons.arrow_back_rounded, color: StreetColor.acid),
      ),
      SizedBox(width: 8),
      Text(
        title,
        key: Key(key),
        style: TextStyle(fontSize: 23, fontWeight: FontWeight.w900),
      ),
    ],
  );

  Widget _sourcesPage() => _pageList([
    _secondaryHead('内容源', 'sourcesPage'),
    SizedBox(height: 10),
    const StreetSectionHead('我的来源', number: ''),
    for (final config in sourceConfigs)
      Container(
        key: Key('sourceConfig-${config.id}'),
        margin: const EdgeInsets.only(bottom: 9),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: StreetColor.panel,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              config.displayName,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
            ),
            SizedBox(height: 5),
            Text(
              '${switch (config.type) {
                ConfiguredSourceType.jsonFeed => 'JSON feed',
                ConfiguredSourceType.zaimanhua => '再漫画',
                ConfiguredSourceType.copyMangaWeb => '拷贝漫画网页',
                ConfiguredSourceType.dm5 => '动漫屋日漫周榜',
                ConfiguredSourceType.dm5Domestic => '动漫屋国漫榜',
                ConfiguredSourceType.guazi => '瓜子漫画 · 技术候选',
              }} · ${config.baseUrl}',
              style: TextStyle(fontSize: 12, color: StreetColor.muted),
            ),
            SizedBox(height: 4),
            Text(
              config.enabled ? '已启用' : '已停用',
              style: TextStyle(fontSize: 12, color: StreetColor.paper),
            ),
            if (config.type == ConfiguredSourceType.dm5 ||
                config.type == ConfiguredSourceType.dm5Domestic)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '${config.type == ConfiguredSourceType.dm5 ? '日韩漫画目录 / 日漫周榜' : '国漫目录 / 国漫周榜'}；可阅读作品以逐章读图结果为准',
                  style: TextStyle(fontSize: 12, color: StreetColor.muted),
                ),
              ),
            if (config.type == ConfiguredSourceType.guazi)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '技术候选；可测试连接，读取失败可重试',
                  style: TextStyle(fontSize: 12, color: StreetColor.muted),
                ),
              ),
            if (_sourceChecks[config.id] != null)
              Text(
                _sourceChecks[config.id]!.startsWith('正在')
                    ? _sourceChecks[config.id]!
                    : '上次测试 · ${_sourceChecks[config.id]}',
                key: Key('sourceCheck-${config.id}'),
                style: TextStyle(fontSize: 12, color: StreetColor.paper),
              ),
            Wrap(
              spacing: 6,
              children: [
                TextButton(
                  key: Key('sourceTest-${config.id}'),
                  onPressed: sourcesBusy ? null : () => _testSource(config),
                  child: Text('测试连接'),
                ),
                TextButton(
                  key: Key('sourceToggle-${config.id}'),
                  onPressed: sourcesBusy
                      ? null
                      : () => _saveSourceEnabled(config, !config.enabled),
                  child: Text(config.enabled ? '停用' : '启用'),
                ),
                TextButton(
                  onPressed: sourcesBusy ? null : () => _editSource(config),
                  child: Text('编辑'),
                ),
                TextButton(
                  onPressed: sourcesBusy ? null : () => _deleteSource(config),
                  child: Text('删除'),
                ),
              ],
            ),
          ],
        ),
      ),
    if (sourcesError != null)
      Text(
        sourcesError!,
        style: TextStyle(fontSize: 12, color: StreetColor.paper),
      ),
    FilledButton.icon(
      onPressed: sourcesBusy ? null : () => _editSource(),
      icon: Icon(Icons.add_rounded),
      label: Text('添加受支持来源'),
    ),
    if (!sourceConfigs.any(
      (config) => config.type == ConfiguredSourceType.copyMangaWeb,
    ))
      TextButton.icon(
        key: const Key('addCopyMangaSource'),
        onPressed: sourcesBusy
            ? null
            : () => _editSource(null, ConfiguredSourceType.copyMangaWeb),
        icon: Icon(Icons.add_link_rounded),
        label: Text('添加拷贝漫画网页来源 · 默认停用'),
      ),
    if (!sourceConfigs.any(
      (config) => config.type == ConfiguredSourceType.guazi,
    ))
      TextButton.icon(
        key: const Key('addGuaziSource'),
        onPressed: sourcesBusy
            ? null
            : () => _editSource(null, ConfiguredSourceType.guazi),
        icon: Icon(Icons.add_link_rounded),
        label: Text('添加瓜子漫画技术候选 · 默认停用'),
      ),
  ]);

  Widget _creditsPage() => _pageList([
    _secondaryHead('版权与内容来源', 'creditsPage'),
    const StreetSectionHead('Pepper&Carrot', number: ''),
    Text(
      '原作：David Revoy\n内容来源：Pepper&Carrot 官网日文译本\n作品类型：法国原创漫画\n许可：CC BY 4.0',
      style: TextStyle(fontSize: 13, height: 1.7),
    ),
    SizedBox(height: 10),
    Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        _creditLink('官网作品页', 'https://www.peppercarrot.com/ja/webcomic.html'),
        _creditLink(
          'CC BY 4.0',
          'https://creativecommons.org/licenses/by/4.0/',
        ),
      ],
    ),
    SizedBox(height: 8),
    Text(
      '各章节译者、协作者与原章链接请在作品详情的章节目录中查看。',
      style: TextStyle(fontSize: 12, color: StreetColor.muted),
    ),
    for (final config in sourceConfigs.where((item) => item.enabled)) ...[
      StreetSectionHead(config.displayName, number: ''),
      for (final comic in configuredBooks.where(
        (book) => book.sourceId == config.id,
      ))
        Text(
          '作品：${comic.title}\n作者与许可：来源未提供可核实信息',
          style: TextStyle(fontSize: 13, height: 1.6),
        ),
      Text(
        '内容来源：${config.baseUrl}',
        style: TextStyle(fontSize: 12, color: StreetColor.muted),
      ),
      TextButton.icon(
        onPressed: () => _openConfiguredSourceUrl(config.baseUrl),
        icon: Icon(Icons.open_in_new_rounded, size: 16),
        label: Text('打开来源地址'),
      ),
    ],
    const StreetSectionHead('本地漫画', number: ''),
    Text(
      '本地 ZIP / CBZ 由你自行导入。作品作者、许可及来源以文件提供的信息为准。',
      style: TextStyle(fontSize: 13, height: 1.5),
    ),
  ]);

  Widget _aboutPage() => _pageList([
    _secondaryHead(
      '关于泡泡漫画',
      'aboutPage',
      backTooltip: _aboutReturnToPreferences ? '返回设置' : '返回我的',
    ),
    const SizedBox(height: 12),
    Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: StreetColor.panel,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: StreetColor.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.auto_stories_rounded, color: StreetColor.acid, size: 30),
          const SizedBox(height: 12),
          Text(
            '泡泡漫画',
            style: TextStyle(
              color: StreetColor.paper,
              fontSize: 24,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            '版本 $appDisplayVersion',
            style: TextStyle(color: StreetColor.muted, fontSize: 13),
          ),
        ],
      ),
    ),
    const SizedBox(height: 20),
    const StreetSectionHead('使用说明', number: ''),
    Text(
      '泡泡漫画提供在线内容源阅读和本地 ZIP / CBZ 导入。你可以在内容源管理中启用或停用来源；网络、来源服务及作品状态可能影响可读性。',
      style: TextStyle(color: StreetColor.paper, fontSize: 14, height: 1.6),
    ),
    const SizedBox(height: 16),
    const StreetSectionHead('内容与版权', number: ''),
    Text(
      '作品、封面、章节和页图的权利归各自权利人。请仅阅读或导入你有权使用的内容；具体许可与署名请查看作品详情及“版权与内容来源”。本应用的阅读功能不会改变原作品的许可条件。',
      style: TextStyle(color: StreetColor.paper, fontSize: 14, height: 1.6),
    ),
    const SizedBox(height: 16),
    const StreetSectionHead('本机数据', number: ''),
    Text(
      '书架、阅读进度、偏好和内容源配置保存在本机。在线页图可能缓存在本机，你可以在设置中清理在线图片缓存或阅读记录。',
      style: TextStyle(color: StreetColor.paper, fontSize: 14, height: 1.6),
    ),
    const SizedBox(height: 18),
    _settingRow('免责声明', '查看全文', _openDisclaimer),
  ], controller: _aboutScroll);

  Widget _disclaimerPage() => _pageList([
    _secondaryHead('免责声明', 'disclaimerPage', backTooltip: '返回关于'),
    const SizedBox(height: 12),
    _disclaimerSection(
      '内容与来源',
      '在线作品、章节、封面及图片来自你启用的内容源，来源的目录、网络和作品状态可能随时变化。本应用可能在本机缓存已阅读的在线页图；停用来源不会自动改变原站点的内容。',
    ),
    _disclaimerSection(
      '版权与使用',
      '作品及其翻译、封面和图片的权利归相应权利人。内容源可访问不等于你取得复制、传播或商业使用许可。请仅阅读、导入和使用你有权接触的内容，并遵守作品与来源公布的条件。',
    ),
    _disclaimerSection(
      '阅读适龄提醒',
      '不同来源的分级与标签可能不完整，阅读前请自行查看作品介绍。未成年人应在监护人指导下选择适龄内容；遇到不适宜内容可退出阅读并停用对应来源。',
    ),
    _disclaimerSection(
      '内容问题与通知',
      '如发现作品信息或内容问题，请先通过对应内容源平台公布的反馈渠道提交，也可在本应用停用该来源。本应用目前尚未提供独立的反馈入口；接到可核实的有效通知后，会在实际可控范围内核对并处理相关展示或本机缓存。',
    ),
    _disclaimerSection(
      '本机数据',
      '书架、收藏、阅读进度和偏好保存在本机。你可以在设置中清理在线图片缓存、搜索历史及阅读记录。清理前请确认操作范围。',
    ),
  ]);

  Widget _disclaimerSection(String title, String content) => Container(
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: StreetColor.panel,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: StreetColor.line),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            color: StreetColor.paper,
            fontSize: 17,
            fontWeight: FontWeight.w900,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          content,
          style: TextStyle(
            color: StreetColor.paper,
            fontSize: 14,
            height: 1.65,
          ),
        ),
      ],
    ),
  );

  Future<void> _openConfiguredSourceUrl(String value) async {
    final url = Uri.tryParse(value);
    if (url == null || url.scheme != 'https' || url.userInfo.isNotEmpty) return;
    try {
      if (await launchUrl(url, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // Allow copying when no browser can handle the configured address.
    }
    await Clipboard.setData(ClipboardData(text: value));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('链接已复制，可在浏览器打开。')));
    }
  }

  Future<void> _showVersionUpdate() async {
    const url = 'https://pan.quark.cn/s/e0fd6cd622eb';
    const code = 'NLmY';
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('版本更新'),
        content: const SelectableText('下载地址：$url\n提取码：$code'),
        actions: [
          TextButton(
            key: const Key('copyVersionUpdate'),
            onPressed: () async {
              await Clipboard.setData(
                const ClipboardData(text: '$url\n提取码：$code'),
              );
              if (dialogContext.mounted) Navigator.pop(dialogContext);
              if (mounted) {
                ScaffoldMessenger.of(context)
                    .showSnackBar(const SnackBar(content: Text('下载地址和提取码已复制')));
              }
            },
            child: const Text('复制信息'),
          ),
          FilledButton(
            key: const Key('openVersionUpdate'),
            onPressed: () {
              Navigator.pop(dialogContext);
              _openConfiguredSourceUrl(url);
            },
            child: const Text('打开下载地址'),
          ),
        ],
      ),
    );
  }

  Future<OfficialPageCache> _settingsCache() async {
    final support = await getApplicationSupportDirectory();
    return OfficialPageCache(
      Directory(p.join(support.path, 'official-page-cache')),
      database: store,
    );
  }

  Future<OnlineChapterPageCache?> _settingsOnlineCache() async {
    final database = store;
    if (database == null) return null;
    final support = await getApplicationSupportDirectory();
    return OnlineChapterPageCache(
      Directory(p.join(support.path, 'online-chapter-page-cache')),
      database: database,
    );
  }

  Future<void> _loadOnlineCacheUsage() async {
    OfficialPageCache? cache;
    OnlineChapterPageCache? onlineCache;
    try {
      cache = await _settingsCache();
      onlineCache = await _settingsOnlineCache();
      final coverCache = await _sharedCoverCache();
      final bytes =
          await cache.usedBytes +
          (await onlineCache?.usedBytes ?? 0) +
          await coverCache.usedBytes;
      if (mounted) {
        setState(() {
          _onlineCacheBytes = bytes;
          _cacheError = null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _cacheError = '读取失败 · 点按重试');
    } finally {
      cache?.dispose();
      onlineCache?.dispose();
    }
  }

  String get _onlineCacheLabel {
    if (_cacheBusy) return '清理中';
    if (_cacheError != null) return _cacheError!;
    final bytes = _onlineCacheBytes;
    if (bytes == null) return '读取中';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(0)} KB · 可清理';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB · 可清理';
  }

  Future<bool> _confirmLocalDelete(
    String title,
    String message, {
    String confirmLabel = '清空',
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(confirmLabel),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _clearOnlineCache() async {
    if (_cacheBusy) return;
    final clear = await _confirmLocalDelete(
      '清空在线图片缓存？',
      '删除已缓存的在线页图和作品封面，不删除导入漫画、收藏或阅读进度。再次查看这些图片时需联网下载。',
    );
    if (!clear || !mounted) return;
    setState(() => _cacheBusy = true);
    OfficialPageCache? cache;
    OnlineChapterPageCache? onlineCache;
    try {
      cache = await _settingsCache();
      onlineCache = await _settingsOnlineCache();
      await cache.clearOnlineCache();
      await onlineCache?.clearOnlineCache();
      await (await _sharedCoverCache()).clear();
      if (mounted) {
        setState(() {
          _onlineCacheBytes = 0;
          _cacheError = null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _cacheError = '清理失败 · 点按重试');
    } finally {
      cache?.dispose();
      onlineCache?.dispose();
      if (mounted) setState(() => _cacheBusy = false);
    }
  }

  Future<void> _clearReadingHistory() async {
    final clear = await _confirmLocalDelete(
      '清空阅读记录？',
      '删除本机所有作品的章节与页码进度，不删除导入漫画、收藏、阅读模式或在线缓存。',
    );
    if (!clear || !mounted) return;
    try {
      final database = store;
      if (database != null) {
        await database.clearReadingHistory();
        await _refreshStoreState();
      } else {
        for (final key in prefs?.getKeys() ?? <String>{}) {
          if (key.startsWith('paopao:progress:')) await prefs?.remove(key);
        }
        if (mounted) setState(() {});
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('阅读记录清理失败，请重试。')));
      }
    }
  }

  Widget _preferencesPage() {
    final defaultMode = _storeStateReady
        ? _defaultMode
        : prefs?.getString('paopao:default-mode') ?? 'ltr';
    final modeName = switch (defaultMode) {
      'rtl' => '从右向左',
      'vertical' => '纵向连续',
      _ => '从左向右',
    };
    final searches = _storeStateReady
        ? _searches.length
        : prefs?.getStringList('paopao:searches')?.length ?? 0;
    return _pageList([
      Row(
        children: [
          IconButton(
            onPressed: _back,
            tooltip: '返回我的',
            icon: Icon(Icons.arrow_back_rounded, color: StreetColor.acid),
          ),
          const Spacer(),
        ],
      ),
      SizedBox(height: 12),
      Text(
        '设置',
        key: Key('preferencesPage'),
        style: TextStyle(fontSize: 31, fontWeight: FontWeight.w900),
      ),
      const StreetSectionHead('阅读', number: '01 / READING'),
      _settingRow('默认阅读模式', modeName, _showDefaultModePicker),
      _settingRow(
        '显示页码',
        _showPageNumber ? '开启' : '关闭',
        () => _saveReaderPreference(
          'reader:show-page-number',
          (!_showPageNumber).toString(),
        ),
      ),
      _settingRow(
        '纵向页间距',
        '$_pageGap dp',
        () => _showReaderChoice('纵向页间距', 'reader:page-gap', [
          ('0', '紧凑'),
          ('8', '标准 · 8 dp'),
          ('16', '宽松 · 16 dp'),
        ]),
      ),
      const StreetSectionHead('显示', number: '02 / DISPLAY'),
      _settingRow(
        '应用主题',
        StreetTheme.isLight ? '白绿' : '黑绿',
        () => _showAppThemePicker(),
      ),
      _settingRow(
        '阅读背景',
        switch (_readerBackground) {
          'charcoal' => '炭黑',
          'warmPaper' => '暖纸',
          _ => '深墨绿',
        },
        () => _showReaderChoice('阅读背景', 'reader:background', [
          ('deepGreen', '深墨绿'),
          ('charcoal', '炭黑'),
          ('warmPaper', '暖纸'),
        ]),
      ),
      _settingRow(
        '阅读亮度',
        '${(_readerBrightness * 100).round()}%',
        _showBrightnessPicker,
      ),
      const StreetSectionHead('本机数据', number: '03 / LOCAL'),
      _settingRow('搜索历史', '$searches 条 · 可清空', () async {
        final clear = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text('清空搜索历史？'),
            content: Text('只删除本机搜索词，不删除漫画、书架或阅读进度。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text('清空'),
              ),
            ],
          ),
        );
        if (clear != true) return;
        await _clearSearchHistory();
      }),
      _settingRow('阅读记录', '查看书架', () => _selectTab(StreetTab.shelf)),
      _settingRow('清空阅读记录', '仅删除章节与页码', _clearReadingHistory),
      _settingRow(
        '在线图片缓存',
        _onlineCacheLabel,
        _cacheBusy
            ? null
            : _cacheError != null || _onlineCacheBytes == null
            ? _loadOnlineCacheUsage
            : _clearOnlineCache,
      ),
      const StreetSectionHead('关于', number: ''),
      _settingRow('关于泡泡漫画', '版本 $appDisplayVersion', _openAbout),
    ]);
  }

  Widget _minePage() {
    return _pageList([
      SizedBox(height: 4),
      const StreetSectionHead('阅读与管理', number: ''),
      _settingRow('设置', '进入', _openPreferences),
      _settingRow('内容源管理', '${sourceConfigs.length + 1} 个来源', _openSources),
      const StreetSectionHead('本地漫画', number: ''),
      _settingRow(
        '导入 ZIP / CBZ',
        importing ? '导入中' : '＋',
        importing ? null : _importZip,
      ),
      _settingRow(
        '查看书架',
        '本地 ${localBooks.length} 本',
        () => _selectTab(StreetTab.shelf),
      ),
      const StreetSectionHead('应用信息', number: ''),
      _settingRow('关于', '版本 $appDisplayVersion', _openAbout),
      _settingRow('版权与内容来源', '查看', _openCredits),
      _settingRow('版本更新', '下载地址', _showVersionUpdate),
      if (localError != null) _inlineError(localError!, _loadLocal),
    ]);
  }
}
