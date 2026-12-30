import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'manga.dart';
import 'dm5_protocol.dart';
import 'experience.dart';
import 'motion.dart';
import 'page_cache.dart';
import 'online_page_cache.dart';
import 'app_database.dart';
import 'street_ui.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const PaoPaoApp());
}

class PaoPaoApp extends StatelessWidget {
  const PaoPaoApp({super.key});

  ThemeData _appTheme(bool light) {
    final background = StreetColor.background;
    final panel = StreetColor.panel;
    final ink = StreetColor.paper;
    final accent = StreetColor.acid;
    return ThemeData(
      useMaterial3: true,
      brightness: light ? Brightness.light : Brightness.dark,
      scaffoldBackgroundColor: background,
      colorScheme: ColorScheme.fromSeed(
        seedColor: accent,
        brightness: light ? Brightness.light : Brightness.dark,
        surface: panel,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: background,
        foregroundColor: ink,
        centerTitle: false,
      ),
      cardTheme: CardThemeData(
        color: panel,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.all(Radius.circular(22)),
          side: BorderSide(color: StreetColor.line),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: light ? StreetColor.canvas : panel,
        border: const OutlineInputBorder(
          borderRadius: BorderRadius.all(Radius.circular(28)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: panel,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(24)),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: panel,
        modalBackgroundColor: panel,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String>(
    valueListenable: StreetTheme.mode,
    builder: (context, mode, _) => MaterialApp(
      title: '泡泡漫画',
      debugShowCheckedModeBanner: false,
      theme: _appTheme(mode == 'light'),
      home: ExperienceScreen(
        readerLauncher:
            (
              context,
              source,
              comic,
              chapters,
              chapter,
              prefs,
              initialPage,
              store,
            ) => Navigator.push<String>(
              context,
              MaterialPageRoute(
                builder: (_) => ReaderScreen(
                  source: source,
                  comic: comic,
                  chapters: chapters,
                  initialChapter: chapter,
                  initialPage: initialPage,
                  prefs: prefs,
                  store: store,
                ),
              ),
            ),
      ),
    ),
  );
}

class ReaderScreen extends StatefulWidget {
  const ReaderScreen({
    super.key,
    required this.source,
    required this.comic,
    required this.chapters,
    required this.initialChapter,
    required this.prefs,
    this.initialPage = 0,
    this.pageImageProviderBuilder,
    this.store,
  });
  final MangaSource source;
  final Comic comic;
  final List<Chapter> chapters;
  final Chapter initialChapter;
  final SharedPreferences? prefs;
  final AppDatabase? store;
  final int initialPage;
  final ImageProvider<Object> Function(ComicPage)? pageImageProviderBuilder;
  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen> {
  final PageController controller = PageController();
  final ScrollController verticalController = ScrollController();
  final FocusNode focus = FocusNode();
  final GlobalKey verticalViewportKey = GlobalKey();
  GlobalKey verticalCenterKey = GlobalKey();
  late int chapterIndex;
  late int verticalAnchor;
  late int verticalFirst;
  late int verticalLast;
  int verticalGeneration = 0;
  int? verticalInitialPage;
  String? verticalInitialTarget;
  bool verticalInitialSettled = false;
  bool visibilityScheduled = false;
  final Map<int, List<ComicPage>> verticalChapters = {};
  final Map<int, String> verticalErrors = {};
  final Set<int> verticalLoading = {};
  final Set<String> verticalReady = {};
  final Set<String> verticalFailed = {};
  final Map<String, GlobalKey> verticalPageKeys = {};
  String? verticalSavedPage;
  GlobalKey? pendingViewportAnchor;
  double? pendingViewportAnchorY;
  double pendingViewportAnchorFraction = 0;
  double? pendingViewportPixels;
  int? pendingViewportGeneration;
  bool viewportMovedSinceFrame = false;
  bool viewportFrameResetScheduled = false;
  Future<OfficialPageCache>? officialCache;
  Future<OnlineChapterPageCache>? onlineCache;
  Future<void> progressWrite = Future<void>.value();
  List<ComicPage> pages = [];
  int pageIndex = 0;
  bool loading = true, controlsVisible = true, chromeEntered = false;
  bool horizontalSeekPending = false;
  bool readerDragInProgress = false;
  int? readerPointer;
  Offset? readerPointerStart;
  Timer? readerLongPress;
  bool suppressReaderTap = false;
  String readingMode = 'ltr';
  bool showPageNumber = true;
  double pageGap = 0;
  double readerBrightness = 1;
  String readerBackground = 'deepGreen';
  bool get vertical => readingMode == 'vertical';
  bool get rtl => readingMode == 'rtl';
  Color get readerBackgroundColor => switch (readerBackground) {
    'charcoal' => const Color(0xff202321),
    'warmPaper' => const Color(0xffe8e2d4),
    _ => const Color(0xff050a07),
  };
  String? error;
  int? retryIndex;
  Future<List<ComicPage>>? nextPages;
  final deferredPageRequests = <String, Future<ComicPage>>{};
  Set<int> readyPages = {};
  int token = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => chromeEntered = true);
    });
    chapterIndex = widget.chapters.indexWhere(
      (c) => c.id == widget.initialChapter.id,
    );
    if (chapterIndex < 0) chapterIndex = 0;
    verticalAnchor = verticalFirst = verticalLast = chapterIndex;
    readingMode =
        widget.prefs?.getString(
          'paopao:mode:${widget.comic.sourceId}:${widget.comic.id}',
        ) ??
        widget.prefs?.getString('paopao:default-mode') ??
        ((widget.prefs?.getBool('vertical') ?? false) ? 'vertical' : 'ltr');
    _applyReaderPreferenceValues(
      widget.prefs?.getString('paopao:reader:show-page-number'),
      widget.prefs?.getString('paopao:reader:page-gap'),
      widget.prefs?.getString('paopao:reader:background'),
      widget.prefs?.getString('paopao:reader:brightness'),
    );
    if (widget.source is PepperCarrotSource) {
      officialCache = getApplicationSupportDirectory().then(
        (support) => OfficialPageCache(
          Directory(p.join(support.path, 'official-page-cache')),
          database: widget.store,
        ),
      );
    } else if (widget.source is! LocalZipSource &&
        widget.store != null &&
        widget.pageImageProviderBuilder == null) {
      onlineCache = getApplicationSupportDirectory().then(
        (support) => OnlineChapterPageCache(
          Directory(p.join(support.path, 'online-chapter-page-cache')),
          database: widget.store!,
        ),
      );
    }
    verticalController.addListener(_onVerticalScroll);
    if (widget.store != null) {
      unawaited(_restoreStoreAndBegin());
    } else {
      _beginReading(widget.initialPage);
    }
  }

  Future<void> _restoreStoreAndBegin() async {
    var initialPage = widget.initialPage;
    try {
      final store = widget.store!;
      final restored = await Future.wait<Object?>([
        store.readMode(widget.comic.sourceId, widget.comic.id),
        store.readDefaultMode(),
        store.readPosition(widget.comic.sourceId, widget.comic.id),
        store.readStringPreference('reader:show-page-number'),
        store.readStringPreference('reader:page-gap'),
        store.readStringPreference('reader:background'),
        store.readStringPreference('reader:brightness'),
      ]);
      final mode = (restored[0] as String?) ?? (restored[1] as String);
      final position = restored[2] as ReaderPosition?;
      final pageNumber = restored[3] as String?;
      final gap = restored[4] as String?;
      final background = restored[5] as String?;
      final brightness = restored[6] as String?;
      if (!mounted) return;
      _applyReaderPreferenceValues(pageNumber, gap, background, brightness);
      if (mode == 'ltr' || mode == 'rtl' || mode == 'vertical') {
        readingMode = mode;
      }
      // The launcher chooses the chapter. A directory tap must not be
      // redirected to an older saved chapter.
      if (position?.chapterId == widget.initialChapter.id &&
          widget.initialPage == 0) {
        initialPage = position!.pageIndex;
      }
    } catch (_) {
      // The legacy preference is retained until a later successful migration.
    }
    if (!mounted) return;
    setState(() {});
    _beginReading(initialPage);
  }

  void _applyReaderPreferenceValues(
    String? pageNumber,
    String? gap,
    String? background,
    String? brightness,
  ) {
    if (pageNumber == 'true' || pageNumber == 'false') {
      showPageNumber = pageNumber == 'true';
    }
    final parsedGap = double.tryParse(gap ?? '');
    if (parsedGap == 0 || parsedGap == 8 || parsedGap == 16) {
      pageGap = parsedGap!;
    }
    if (background == 'deepGreen' ||
        background == 'charcoal' ||
        background == 'warmPaper') {
      readerBackground = background!;
    }
    final parsedBrightness = double.tryParse(brightness ?? '');
    if (parsedBrightness != null &&
        parsedBrightness >= 0.5 &&
        parsedBrightness <= 1) {
      readerBrightness = parsedBrightness;
    }
  }

  void _beginReading(int initialPage) {
    if (vertical) {
      verticalAnchor = verticalFirst = verticalLast = chapterIndex;
      verticalInitialPage = initialPage;
      verticalInitialTarget = _verticalPageId(chapterIndex, initialPage);
      verticalInitialSettled = false;
      verticalLoading.add(chapterIndex);
      _fetchVerticalChapter(chapterIndex, verticalGeneration);
    } else {
      _loadChapter(chapterIndex, initialPage: initialPage);
    }
  }

  @override
  void dispose() {
    readerLongPress?.cancel();
    controller.dispose();
    verticalController.dispose();
    focus.dispose();
    officialCache?.then((cache) => cache.dispose(), onError: (Object _) {});
    onlineCache?.then((cache) => cache.dispose(), onError: (Object _) {});
    super.dispose();
  }

  Future<ComicPage> _resolveOfficialPage(ComicPage page) async =>
      (await officialCache!).resolve(widget.comic, page);

  Future<ComicPage> _resolveOnlinePage(
    int chapter,
    int index,
    ComicPage page,
  ) async {
    final cache = await onlineCache!;
    if (page is DeferredDm5Page) {
      if (page.chapterId != widget.chapters[chapter].id ||
          page.pageIndex != index) {
        throw const FormatException('延迟页身份或页序无效');
      }
      final requestKey = '$chapter:$index';
      final pending = deferredPageRequests[requestKey];
      if (pending != null) return pending;
      final loading = () async {
        final fresh = await _refreshCurrentPage(chapter, index, page);
        return _resolveOnlinePage(chapter, index, fresh);
      }();
      deferredPageRequests[requestKey] = loading;
      loading.then<void>(
        (_) {
          if (identical(deferredPageRequests[requestKey], loading)) {
            deferredPageRequests.remove(requestKey);
          }
        },
        onError: (Object _, StackTrace _) {
          if (identical(deferredPageRequests[requestKey], loading)) {
            deferredPageRequests.remove(requestKey);
          }
        },
      );
      return loading;
    }
    Future<ComicPage> resolve(ComicPage current) => cache.resolve(
      source: widget.source,
      comic: widget.comic,
      chapter: widget.chapters[chapter],
      pageIndex: index,
      page: current,
    );
    try {
      return await resolve(page);
    } on OnlinePageHttpException catch (error) {
      if (widget.source is! RefreshablePageSource ||
          !{401, 403, 404, 410}.contains(error.statusCode)) {
        rethrow;
      }
      final fresh = await _refreshCurrentPage(chapter, index, page);
      return resolve(fresh);
    }
  }

  void _primeOnlineTarget(
    int chapter,
    List<ComicPage> chapterPages,
    int target,
  ) {
    final cacheFuture = onlineCache;
    if (cacheFuture == null ||
        target < 0 ||
        target >= chapterPages.length ||
        chapterPages[target].local) {
      return;
    }
    // Start the selected page before SliverList/PageView builds neighboring
    // children. The visible widget joins the same in-flight cache request.
    unawaited(
      _resolveOnlinePage(
        chapter,
        target,
        chapterPages[target],
      ).then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }

  Future<void> _invalidateOnlinePage(
    int chapter,
    int index,
    ComicPage page,
  ) async {
    if (page is DeferredDm5Page) return;
    await (await onlineCache!).invalidate(
      source: widget.source,
      comic: widget.comic,
      chapter: widget.chapters[chapter],
      pageIndex: index,
      page: page,
    );
  }

  void _prefetchOnlinePages(
    int chapter,
    List<ComicPage> pages,
    int start, {
    int limit = 6,
  }) {
    final future = onlineCache;
    if (future == null || start >= pages.length) return;
    if (pages.skip(start).take(limit).any((page) => page is DeferredDm5Page)) {
      // Deferred addresses must be refreshed first. Keep speculative DM5
      // traffic to two nearby pages, regardless of a 193-page chapter size.
      for (
        var index = start;
        index < pages.length && index < start + math.min(limit, 2);
        index++
      ) {
        unawaited(
          _resolveOnlinePage(
            chapter,
            index,
            pages[index],
          ).then<void>((_) {}, onError: (Object _, StackTrace _) {}),
        );
      }
      return;
    }
    future
        .then(
          (cache) => cache.prefetch(
            source: widget.source,
            comic: widget.comic,
            chapter: widget.chapters[chapter],
            pages: pages,
            startIndex: start,
            limit: limit,
          ),
        )
        .catchError((Object _) {});
  }

  Future<ComicPage> _refreshCurrentPage(
    int chapter,
    int index,
    ComicPage page,
  ) async {
    final source = widget.source;
    if (source is! RefreshablePageSource) return page;
    final fresh = await source.refreshPage(
      widget.comic,
      widget.chapters[chapter],
      index,
    );
    if (fresh.location.isEmpty) {
      throw const FormatException('漫画页地址为空');
    }
    if (mounted && chapter >= 0 && chapter < widget.chapters.length) {
      final visible = verticalChapters[chapter];
      if (visible != null &&
          index < visible.length &&
          visible[index].location == page.location) {
        visible[index] = fresh;
      }
      if (chapter == chapterIndex &&
          index < pages.length &&
          pages[index].location == page.location) {
        pages[index] = fresh;
      }
    }
    return fresh;
  }

  Future<void> _invalidateOfficialPage(ComicPage page) async =>
      (await officialCache!).invalidate(widget.comic, page);

  void _prefetchOfficialPages(Iterable<ComicPage> candidates) {
    final future = officialCache;
    if (future == null) return;
    future
        .then(
          (cache) => cache.prefetch(widget.comic, candidates),
          onError: (Object _) {},
        )
        .catchError((Object _) {});
  }

  Future<void> _loadChapter(
    int index, {
    bool lastPage = false,
    int initialPage = 0,
  }) async {
    if (index < 0 || index >= widget.chapters.length) return;
    final currentToken = ++token;
    setState(() {
      loading = true;
      error = null;
      retryIndex = null;
    });
    try {
      var loaded = index == chapterIndex + 1 && nextPages != null
          ? await nextPages!
          : await widget.source.pages(widget.comic, widget.chapters[index]);
      if (loaded.isEmpty && index == chapterIndex + 1) {
        loaded = await widget.source.pages(
          widget.comic,
          widget.chapters[index],
        );
      }
      if (!mounted || currentToken != token) return;
      if (loaded.isEmpty) throw const FormatException('章节没有图片');
      final targetPage = lastPage
          ? loaded.length - 1
          : initialPage.clamp(0, loaded.length - 1);
      horizontalSeekPending = true;
      setState(() {
        chapterIndex = index;
        pages = List<ComicPage>.of(loaded);
        pageIndex = targetPage;
        loading = false;
        nextPages = null;
        readyPages = {};
      });
      _primeOnlineTarget(index, loaded, targetPage);
      void seekInitialPage(Duration _) {
        if (!mounted || currentToken != token) return;
        if (!controller.hasClients) {
          WidgetsBinding.instance.addPostFrameCallback(seekInitialPage);
          return;
        }
        controller.jumpToPage(pageIndex + (chapterIndex > 0 ? 1 : 0));
        horizontalSeekPending = false;
      }

      WidgetsBinding.instance.addPostFrameCallback(seekInitialPage);
      if (loaded.length <= 2 && onlineCache == null) _prefetchNext();
    } catch (e) {
      if (mounted && currentToken == token) {
        horizontalSeekPending = false;
        setState(() {
          error = '$e';
          retryIndex = index;
          loading = false;
        });
      }
    }
  }

  void _startVertical(int index, int initialPage, {List<ComicPage>? seed}) {
    ++token;
    ++verticalGeneration;
    pendingViewportAnchor = null;
    pendingViewportAnchorY = null;
    pendingViewportAnchorFraction = 0;
    pendingViewportPixels = null;
    viewportMovedSinceFrame = false;
    if (verticalController.hasClients) verticalController.jumpTo(0);
    setState(() {
      verticalAnchor = verticalFirst = verticalLast = index;
      verticalCenterKey = GlobalKey();
      verticalInitialPage = initialPage;
      verticalInitialTarget = _verticalPageId(index, initialPage);
      verticalInitialSettled = false;
      verticalChapters.clear();
      verticalErrors.clear();
      verticalLoading.clear();
      verticalReady.clear();
      verticalFailed.clear();
      verticalPageKeys.clear();
      verticalSavedPage = null;
      chapterIndex = index;
      pageIndex = initialPage;
      pages = seed == null ? [] : List<ComicPage>.of(seed);
      loading = seed == null || seed.isEmpty;
      error = null;
      if (seed != null && seed.isNotEmpty) verticalChapters[index] = pages;
    });
    if (seed != null && seed.isNotEmpty) {
      _afterVerticalAnchorLoaded(index, initialPage);
    } else {
      _ensureVerticalChapter(index);
    }
  }

  void _afterVerticalAnchorLoaded(int index, int targetPage) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !vertical || verticalAnchor != index) return;
      _seekVerticalPage(index, targetPage, 0);
      _ensureVerticalChapter(index + 1);
      _ensureVerticalChapter(index - 1);
    });
  }

  void _ensureVerticalChapter(int index, {bool retry = false}) {
    if (!mounted ||
        !vertical ||
        index < 0 ||
        index >= widget.chapters.length ||
        verticalChapters.containsKey(index) ||
        verticalLoading.contains(index) ||
        (verticalErrors.containsKey(index) && !retry)) {
      return;
    }
    if (index != verticalAnchor &&
        index != verticalFirst - 1 &&
        index != verticalLast + 1) {
      return;
    }
    setState(() {
      verticalLoading.add(index);
      verticalErrors.remove(index);
    });
    _fetchVerticalChapter(index, verticalGeneration);
  }

  Future<void> _fetchVerticalChapter(int index, int generation) async {
    try {
      final loaded = await widget.source.pages(
        widget.comic,
        widget.chapters[index],
      );
      if (loaded.isEmpty) throw const FormatException('章节没有图片');
      if (!mounted || !vertical || generation != verticalGeneration) return;
      final initial =
          index == verticalAnchor && !verticalChapters.containsKey(index);
      final targetPage = initial
          ? (verticalInitialPage ?? 0).clamp(0, loaded.length - 1)
          : 0;
      if (initial) verticalInitialTarget = _verticalPageId(index, targetPage);
      if (!initial) _preserveVisibleVerticalPage();
      setState(() {
        verticalLoading.remove(index);
        verticalErrors.remove(index);
        verticalChapters[index] = List<ComicPage>.of(loaded);
        verticalFirst = math.min(verticalFirst, index);
        verticalLast = math.max(verticalLast, index);
        if (initial) {
          pages = verticalChapters[index]!;
          pageIndex = targetPage;
          loading = false;
          error = null;
          verticalInitialPage = null;
        }
      });
      if (initial) _primeOnlineTarget(index, loaded, targetPage);
      if (initial) _afterVerticalAnchorLoaded(index, targetPage);
      if (index != verticalAnchor) _prefetchOfficialPages(loaded.take(1));
      _scheduleVisiblePageUpdate();
    } catch (e) {
      if (!mounted || !vertical || generation != verticalGeneration) return;
      setState(() {
        verticalLoading.remove(index);
        verticalErrors[index] = '$e';
        if (index == verticalAnchor && verticalChapters.isEmpty) {
          loading = false;
          error = '$e';
          verticalInitialSettled = true;
        }
      });
    }
  }

  void _seekVerticalPage(int index, int targetPage, int attempt) {
    if (!mounted || !vertical || verticalAnchor != index || attempt > 40) {
      return;
    }
    final loaded = verticalChapters[index];
    if (loaded == null || loaded.isEmpty || !verticalController.hasClients) {
      return;
    }
    final page = targetPage.clamp(0, loaded.length - 1);
    final pageKey = _verticalPageKey(index, page);
    final pageContext = pageKey.currentContext;
    if (pageContext != null) {
      // A saved page can be a very short strip. Centering the whole page keeps
      // the viewport center on it while adjacent images are still loading.
      Scrollable.ensureVisible(
        pageContext,
        duration: Duration.zero,
        alignment: 0.5,
      );
      _scheduleVisiblePageUpdate();
      return;
    }
    final position = verticalController.position;
    final offset = math.min(
      position.maxScrollExtent,
      position.pixels + position.viewportDimension * 0.7,
    );
    if (offset <= position.pixels + 1) return;
    verticalController.jumpTo(offset);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _seekVerticalPage(index, page, attempt + 1);
    });
  }

  String _verticalPageId(int chapter, int page) =>
      '${widget.chapters[chapter].id}:$page';

  GlobalKey _verticalPageKey(int chapter, int page) => verticalPageKeys
      .putIfAbsent(_verticalPageId(chapter, page), GlobalKey.new);

  void _verticalPageReady(int chapter, int page) {
    if (!mounted || !vertical || !verticalChapters.containsKey(chapter)) return;
    final id = _verticalPageId(chapter, page);
    verticalFailed.remove(id);
    verticalReady.add(id);
    _scheduleVisiblePageUpdate();
  }

  void _verticalPageFailed(int chapter, int page) {
    if (!mounted || !vertical || !verticalChapters.containsKey(chapter)) return;
    final id = _verticalPageId(chapter, page);
    verticalReady.remove(id);
    verticalFailed.add(id);
    _scheduleVisiblePageUpdate();
  }

  void _verticalPageUnavailable(int chapter, int page) {
    if (!mounted || !vertical) return;
    verticalReady.remove(_verticalPageId(chapter, page));
    _scheduleVisiblePageUpdate();
  }

  // A page above the viewport may gain its natural height when decoding ends.
  // Keep the first visible decoded page at the same screen coordinate.
  void _preserveVisibleVerticalPage({String? changingPage}) {
    if (pendingViewportAnchor != null ||
        !verticalController.hasClients ||
        viewportMovedSinceFrame ||
        verticalController.position.isScrollingNotifier.value) {
      return;
    }
    final viewport = verticalViewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) {
      return;
    }
    final viewportTop = viewport.localToGlobal(Offset.zero).dy;
    final viewportBottom = viewportTop + viewport.size.height;
    GlobalKey? anchor;
    double? anchorY;
    var anchorFraction = 0.0;
    final initialTarget = verticalInitialTarget;
    if (initialTarget != null) {
      final targetKey = verticalPageKeys[initialTarget];
      final targetBox = targetKey?.currentContext?.findRenderObject();
      if (targetBox is RenderBox && targetBox.hasSize) {
        final top = targetBox.localToGlobal(Offset.zero).dy;
        if (top < viewportBottom && top + targetBox.size.height > viewportTop) {
          anchor = targetKey;
          anchorFraction = 0.5;
          anchorY = top + targetBox.size.height * anchorFraction;
        }
      }
    }
    if (anchor == null) {
      for (final entry in verticalPageKeys.entries) {
        if (entry.key == changingPage || !verticalReady.contains(entry.key)) {
          continue;
        }
        final box = entry.value.currentContext?.findRenderObject();
        if (box is! RenderBox || !box.hasSize) {
          continue;
        }
        final top = box.localToGlobal(Offset.zero).dy;
        if (top >= viewportBottom || top + box.size.height <= viewportTop) {
          continue;
        }
        if (anchorY == null || top < anchorY) {
          anchor = entry.value;
          anchorY = top;
        }
      }
    }
    if (anchor == null || anchorY == null) {
      return;
    }
    pendingViewportAnchor = anchor;
    pendingViewportAnchorY = anchorY;
    pendingViewportAnchorFraction = anchorFraction;
    pendingViewportPixels = verticalController.position.pixels;
    pendingViewportGeneration = verticalGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final savedAnchor = pendingViewportAnchor;
      final savedY = pendingViewportAnchorY;
      final savedFraction = pendingViewportAnchorFraction;
      final savedPixels = pendingViewportPixels;
      final savedGeneration = pendingViewportGeneration;
      pendingViewportAnchor = null;
      pendingViewportAnchorY = null;
      pendingViewportAnchorFraction = 0;
      pendingViewportPixels = null;
      pendingViewportGeneration = null;
      if (!mounted ||
          !vertical ||
          !verticalController.hasClients ||
          savedGeneration != verticalGeneration ||
          verticalController.position.isScrollingNotifier.value ||
          savedAnchor == null ||
          savedY == null ||
          savedPixels == null ||
          (verticalController.position.pixels - savedPixels).abs() > 0.5) {
        return;
      }
      final box = savedAnchor.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize) {
        return;
      }
      final shift =
          box.localToGlobal(Offset.zero).dy +
          box.size.height * savedFraction -
          savedY;
      if (shift.abs() < 0.5) {
        return;
      }
      final position = verticalController.position;
      verticalController.jumpTo(
        (position.pixels + shift).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
    });
  }

  void _scheduleVisiblePageUpdate() {
    if (visibilityScheduled || !mounted || !vertical) return;
    visibilityScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      visibilityScheduled = false;
      if (mounted && vertical) _updateVisiblePage();
    });
  }

  void _updateVisiblePage() {
    if (pendingViewportAnchor != null || viewportMovedSinceFrame) {
      _scheduleVisiblePageUpdate();
      WidgetsBinding.instance.scheduleFrame();
      return;
    }
    final viewport = verticalViewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) return;
    final viewportTop = viewport.localToGlobal(Offset.zero).dy;
    final viewportCenter = viewportTop + viewport.size.height / 2;
    final initialTarget = verticalInitialTarget;
    if (initialTarget != null) {
      final targetBox = verticalPageKeys[initialTarget]?.currentContext
          ?.findRenderObject();
      if (targetBox is! RenderBox || !targetBox.hasSize) {
        return;
      }
      final targetTop = targetBox.localToGlobal(Offset.zero).dy;
      final targetCenter = targetTop + targetBox.size.height / 2;
      final shift = targetCenter - viewportCenter;
      if (shift.abs() > 0.5 &&
          verticalController.hasClients &&
          !verticalController.position.isScrollingNotifier.value) {
        final position = verticalController.position;
        final targetOffset = (position.pixels + shift).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if ((targetOffset - position.pixels).abs() > 0.5) {
          verticalController.jumpTo(targetOffset);
          _scheduleVisiblePageUpdate();
          WidgetsBinding.instance.scheduleFrame();
          return;
        }
      }
      if (!verticalReady.contains(initialTarget) &&
          !verticalFailed.contains(initialTarget)) {
        return;
      }
      if (!verticalInitialSettled) {
        // The saved page was centered using an estimated loading height.
        // Reveal it only after decoding and the final seek have completed.
        setState(() => verticalInitialSettled = true);
      }
      if (verticalFailed.contains(initialTarget)) return;
      if (targetTop > viewportCenter ||
          targetTop + targetBox.size.height <= viewportCenter) {
        return;
      }
    }
    int? bestChapter;
    int? bestPage;
    for (final entry in verticalChapters.entries) {
      for (var page = 0; page < entry.value.length; page++) {
        if (!verticalReady.contains(_verticalPageId(entry.key, page))) continue;
        final box = _verticalPageKey(
          entry.key,
          page,
        ).currentContext?.findRenderObject();
        if (box is! RenderBox || !box.hasSize) continue;
        final top = box.localToGlobal(Offset.zero).dy;
        if (top <= viewportCenter && top + box.size.height > viewportCenter) {
          bestChapter = entry.key;
          bestPage = page;
          break;
        }
      }
      if (bestChapter != null) break;
    }
    if (bestChapter == null || bestPage == null) return;
    final marker = _verticalPageId(bestChapter, bestPage);
    if (marker == verticalSavedPage) return;
    if (chapterIndex != bestChapter || pageIndex != bestPage) {
      setState(() {
        chapterIndex = bestChapter!;
        pages = verticalChapters[bestChapter]!;
        pageIndex = bestPage!;
      });
    }
    verticalSavedPage = marker;
    _saveProgress();
    final current = verticalChapters[bestChapter]!;
    _prefetchOfficialPages(current.skip(bestPage + 1).take(2));
    _prefetchOnlinePages(bestChapter, current, bestPage + 1);
    final next = verticalChapters[bestChapter + 1];
    if (next != null) {
      _prefetchOfficialPages(next.take(1));
      _prefetchOnlinePages(bestChapter + 1, next, 0, limit: 1);
    }
  }

  void _onVerticalScroll() {
    if (!mounted || !vertical || !verticalController.hasClients) return;
    viewportMovedSinceFrame = true;
    if (!viewportFrameResetScheduled) {
      viewportFrameResetScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        viewportMovedSinceFrame = false;
        viewportFrameResetScheduled = false;
      });
    }
    _scheduleVisiblePageUpdate();
    final position = verticalController.position;
    if (position.extentAfter < position.viewportDimension * 1.5) {
      final next = verticalLast + 1;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && vertical) _ensureVerticalChapter(next);
      });
    }
    if (position.extentBefore < position.viewportDimension) {
      final previous = verticalFirst - 1;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && vertical) _ensureVerticalChapter(previous);
      });
    }
  }

  Widget _verticalBoundaryContent(int index) {
    final failed = verticalErrors[index];
    final busy = verticalLoading.contains(index);
    final label = index < verticalFirst ? '上一章' : '下一章';
    return Container(
      key: ValueKey('chapter-boundary-${widget.chapters[index].id}'),
      constraints: const BoxConstraints(minHeight: 88),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(12),
      child: busy
          ? ReaderLoadingSkeleton(
              compact: true,
              backgroundColor: readerBackgroundColor,
            )
          : TextButton.icon(
              onPressed: () => _ensureVerticalChapter(index, retry: true),
              icon: Icon(
                failed == null
                    ? Icons.expand_more_rounded
                    : Icons.refresh_rounded,
              ),
              label: Text(failed == null ? '加载$label' : '$label加载失败，点击重试'),
            ),
    );
  }

  Widget _verticalChapterSliver(int index) {
    final sliverKey = index == verticalAnchor
        ? verticalCenterKey
        : ValueKey('reader-chapter-${widget.chapters[index].id}');
    final chapterPages = verticalChapters[index];
    if (chapterPages == null) {
      return SliverToBoxAdapter(
        key: sliverKey,
        child: _verticalBoundaryContent(index),
      );
    }
    return SliverList(
      key: sliverKey,
      delegate: SliverChildBuilderDelegate((context, item) {
        // Slivers before `center` grow upward, so their children must be
        // supplied in reverse to preserve heading → page 1 → page N order.
        final logicalItem = index < verticalAnchor
            ? chapterPages.length - item
            : item;
        if (logicalItem == 0) {
          return Container(
            key: ValueKey('chapter-heading-${widget.chapters[index].id}'),
            color: const Color(0xff102018),
            padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
            child: Text(
              widget.chapters[index].title,
              style: const TextStyle(
                color: Color(0xffb8ff3d),
                fontSize: 15,
                fontWeight: FontWeight.w800,
              ),
            ),
          );
        }
        final pageNumber = logicalItem - 1;
        final page = chapterPages[pageNumber];
        return Padding(
          padding: EdgeInsets.only(bottom: pageGap),
          child: Container(
            key: _verticalPageKey(index, pageNumber),
            child: _readerTouchSurface(
              RetryablePageImage(
                key: ValueKey(
                  'reader-page-${widget.chapters[index].id}-$pageNumber',
                ),
                page: page,
                backgroundColor: readerBackgroundColor,
                verticalLayout: true,
                providerBuilder: widget.pageImageProviderBuilder == null
                    ? null
                    : () => widget.pageImageProviderBuilder!(page),
                resolver: widget.pageImageProviderBuilder != null
                    ? null
                    : officialCache != null
                    ? _resolveOfficialPage
                    : onlineCache != null
                    ? (current) =>
                          _resolveOnlinePage(index, pageNumber, current)
                    : null,
                invalidator: widget.pageImageProviderBuilder != null
                    ? null
                    : officialCache != null
                    ? _invalidateOfficialPage
                    : onlineCache != null
                    ? (current) =>
                          _invalidateOnlinePage(index, pageNumber, current)
                    : null,
                pageRefresher:
                    widget.pageImageProviderBuilder == null &&
                        widget.source is RefreshablePageSource
                    ? (current) =>
                          _refreshCurrentPage(index, pageNumber, current)
                    : null,
                onReady: () => _verticalPageReady(index, pageNumber),
                onFailed: () => _verticalPageFailed(index, pageNumber),
                onUnavailable: () =>
                    _verticalPageUnavailable(index, pageNumber),
                onBeforeResize: () => _preserveVisibleVerticalPage(
                  changingPage: _verticalPageId(index, pageNumber),
                ),
              ),
            ),
          ),
        );
      }, childCount: chapterPages.length + 1),
    );
  }

  Widget _verticalBody() {
    final slivers = <Widget>[
      if (verticalFirst > 0)
        SliverToBoxAdapter(child: _verticalBoundaryContent(verticalFirst - 1)),
      for (var index = verticalFirst; index <= verticalLast; index++)
        _verticalChapterSliver(index),
      if (verticalLast + 1 < widget.chapters.length)
        SliverToBoxAdapter(child: _verticalBoundaryContent(verticalLast + 1)),
      const SliverToBoxAdapter(child: SizedBox(height: 76)),
    ];
    return KeyedSubtree(
      key: const ValueKey('vertical-reader'),
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (notification) {
          if (notification.dragDetails != null) verticalInitialTarget = null;
          return false;
        },
        child: CustomScrollView(
          key: verticalViewportKey,
          controller: verticalController,
          center: verticalCenterKey,
          scrollCacheExtent: const ScrollCacheExtent.viewport(1),
          physics: const ClampingScrollPhysics(),
          slivers: slivers,
        ),
      ),
    );
  }

  void _prefetchNext() {
    if (chapterIndex + 1 >= widget.chapters.length || nextPages != null) return;
    if (onlineCache != null && !readyPages.contains(pageIndex)) return;
    nextPages = widget.source
        .pages(widget.comic, widget.chapters[chapterIndex + 1])
        .then((loaded) {
          if (mounted && loaded.isNotEmpty) {
            final first = loaded.first;
            _prefetchOnlinePages(chapterIndex + 1, loaded, 0, limit: 1);
            if (officialCache != null) {
              _prefetchOfficialPages(loaded.take(1));
            } else if (onlineCache == null) {
              precacheImage(
                first.local
                    ? FileImage(File(first.location))
                    : NetworkImage(first.location, headers: first.headers),
                context,
              ).catchError((_) {});
            }
          }
          return loaded;
        })
        .catchError((Object _) => <ComicPage>[]);
  }

  void _turn(int direction) {
    if (vertical) {
      if (!verticalController.hasClients) return;
      verticalInitialTarget = null;
      if (!verticalInitialSettled) {
        setState(() => verticalInitialSettled = true);
      }
      final position = verticalController.position;
      final target =
          (position.pixels + direction * position.viewportDimension * 0.85)
              .clamp(position.minScrollExtent, position.maxScrollExtent);
      if (BubbleMotion.reduced(context)) {
        verticalController.jumpTo(target);
      } else {
        verticalController.animateTo(
          target,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      }
      return;
    }
    if (loading || pages.isEmpty) return;
    final target = pageIndex + direction;
    if (target >= 0 && target < pages.length) {
      if (BubbleMotion.reduced(context)) {
        controller.jumpToPage(target);
      } else {
        controller.animateToPage(
          target,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      }
    } else if (direction > 0) {
      _loadChapter(chapterIndex + 1);
    } else if (chapterIndex > 0) {
      _loadChapter(chapterIndex - 1, lastPage: true);
    }
  }

  void _setMode(String value) {
    if (value == readingMode) return;
    final currentChapter = chapterIndex;
    final currentPage = pageIndex;
    final currentPages = pages;
    setState(() => readingMode = value);
    if (widget.store != null) {
      unawaited(_saveModeToStore(value));
    } else {
      _saveLegacyMode(value);
    }
    if (value == 'vertical') {
      _startVertical(
        currentChapter,
        currentPage,
        seed: currentPages.isEmpty ? null : currentPages,
      );
    } else {
      ++verticalGeneration;
      _loadChapter(currentChapter, initialPage: currentPage);
    }
  }

  void _saveLegacyMode(String value) {
    widget.prefs?.setString(
      'paopao:mode:${widget.comic.sourceId}:${widget.comic.id}',
      value,
    );
    widget.prefs?.setBool('vertical', value == 'vertical');
  }

  Future<void> _saveModeToStore(String value) async {
    try {
      await widget.store!.saveMode(
        widget.comic.sourceId,
        widget.comic.id,
        value,
      );
    } catch (_) {
      _saveLegacyMode(value);
    }
  }

  Future<void> _saveReaderPreference(String key, String value) async {
    try {
      if (widget.store != null) {
        await widget.store!.setStringPreference(key, value);
        return;
      }
    } catch (_) {
      // Keep the setting locally if the database is temporarily unavailable.
    }
    await widget.prefs?.setString('paopao:$key', value);
  }

  void _showReaderSettings() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: StatefulBuilder(
          builder: (context, sheetSetState) {
            void refresh(VoidCallback change) {
              if (!mounted) return;
              setState(change);
              sheetSetState(() {});
            }

            return SizedBox(
              height: math.min(MediaQuery.sizeOf(context).height * 0.72, 570),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                children: [
                  const Text(
                    '阅读设置',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
                  ),
                  const SizedBox(height: 16),
                  const Text('阅读方向'),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final (value, label) in const [
                        ('ltr', '从左向右'),
                        ('rtl', '从右向左'),
                        ('vertical', '纵向连续'),
                      ])
                        ChoiceChip(
                          key: ValueKey('reader-mode-$value'),
                          label: Text(label),
                          selected: readingMode == value,
                          onSelected: (_) {
                            _setMode(value);
                            sheetSetState(() {});
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  SwitchListTile.adaptive(
                    key: const ValueKey('reader-page-number-switch'),
                    contentPadding: EdgeInsets.zero,
                    title: const Text('显示页码'),
                    value: showPageNumber,
                    onChanged: (value) {
                      refresh(() => showPageNumber = value);
                      unawaited(
                        _saveReaderPreference(
                          'reader:show-page-number',
                          '$value',
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 10),
                  const Text('纵向页间距'),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final gap in const [0.0, 8.0, 16.0])
                        ChoiceChip(
                          key: ValueKey('reader-gap-${gap.toInt()}'),
                          label: Text('${gap.toInt()} dp'),
                          selected: pageGap == gap,
                          onSelected: (_) {
                            if (vertical) _preserveVisibleVerticalPage();
                            refresh(() => pageGap = gap);
                            _scheduleVisiblePageUpdate();
                            unawaited(
                              _saveReaderPreference(
                                'reader:page-gap',
                                '${gap.toInt()}',
                              ),
                            );
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  const Text('阅读背景'),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final (value, label) in const [
                        ('deepGreen', '深墨绿'),
                        ('charcoal', '炭灰'),
                        ('warmPaper', '暖纸色'),
                      ])
                        ChoiceChip(
                          key: ValueKey('reader-background-$value'),
                          label: Text(label),
                          selected: readerBackground == value,
                          onSelected: (_) {
                            refresh(() => readerBackground = value);
                            unawaited(
                              _saveReaderPreference('reader:background', value),
                            );
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Text('阅读画面亮度 ${(readerBrightness * 100).round()}%'),
                  Slider(
                    key: const ValueKey('reader-brightness-slider'),
                    min: 0.5,
                    max: 1,
                    divisions: 10,
                    value: readerBrightness,
                    onChanged: (value) =>
                        refresh(() => readerBrightness = value),
                    onChangeEnd: (value) => unawaited(
                      _saveReaderPreference(
                        'reader:brightness',
                        value.toStringAsFixed(2),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _shadeReader(Widget child) => Stack(
    children: [
      Positioned.fill(child: child),
      if (readerBrightness < 1)
        Positioned.fill(
          child: IgnorePointer(
            child: ColoredBox(
              key: const ValueKey('reader-brightness-shade'),
              color: const Color(0xff000000)
                  .withValues(alpha: 1 - readerBrightness),
            ),
          ),
        ),
    ],
  );

  void _saveProgress() {
    final chapter = widget.chapters[chapterIndex];
    final savedPage = pageIndex;
    if (widget.store != null) {
      progressWrite = progressWrite
          .then(
            (_) => widget.store!.savePosition(
              widget.comic.sourceId,
              widget.comic.id,
              chapter.id,
              savedPage,
              chapterNumber: chapter.number > 0 ? chapter.number : null,
            ),
          )
          .catchError((Object _) {
            _saveLegacyProgress(chapter.id, savedPage);
          });
      return;
    }
    _saveLegacyProgress(chapter.id, savedPage);
  }

  void _saveLegacyProgress(String chapterId, int savedPage) {
    final prefix =
        'paopao:progress:${widget.comic.sourceId}:${widget.comic.id}';
    widget.prefs?.setString('$prefix:chapter', chapterId);
    widget.prefs?.setInt('$prefix:page', savedPage);
    widget.prefs?.setInt('$prefix:time', DateTime.now().millisecondsSinceEpoch);
  }

  void _pageReady(String chapterId, int index) {
    if (!mounted ||
        widget.chapters[chapterIndex].id != chapterId ||
        index >= pages.length) {
      return;
    }
    readyPages.add(index);
    _prefetchOnlinePages(chapterIndex, pages, index + 1);
    if (index >= pages.length - 2) _prefetchNext();
    if (pageIndex == index) {
      _saveProgress();
    }
  }

  Widget _image(ComicPage page, int index) {
    final currentChapter = chapterIndex;
    final chapterId = widget.chapters[currentChapter].id;
    return RetryablePageImage(
      key: ValueKey('$chapterId:${page.location}'),
      page: page,
      backgroundColor: readerBackgroundColor,
      providerBuilder: widget.pageImageProviderBuilder == null
          ? null
          : () => widget.pageImageProviderBuilder!(page),
      resolver: widget.pageImageProviderBuilder != null
          ? null
          : officialCache != null
          ? _resolveOfficialPage
          : onlineCache != null
          ? (current) => _resolveOnlinePage(currentChapter, index, current)
          : null,
      invalidator: widget.pageImageProviderBuilder != null
          ? null
          : officialCache != null
          ? _invalidateOfficialPage
          : onlineCache != null
          ? (current) => _invalidateOnlinePage(currentChapter, index, current)
          : null,
      pageRefresher:
          widget.pageImageProviderBuilder == null &&
              widget.source is RefreshablePageSource
          ? (current) => _refreshCurrentPage(currentChapter, index, current)
          : null,
      onReady: () => _pageReady(chapterId, index),
    );
  }

  void _showChapters() {
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: 460,
          child: Column(
            children: [
              const Padding(
                padding: EdgeInsets.all(17),
                child: Text(
                  '章节目录',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
                ),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: widget.chapters.length,
                  itemBuilder: (_, index) => ListTile(
                    key: ValueKey(
                      'chapter-choice-${widget.chapters[index].id}',
                    ),
                    leading: Text(
                      '${index + 1}',
                      style: const TextStyle(color: Color(0xffb8ff3d)),
                    ),
                    title: Text(widget.chapters[index].title),
                    selected: index == chapterIndex,
                    onTap: () {
                      Navigator.pop(sheetContext);
                      if (vertical) {
                        _startVertical(index, 0);
                      } else {
                        _loadChapter(index);
                      }
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool _onReaderScroll(ScrollNotification notification) {
    final dragging =
        notification is ScrollStartNotification &&
        notification.dragDetails != null;
    if (dragging) {
      readerDragInProgress = true;
      suppressReaderTap = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && controlsVisible) {
          setState(() => controlsVisible = false);
        }
      });
    }
    if (notification is ScrollEndNotification && readerDragInProgress) {
      readerDragInProgress = false;
    }
    return false;
  }

  void _toggleControlsFromTap() {
    if (readerDragInProgress || suppressReaderTap) return;
    setState(() => controlsVisible = !controlsVisible);
  }

  Widget _readerTouchSurface(Widget child) => Listener(
    behavior: HitTestBehavior.opaque,
    onPointerDown: (event) {
      if (readerPointer != null) {
        suppressReaderTap = true;
        return;
      }
      readerPointer = event.pointer;
      readerPointerStart = event.position;
      suppressReaderTap = false;
      readerLongPress?.cancel();
      readerLongPress = Timer(const Duration(milliseconds: 350), () {
        suppressReaderTap = true;
      });
    },
    onPointerMove: (event) {
      if (event.pointer == readerPointer &&
          readerPointerStart != null &&
          (event.position - readerPointerStart!).distance > 8) {
        suppressReaderTap = true;
      }
    },
    onPointerUp: (event) {
      if (event.pointer != readerPointer) return;
      readerLongPress?.cancel();
      readerPointer = null;
      readerPointerStart = null;
    },
    onPointerCancel: (event) {
      readerLongPress?.cancel();
      readerPointer = null;
      readerPointerStart = null;
      suppressReaderTap = true;
    },
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _toggleControlsFromTap,
      child: child,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final chapter = widget.chapters[chapterIndex];
    final appLight = Theme.of(context).brightness == Brightness.light;
    final toolbarBackground = appLight
        ? StreetColor.panel
        : const Color(0xff102018);
    final toolbarInk = appLight ? StreetColor.paper : const Color(0xffeff8ef);
    final toolbarAccent = appLight ? StreetColor.acid : const Color(0xffb8ff3d);
    final previousIcon = vertical
        ? Icons.keyboard_arrow_up_rounded
        : rtl
        ? Icons.chevron_right_rounded
        : Icons.chevron_left_rounded;
    final nextIcon = vertical
        ? Icons.keyboard_arrow_down_rounded
        : rtl
        ? Icons.chevron_left_rounded
        : Icons.chevron_right_rounded;
    final motionDuration = BubbleMotion.duration(context, 200);
    final topVisible = controlsVisible && chromeEntered;
    final bottomVisible = topVisible && !loading && error == null;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      key: const ValueKey('reader-system-bars'),
      value: const SystemUiOverlayStyle(
        statusBarColor: Color(0xff1f2422),
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ),
      child: Scaffold(
        backgroundColor: readerBackgroundColor,
        body: SafeArea(
          child: Stack(
            children: [
              Positioned.fill(
                child: NotificationListener<ScrollNotification>(
                  onNotification: _onReaderScroll,
                  child: KeyboardListener(
                    focusNode: focus,
                    autofocus: true,
                    onKeyEvent: (event) {
                      if (event is! KeyDownEvent) return;
                      if (event.logicalKey ==
                          (vertical
                              ? LogicalKeyboardKey.arrowDown
                              : rtl
                              ? LogicalKeyboardKey.arrowLeft
                              : LogicalKeyboardKey.arrowRight)) {
                        _turn(1);
                      }
                      if (event.logicalKey ==
                          (vertical
                              ? LogicalKeyboardKey.arrowUp
                              : rtl
                              ? LogicalKeyboardKey.arrowRight
                              : LogicalKeyboardKey.arrowLeft)) {
                        _turn(-1);
                      }
                    },
                    child: vertical
                        ? Stack(
                            children: [
                              Positioned.fill(
                                child: _shadeReader(_verticalBody()),
                              ),
                              if (!verticalInitialSettled && error == null)
                                Positioned.fill(
                                  child: ColoredBox(
                                    key: ValueKey('vertical-initial-loading'),
                                    color: readerBackgroundColor,
                                    child: Stack(
                                      children: [
                                        Positioned.fill(
                                          child: ReaderLoadingSkeleton(
                                            backgroundColor:
                                                readerBackgroundColor,
                                          ),
                                        ),
                                        Align(
                                          alignment: Alignment.bottomCenter,
                                          child: Padding(
                                            padding: const EdgeInsets.only(
                                              bottom: 84,
                                            ),
                                            child: TextButton(
                                              key: const ValueKey(
                                                'vertical-skip-wait',
                                              ),
                                              onPressed: () => setState(() {
                                                verticalInitialTarget = null;
                                                verticalInitialSettled = true;
                                              }),
                                              child: const Text('手动滚动'),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          )
                        : loading
                        ? ReaderLoadingSkeleton(
                            backgroundColor: readerBackgroundColor,
                          )
                        : error != null
                        ? Center(
                            child: TextButton(
                              onPressed: () =>
                                  _loadChapter(retryIndex ?? chapterIndex),
                              child: Text('加载失败：$error\n点击重试'),
                            ),
                          )
                        : _shadeReader(
                            PageView.builder(
                              controller: controller,
                              reverse: rtl,
                              scrollDirection: Axis.horizontal,
                              itemCount:
                                  pages.length +
                                  (chapterIndex > 0 ? 1 : 0) +
                                  (chapterIndex + 1 < widget.chapters.length
                                      ? 1
                                      : 0),
                              onPageChanged: (index) {
                                if (horizontalSeekPending) return;
                                final leading = chapterIndex > 0 ? 1 : 0;
                                if (leading == 1 && index == 0) {
                                  _loadChapter(
                                    chapterIndex - 1,
                                    lastPage: true,
                                  );
                                  return;
                                }
                                if (index == pages.length + leading) {
                                  _loadChapter(chapterIndex + 1);
                                  return;
                                }
                                final logicalIndex = index - leading;
                                setState(() => pageIndex = logicalIndex);
                                if (readyPages.contains(logicalIndex)) {
                                  _saveProgress();
                                }
                                if (logicalIndex >= pages.length - 2) {
                                  _prefetchNext();
                                }
                              },
                              itemBuilder: (_, index) {
                                final logicalIndex =
                                    index - (chapterIndex > 0 ? 1 : 0);
                                return logicalIndex < 0 ||
                                        logicalIndex == pages.length
                                    ? ReaderLoadingSkeleton(
                                        backgroundColor: readerBackgroundColor,
                                      )
                                    : _readerTouchSurface(
                                        _image(
                                          pages[logicalIndex],
                                          logicalIndex,
                                        ),
                                      );
                              },
                            ),
                          ),
                  ),
                ),
              ),
              Align(
                alignment: Alignment.topCenter,
                child: IgnorePointer(
                  ignoring: !topVisible,
                  child: AnimatedSlide(
                    key: const ValueKey('reader-top-toolbar'),
                    duration: motionDuration,
                    curve: BubbleMotion.curve,
                    offset: topVisible ? Offset.zero : const Offset(0, -1),
                    child: AnimatedOpacity(
                      duration: motionDuration,
                      opacity: topVisible ? 1 : 0,
                      child: Material(
                        color: toolbarBackground,
                        child: SizedBox(
                          height: kToolbarHeight,
                          child: Row(
                            children: [
                              IconButton(
                                onPressed: () => Navigator.maybePop(context),
                                icon: const Icon(Icons.arrow_back_rounded),
                                color: toolbarInk,
                                tooltip: '返回详情',
                              ),
                              Expanded(
                                child: Text(
                                  chapter.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w900,
                                    color: toolbarInk,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Align(
                alignment: Alignment.bottomCenter,
                child: IgnorePointer(
                  ignoring: !bottomVisible,
                  child: AnimatedSlide(
                    key: const ValueKey('reader-bottom-toolbar'),
                    duration: motionDuration,
                    curve: BubbleMotion.curve,
                    offset: bottomVisible ? Offset.zero : const Offset(0, 1),
                    child: AnimatedOpacity(
                      duration: motionDuration,
                      opacity: bottomVisible ? 1 : 0,
                      child: Container(
                        height: 58,
                        decoration: BoxDecoration(
                          color: toolbarBackground,
                          border: Border(
                            top: BorderSide(color: toolbarAccent, width: 2),
                          ),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        child: Row(
                          children: [
                            IconButton(
                              onPressed: () => _turn(-1),
                              icon: Icon(previousIcon),
                              color: toolbarAccent,
                              tooltip: vertical ? '向上滚动' : '上一页',
                            ),
                            Expanded(
                              child: Tooltip(
                                message: '${chapter.title} · 点击选章',
                                child: TextButton(
                                  key: const ValueKey('reader-chapter-picker'),
                                  onPressed: _showChapters,
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Text(
                                      showPageNumber
                                          ? '${pageIndex + 1}/${pages.length} · ${chapterIndex + 1}/${widget.chapters.length}章'
                                          : '${chapterIndex + 1}/${widget.chapters.length}章',
                                      key: const ValueKey('reader-page-number'),
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: toolbarInk,
                                        fontWeight: FontWeight.w900,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            IconButton(
                              onPressed: () => _turn(1),
                              icon: Icon(nextIcon),
                              color: toolbarAccent,
                              tooltip: vertical ? '向下滚动' : '下一页',
                            ),
                            IconButton(
                              key: const ValueKey('reader-settings-button'),
                              onPressed: _showReaderSettings,
                              tooltip: '阅读设置',
                              icon: Icon(
                                Icons.tune_rounded,
                                color: toolbarAccent,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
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

/// A page-sized placeholder shown only while its chapter or image is pending.
/// Its caller owns the footprint so replacing it does not move nearby pages.
class ReaderLoadingSkeleton extends StatelessWidget {
  const ReaderLoadingSkeleton({
    super.key,
    this.compact = false,
    this.backgroundColor = const Color(0xff050a07),
  });

  final bool compact;
  final Color backgroundColor;

  @override
  Widget build(BuildContext context) {
    final paper = backgroundColor == const Color(0xffe8e2d4);
    final base = paper ? const Color(0xffd2cbbb) : const Color(0xff193a25);
    final highlight = paper ? const Color(0xffffffff) : const Color(0xffb8ff3d);
    Widget panel() =>
        BubbleSkeleton(baseColor: base, highlightColor: highlight);
    if (compact) {
      return SizedBox(height: 64, width: double.infinity, child: panel());
    }
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          Expanded(
            flex: 3,
            child: SizedBox(width: double.infinity, child: panel()),
          ),
          const SizedBox(height: 12),
          Expanded(
            flex: 2,
            child: SizedBox(width: double.infinity, child: panel()),
          ),
        ],
      ),
    );
  }
}

class RetryablePageImage extends StatefulWidget {
  const RetryablePageImage({
    super.key,
    required this.page,
    this.providerBuilder,
    this.onReady,
    this.onFailed,
    this.onUnavailable,
    this.onBeforeResize,
    this.verticalLayout = false,
    this.backgroundColor = const Color(0xff050a07),
    this.resolver,
    this.invalidator,
    this.pageRefresher,
    this.remoteLoader,
  });
  final ComicPage page;
  final ImageProvider<Object> Function()? providerBuilder;
  final VoidCallback? onReady;
  final VoidCallback? onFailed;
  final VoidCallback? onUnavailable;
  final VoidCallback? onBeforeResize;
  final bool verticalLayout;
  final Color backgroundColor;
  final Future<ComicPage> Function(ComicPage)? resolver;
  final Future<void> Function(ComicPage)? invalidator;
  final Future<ComicPage> Function(ComicPage)? pageRefresher;
  final Future<Uint8List> Function(ComicPage)? remoteLoader;

  @override
  State<RetryablePageImage> createState() => _RetryablePageImageState();
}

class _RetryablePageImageState extends State<RetryablePageImage> {
  int retries = 0;
  bool readyReported = false;
  bool failureReported = false;
  bool retrying = false;
  bool waitingBackoff = false;
  bool automaticRefreshAttempted = false;
  int transientRetries = 0;
  Future<ComicPage>? resolvedPage;
  Future<Uint8List>? remoteBytes;
  ComicPage? refreshedPage;
  http.Client? activeRemoteClient;

  @override
  void initState() {
    super.initState();
    resolvedPage = widget.resolver?.call(widget.page);
    remoteBytes = _remoteLoad(widget.page);
  }

  Future<Uint8List>? _remoteLoad(ComicPage page) {
    _cancelRemoteFetch();
    if (widget.providerBuilder != null ||
        widget.resolver != null ||
        page.local) {
      return null;
    }
    final uri = Uri.tryParse(page.location);
    if (widget.remoteLoader == null && (uri == null || uri.scheme != 'https')) {
      return null;
    }
    return (widget.remoteLoader?.call(page) ?? _fetchRemotePage(page)).timeout(
      const Duration(seconds: 25),
    );
  }

  void _cancelRemoteFetch() {
    activeRemoteClient?.close();
    activeRemoteClient = null;
  }

  Future<Uint8List> _fetchRemotePage(ComicPage page) async {
    final uri = Uri.parse(page.location);
    final client = http.Client();
    activeRemoteClient = client;
    try {
      final response = await client
          .get(uri, headers: page.headers)
          .timeout(const Duration(seconds: 25));
      if (response.statusCode != 200) {
        throw NetworkImageLoadException(
          statusCode: response.statusCode,
          uri: uri,
        );
      }
      if (response.bodyBytes.isEmpty ||
          response.bodyBytes.length > 30 * 1024 * 1024) {
        throw const FormatException('漫画页图片大小无效');
      }
      return response.bodyBytes;
    } finally {
      client.close();
      if (identical(activeRemoteClient, client)) activeRemoteClient = null;
    }
  }

  @override
  void didUpdateWidget(covariant RetryablePageImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.page.location != widget.page.location ||
        oldWidget.page.local != widget.page.local) {
      final matchesInternalRefresh =
          refreshedPage?.location == widget.page.location;
      _markUnavailable();
      readyReported = false;
      failureReported = false;
      if (!matchesInternalRefresh) automaticRefreshAttempted = false;
      transientRetries = 0;
      refreshedPage = null;
      resolvedPage = widget.resolver?.call(widget.page);
      remoteBytes = _remoteLoad(widget.page);
    }
  }

  @override
  void dispose() {
    _cancelRemoteFetch();
    _markUnavailable();
    super.dispose();
  }

  void _markUnavailable() {
    if (!readyReported) return;
    readyReported = false;
    widget.onUnavailable?.call();
  }

  Future<void> _retryResolved() async {
    if (retrying || widget.resolver == null) return;
    setState(() => retrying = true);
    try {
      await widget.invalidator?.call(widget.page);
      if (mounted) {
        _markUnavailable();
        setState(() {
          retries++;
          readyReported = false;
          failureReported = false;
          resolvedPage = widget.resolver!(widget.page);
          retrying = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => retrying = false);
    }
  }

  Future<void> _retryPage() async {
    if (retrying) return;
    _cancelRemoteFetch();
    if (widget.pageRefresher == null) {
      _markUnavailable();
      setState(() {
        retries++;
        readyReported = false;
        failureReported = false;
        remoteBytes = _remoteLoad(refreshedPage ?? widget.page);
      });
      return;
    }
    setState(() => retrying = true);
    try {
      final previous = refreshedPage ?? widget.page;
      if (!previous.local) {
        await NetworkImage(
          previous.location,
          headers: previous.headers,
        ).evict();
      }
      final fresh = await widget.pageRefresher!(refreshedPage ?? widget.page);
      if (!mounted) return;
      _markUnavailable();
      setState(() {
        refreshedPage = fresh;
        remoteBytes = _remoteLoad(fresh);
        retries++;
        readyReported = false;
        failureReported = false;
        retrying = false;
      });
    } catch (_) {
      if (mounted) setState(() => retrying = false);
    }
  }

  Widget _retryButton({ImageProvider<Object>? provider, Object? error}) {
    if (!failureReported) {
      failureReported = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onFailed?.call();
      });
    }
    final retry = Center(
      child: TextButton.icon(
        onPressed: retrying || waitingBackoff
            ? null
            : () async {
                if (error is NetworkImageLoadException &&
                    (error.statusCode == 429 || error.statusCode >= 500)) {
                  setState(() => waitingBackoff = true);
                  final delay = math.min(
                    2000,
                    350 * (1 << math.min(transientRetries, 2)),
                  );
                  transientRetries++;
                  await Future<void>.delayed(Duration(milliseconds: delay));
                  if (!mounted) return;
                  setState(() => waitingBackoff = false);
                }
                if (provider != null) await provider.evict();
                if (widget.resolver != null) {
                  await _retryResolved();
                } else if (mounted) {
                  await _retryPage();
                }
              },
        icon: const Icon(Icons.refresh),
        label: const Text('图片加载失败，点击重试'),
      ),
    );
    // Keep the same footprint as the loading placeholder. A late image error
    // must not collapse an earlier sliver and push the reader's anchor away.
    return widget.verticalLayout
        ? AspectRatio(aspectRatio: 1.2, child: retry)
        : SizedBox(child: retry);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.resolver != null) {
      return FutureBuilder<ComicPage>(
        future: resolvedPage,
        builder: (context, result) {
          if (result.hasError) return _retryButton(error: result.error);
          if (!result.hasData) {
            return widget.verticalLayout
                ? AspectRatio(
                    aspectRatio: 1.2,
                    child: BubbleSkeleton(
                      baseColor:
                          widget.backgroundColor == const Color(0xffe8e2d4)
                          ? const Color(0xffd2cbbb)
                          : const Color(0xff193a25),
                    ),
                  )
                : ReaderLoadingSkeleton(
                    backgroundColor: widget.backgroundColor,
                  );
          }
          return _decodedImage(result.data!);
        },
      );
    }
    if (remoteBytes != null) {
      return FutureBuilder<Uint8List>(
        future: remoteBytes,
        builder: (context, result) {
          if (result.hasError) {
            _markUnavailable();
            final error = result.error;
            if (!automaticRefreshAttempted &&
                widget.pageRefresher != null &&
                error is NetworkImageLoadException &&
                (error.statusCode == 401 ||
                    error.statusCode == 403 ||
                    error.statusCode == 404 ||
                    error.statusCode == 410)) {
              automaticRefreshAttempted = true;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) unawaited(_retryPage());
              });
              return widget.verticalLayout
                  ? AspectRatio(
                      aspectRatio: 1.2,
                      child: BubbleSkeleton(baseColor: const Color(0xff193a25)),
                    )
                  : ReaderLoadingSkeleton(
                      backgroundColor: widget.backgroundColor,
                    );
            }
            return _retryButton(error: result.error);
          }
          if (!result.hasData) {
            return widget.verticalLayout
                ? AspectRatio(
                    aspectRatio: 1.2,
                    child: BubbleSkeleton(baseColor: const Color(0xff193a25)),
                  )
                : ReaderLoadingSkeleton(
                    backgroundColor: widget.backgroundColor,
                  );
          }
          return _decodedImage(
            refreshedPage ?? widget.page,
            overrideProvider: MemoryImage(result.data!),
          );
        },
      );
    }
    return _decodedImage(refreshedPage ?? widget.page);
  }

  Widget _decodedImage(
    ComicPage page, {
    ImageProvider<Object>? overrideProvider,
  }) {
    final ImageProvider<Object> provider =
        overrideProvider ??
        widget.providerBuilder?.call() ??
        (page.local
            ? FileImage(File(page.location))
            : NetworkImage(page.location, headers: page.headers));
    Widget buildImage(double? width) => Image(
      key: ValueKey('${page.location}:$retries'),
      image: provider,
      width: width,
      fit: widget.verticalLayout ? BoxFit.fitWidth : BoxFit.contain,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (frame != null && !readyReported) {
          if (widget.verticalLayout) widget.onBeforeResize?.call();
          readyReported = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) widget.onReady?.call();
          });
        }
        final placeholder = widget.verticalLayout
            ? AspectRatio(
                aspectRatio: 1.2,
                child: BubbleSkeleton(
                  baseColor: widget.backgroundColor == const Color(0xffe8e2d4)
                      ? const Color(0xffd2cbbb)
                      : const Color(0xff193a25),
                ),
              )
            : ReaderLoadingSkeleton(backgroundColor: widget.backgroundColor);
        return BubbleImageFrame(
          resourceKey: '${page.location}:$retries',
          frame: frame,
          wasSynchronouslyLoaded: wasSynchronouslyLoaded,
          placeholder: placeholder,
          child: child,
        );
      },
      errorBuilder: (context, error, stackTrace) {
        if (!automaticRefreshAttempted &&
            widget.pageRefresher != null &&
            error is NetworkImageLoadException &&
            (error.statusCode == 401 ||
                error.statusCode == 403 ||
                error.statusCode == 404 ||
                error.statusCode == 410)) {
          automaticRefreshAttempted = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) unawaited(_retryPage());
          });
          return widget.verticalLayout
              ? AspectRatio(
                  aspectRatio: 1.2,
                  child: BubbleSkeleton(
                    baseColor: widget.backgroundColor == const Color(0xffe8e2d4)
                        ? const Color(0xffd2cbbb)
                        : const Color(0xff193a25),
                  ),
                )
              : ReaderLoadingSkeleton(backgroundColor: widget.backgroundColor);
        }
        _markUnavailable();
        return _retryButton(provider: provider, error: error);
      },
    );
    if (widget.verticalLayout) {
      return LayoutBuilder(
        builder: (context, constraints) => Container(
          color: widget.backgroundColor,
          width: constraints.maxWidth,
          child: buildImage(constraints.maxWidth),
        ),
      );
    }
    return Container(
      color: widget.backgroundColor,
      alignment: Alignment.center,
      child: buildImage(null),
    );
  }
}
