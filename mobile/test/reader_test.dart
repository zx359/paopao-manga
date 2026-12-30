import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/main.dart';
import 'package:paopao_manga/manga.dart';
import 'package:paopao_manga/motion.dart';
import 'package:paopao_manga/street_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeSource implements MangaSource {
  FakeSource(this.image);
  final String image;
  @override
  String get id => 'local-zip';
  @override
  String get name => '测试漫画源';
  @override
  Future<List<Comic>> comics() async => [
    const Comic(id: 'one', title: '测试', sourceId: 'local-zip'),
  ];
  @override
  Future<List<Chapter>> chapters(Comic comic) async => const [
    Chapter(id: 'one', title: '第1章', number: 1),
    Chapter(id: 'two', title: '第2章', number: 2),
  ];
  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) async => [
    ComicPage(image, local: true),
  ];
}

class FakePepperSource extends PepperCarrotSource {
  FakePepperSource(this.image);
  final String image;
  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) async => [
    ComicPage(image, local: true),
  ];
  @override
  String? chapterCredits(Chapter chapter) =>
      chapter.id == 'one' ? '翻訳: 第一章译者.' : '翻訳: 第二章译者.';
  @override
  String? chapterUrl(Chapter chapter) =>
      'https://www.peppercarrot.com/ja/webcomic/${chapter.id}.html';
}

class _PendingSource extends FakeSource {
  _PendingSource(this.pending) : super('unused');
  final Completer<List<ComicPage>> pending;
  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) => pending.future;
}

class _TwoPageSource extends FakeSource {
  _TwoPageSource() : super('unused');
  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) async => const [
    ComicPage('page-1'),
    ComicPage('page-2'),
  ];
}

class _TwoPageLocalSource extends FakeSource {
  _TwoPageLocalSource(super.image);
  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) async => [
    ComicPage(image, local: true),
    ComicPage(image, local: true),
  ];
}

class _DelayedPreviousSource extends FakeSource {
  _DelayedPreviousSource(super.image, this.previous);
  final Completer<List<ComicPage>> previous;
  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) =>
      chapter.id == 'four'
      ? previous.future
      : Future.value([ComicPage(image, local: true)]);
}

class _StatusImage extends ImageProvider<_StatusImage> {
  _StatusImage(this.status);
  final int status;
  @override
  Future<_StatusImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_StatusImage>(this);
  @override
  ImageStreamCompleter loadImage(
    _StatusImage key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(
    Future<ImageInfo>.error(
      NetworkImageLoadException(
        statusCode: status,
        uri: Uri.parse('https://example.test/expired.jpg'),
      ),
    ),
  );
}

void main() {
  late Uint8List validPng;
  setUpAll(() async {
    final image = await createTestImage(width: 2, height: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    validPng = data!.buffer.asUint8List();
  });

  testWidgets('阅读画面延伸到工具栏下方，隐藏后没有预留空带', (tester) async {
    final pending = Completer<List<ComicPage>>();
    const chapter = Chapter(id: 'one', title: '第1章', number: 1);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          source: _PendingSource(pending),
          comic: const Comic(id: 'one', title: '测试', sourceId: 'local-zip'),
          chapters: const [chapter],
          initialChapter: chapter,
          prefs: null,
          pageImageProviderBuilder: (_) => MemoryImage(validPng),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(BubbleSkeleton), findsWidgets);
    expect(
      tester
          .widget<AnimatedSlide>(
            find.byKey(const ValueKey('reader-bottom-toolbar')),
          )
          .offset
          .dy,
      1,
    );

    pending.complete([const ComicPage('page')]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    final viewportHeight = tester.getSize(find.byType(PageView)).height;
    expect(
      tester.getTopLeft(find.byType(PageView)).dy,
      lessThan(
        tester
            .getBottomRight(find.byKey(const ValueKey('reader-top-toolbar')))
            .dy,
      ),
    );
    expect(
      tester.getBottomRight(find.byType(PageView)).dy,
      greaterThan(
        tester
            .getTopLeft(find.byKey(const ValueKey('reader-bottom-toolbar')))
            .dy,
      ),
    );
    expect(
      tester
          .widget<AnimatedSlide>(
            find.byKey(const ValueKey('reader-bottom-toolbar')),
          )
          .offset,
      Offset.zero,
    );
    await tester.tapAt(const Offset(400, 300));
    await tester.pump();
    expect(
      tester
          .widget<AnimatedSlide>(
            find.byKey(const ValueKey('reader-top-toolbar')),
          )
          .offset
          .dy,
      -1,
    );
    expect(
      tester
          .widget<AnimatedSlide>(
            find.byKey(const ValueKey('reader-bottom-toolbar')),
          )
          .offset
          .dy,
      1,
    );
    expect(tester.getSize(find.byType(PageView)).height, viewportHeight);
  });

  testWidgets('滑动阅读只隐藏工具栏，结束后不当成点击重新显示', (tester) async {
    const chapter = Chapter(id: 'one', title: '第1章', number: 1);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          source: _TwoPageSource(),
          comic: const Comic(id: 'one', title: '测试', sourceId: 'local-zip'),
          chapters: const [chapter],
          initialChapter: chapter,
          prefs: null,
          pageImageProviderBuilder: (_) => MemoryImage(validPng),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(
      tester
          .widget<AnimatedSlide>(
            find.byKey(const ValueKey('reader-top-toolbar')),
          )
          .offset,
      Offset.zero,
    );
    await tester.drag(find.byType(PageView), const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<AnimatedSlide>(
            find.byKey(const ValueKey('reader-top-toolbar')),
          )
          .offset,
      const Offset(0, -1),
    );
    await tester.tapAt(const Offset(400, 300));
    await tester.pump();
    expect(
      tester
          .widget<AnimatedSlide>(
            find.byKey(const ValueKey('reader-top-toolbar')),
          )
          .offset,
      Offset.zero,
    );
  });

  testWidgets('长按和缓慢斜拖不被识别成轻点', (tester) async {
    const chapter = Chapter(id: 'one', title: '第1章', number: 1);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          source: _TwoPageSource(),
          comic: const Comic(id: 'one', title: '测试', sourceId: 'local-zip'),
          chapters: const [chapter],
          initialChapter: chapter,
          prefs: null,
          pageImageProviderBuilder: (_) => MemoryImage(validPng),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    final top = find.byKey(const ValueKey('reader-top-toolbar'));

    final hold = await tester.startGesture(const Offset(400, 300));
    await tester.pump(const Duration(milliseconds: 450));
    await hold.up();
    await tester.pump();
    expect(tester.widget<AnimatedSlide>(top).offset, Offset.zero);

    final diagonal = await tester.startGesture(const Offset(400, 300));
    await diagonal.moveBy(const Offset(-6, 6));
    await tester.pump(const Duration(milliseconds: 170));
    await diagonal.moveBy(const Offset(-6, 6));
    await tester.pump(const Duration(milliseconds: 80));
    await diagonal.up();
    await tester.pump();
    expect(tester.widget<AnimatedSlide>(top).offset, Offset.zero);

    await tester.tapAt(const Offset(400, 300));
    await tester.pump();
    expect(tester.widget<AnimatedSlide>(top).offset, const Offset(0, -1));
  });

  testWidgets('横向快甩到下一页及章边界后不重显工具栏', (tester) async {
    final dir = Directory.systemTemp.createTempSync('paopao-fling-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/page.png');
    file.writeAsBytesSync(validPng);
    const chapters = [
      Chapter(id: 'one', title: '第1章', number: 1),
      Chapter(id: 'two', title: '第2章', number: 2),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          source: _TwoPageLocalSource(file.path),
          comic: const Comic(id: 'one', title: '测试', sourceId: 'local-zip'),
          chapters: chapters,
          initialChapter: chapters.first,
          prefs: null,
          pageImageProviderBuilder: (_) => MemoryImage(validPng),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    final top = find.byKey(const ValueKey('reader-top-toolbar'));
    await tester.fling(find.byType(PageView), const Offset(-600, 0), 1600);
    await tester.pumpAndSettle();
    expect(find.text('2/2 · 1/2章'), findsOneWidget);
    expect(tester.widget<AnimatedSlide>(top).offset, const Offset(0, -1));
    await tester.fling(find.byType(PageView), const Offset(-600, 0), 1600);
    await tester.pumpAndSettle();
    expect(find.text('1/2 · 2/2章'), findsOneWidget);
    expect(tester.widget<AnimatedSlide>(top).offset, const Offset(0, -1));
  });

  testWidgets('系统减少动画时阅读工具栏转场时长为零', (tester) async {
    const chapter = Chapter(id: 'one', title: '第1章', number: 1);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: ReaderScreen(
            source: FakeSource('unused'),
            comic: const Comic(id: 'one', title: '测试', sourceId: 'local-zip'),
            chapters: const [chapter],
            initialChapter: chapter,
            prefs: null,
            pageImageProviderBuilder: (_) => MemoryImage(validPng),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      tester
          .widget<AnimatedSlide>(
            find.byKey(const ValueKey('reader-top-toolbar')),
          )
          .duration,
      Duration.zero,
    );
    expect(
      tester
          .widget<AnimatedSlide>(
            find.byKey(const ValueKey('reader-bottom-toolbar')),
          )
          .duration,
      Duration.zero,
    );
  });

  testWidgets('白绿主题工具栏可读且不改阅读背景', (tester) async {
    StreetTheme.setMode('light');
    addTearDown(() => StreetTheme.setMode('dark'));
    const chapter = Chapter(id: 'one', title: '第1章', number: 1);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        home: ReaderScreen(
          source: FakeSource('unused'),
          comic: const Comic(id: 'one', title: '测试', sourceId: 'local-zip'),
          chapters: const [chapter],
          initialChapter: chapter,
          prefs: null,
          pageImageProviderBuilder: (_) => MemoryImage(validPng),
        ),
      ),
    );
    await tester.pump();
    final top = find.byKey(const ValueKey('reader-top-toolbar'));
    final bottom = find.byKey(const ValueKey('reader-bottom-toolbar'));
    final topMaterial = tester.widget<Material>(
      find.descendant(of: top, matching: find.byType(Material)).first,
    );
    expect(topMaterial.color, StreetColor.panel);
    expect(
      tester.widget<Text>(find.text('第1章').first).style?.color,
      StreetColor.paper,
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('reader-page-number')))
          .style
          ?.color,
      StreetColor.paper,
    );
    expect(
      tester
          .widget<Container>(
            find.descendant(of: bottom, matching: find.byType(Container)).first,
          )
          .decoration,
      isA<BoxDecoration>(),
    );
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
      const Color(0xff050a07),
    );
    final systemBars = find.byKey(const ValueKey('reader-system-bars'));
    SystemUiOverlayStyle style() =>
        tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(systemBars).value;
    expect(style().statusBarColor, const Color(0xff1f2422));
    expect(style().statusBarIconBrightness, Brightness.light);
    await tester.tapAt(const Offset(400, 300));
    await tester.pump();
    expect(style().statusBarIconBrightness, Brightness.light);
  });

  testWidgets('深色阅读器同样保持浅色系统状态栏图标', (tester) async {
    const chapter = Chapter(id: 'one', title: '第1章', number: 1);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: ReaderScreen(
          source: FakeSource('unused'),
          comic: const Comic(id: 'one', title: '测试', sourceId: 'local-zip'),
          chapters: const [chapter],
          initialChapter: chapter,
          prefs: null,
          pageImageProviderBuilder: (_) => MemoryImage(validPng),
        ),
      ),
    );
    await tester.pump();
    final overlay = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
      find.byKey(const ValueKey('reader-system-bars')),
    );
    expect(overlay.value.statusBarIconBrightness, Brightness.light);
  });

  testWidgets('远程页图片请求保留来源要求的请求头', (tester) async {
    const chapterUrl = 'https://reader.example.test/chapter/1';
    final page = ComicPage.withHeaders('https://images.example.test/page.jpg', {
      'Referer': chapterUrl,
    });
    ComicPage? loaded;
    await tester.pumpWidget(
      MaterialApp(
        home: RetryablePageImage(
          page: page,
          remoteLoader: (value) async {
            loaded = value;
            return validPng;
          },
        ),
      ),
    );
    await tester.pump();
    expect(loaded?.headers, {'Referer': chapterUrl});
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('任意非官方 HTTPS 图片超时后显示重试，已显示画面不提前推进', (tester) async {
    final never = Completer<Uint8List>();
    var failed = 0;
    const page = ComicPage('https://images.example.test/slow.webp');
    await tester.pumpWidget(
      MaterialApp(
        home: RetryablePageImage(
          page: page,
          remoteLoader: (_) => never.future,
          onFailed: () => failed++,
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 26));
    await tester.pump();
    expect(find.text('图片加载失败，点击重试'), findsOneWidget);
    expect(failed, 1);
  });

  testWidgets('远程图片请求失败后出现重试，重试成功才显示页图', (tester) async {
    var requests = 0;
    const page = ComicPage('https://sn.mangafunb.fun/test.webp');
    await tester.pumpWidget(
      MaterialApp(
        home: RetryablePageImage(
          page: page,
          remoteLoader: (_) async {
            requests++;
            if (requests == 1) {
              throw const SocketException('connection timed out');
            }
            return validPng;
          },
        ),
      ),
    );
    await tester.pump();
    expect(find.text('图片加载失败，点击重试'), findsOneWidget);
    await tester.tap(find.text('图片加载失败，点击重试'));
    await tester.pump();
    await tester.pump();
    expect(requests, 2);
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('底栏章节文字打开目录并切到所选章节', (tester) async {
    final dir = Directory.systemTemp.createTempSync('paopao-chapter-picker-');
    try {
      final file = File('${dir.path}/page.png');
      file.writeAsBytesSync(validPng);
      const chapters = [
        Chapter(id: 'one', title: '第1章', number: 1),
        Chapter(id: 'two', title: '第2章', number: 2),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(
            source: FakeSource(file.path),
            comic: const Comic(id: 'one', title: '测试', sourceId: 'local-zip'),
            chapters: chapters,
            initialChapter: chapters.first,
            prefs: null,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byTooltip('章节目录'), findsNothing);
      expect(
        find.byKey(const ValueKey('reader-chapter-picker')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('reader-chapter-picker')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('章节目录'), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const ValueKey('chapter-choice-two')),
      );
      await tester.tap(find.byKey(const ValueKey('chapter-choice-two')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('第2章'), findsOneWidget);
      expect(find.text('1/1 · 2/2章'), findsOneWidget);
    } finally {
      dir.deleteSync(recursive: true);
    }
  });

  testWidgets('章末翻页进入下一章', (tester) async {
    final dir = Directory.systemTemp.createTempSync('paopao-reader-test-');
    try {
      final file = File('${dir.path}/page.png');
      file.writeAsBytesSync(validPng);
      final source = FakeSource(file.path);
      const chapters = [
        Chapter(id: 'one', title: '第1章', number: 1),
        Chapter(id: 'two', title: '第2章', number: 2),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(
            source: source,
            comic: const Comic(id: 'one', title: '测试', sourceId: 'local-zip'),
            chapters: chapters,
            initialChapter: chapters.first,
            prefs: null,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('第1章'), findsOneWidget);
      await tester.tap(find.byTooltip('下一页'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('第2章'), findsOneWidget);
    } finally {
      dir.deleteSync(recursive: true);
    }
  });

  testWidgets('横向从第5章首页右滑，异步加载后落在第4章末页', (tester) async {
    final dir = Directory.systemTemp.createTempSync('paopao-reader-prev-');
    try {
      final file = File('${dir.path}/page.png')..writeAsBytesSync(validPng);
      final pending = Completer<List<ComicPage>>();
      final source = _DelayedPreviousSource(file.path, pending);
      const chapters = [
        Chapter(id: 'one', title: '第1章', number: 1),
        Chapter(id: 'two', title: '第2章', number: 2),
        Chapter(id: 'three', title: '第3章', number: 3),
        Chapter(id: 'four', title: '第4章', number: 4),
        Chapter(id: 'five', title: '第5章', number: 5),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(
            source: source,
            comic: const Comic(id: 'one', title: '测试', sourceId: 'local-zip'),
            chapters: chapters,
            initialChapter: chapters.last,
            prefs: null,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('第5章'), findsOneWidget);
      expect(find.text('1/1 · 5/5章'), findsOneWidget);

      await tester.drag(find.byType(PageView), const Offset(650, 0));
      await tester.pump();
      expect(find.byType(ReaderLoadingSkeleton), findsWidgets);
      pending.complete([
        ComicPage(file.path, local: true),
        ComicPage(file.path, local: true),
        ComicPage(file.path, local: true),
      ]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('第4章'), findsOneWidget);
      expect(find.text('3/3 · 4/5章'), findsOneWidget);

      await tester.drag(find.byType(PageView), const Offset(-650, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('第5章'), findsOneWidget);
      expect(find.text('1/1 · 5/5章'), findsOneWidget);
    } finally {
      dir.deleteSync(recursive: true);
    }
  });

  testWidgets('右向左模式从第5章首页左滑回到第4章末页', (tester) async {
    final dir = Directory.systemTemp.createTempSync('paopao-reader-rtl-prev-');
    try {
      final file = File('${dir.path}/page.png')..writeAsBytesSync(validPng);
      SharedPreferences.setMockInitialValues({
        'paopao:mode:local-zip:one': 'rtl',
      });
      final prefs = await SharedPreferences.getInstance();
      final previous = Completer<List<ComicPage>>()
        ..complete([
          ComicPage(file.path, local: true),
          ComicPage(file.path, local: true),
        ]);
      const chapters = [
        Chapter(id: 'one', title: '第1章', number: 1),
        Chapter(id: 'two', title: '第2章', number: 2),
        Chapter(id: 'three', title: '第3章', number: 3),
        Chapter(id: 'four', title: '第4章', number: 4),
        Chapter(id: 'five', title: '第5章', number: 5),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(
            source: _DelayedPreviousSource(file.path, previous),
            comic: const Comic(id: 'one', title: '测试', sourceId: 'local-zip'),
            chapters: chapters,
            initialChapter: chapters.last,
            prefs: prefs,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.widget<PageView>(find.byType(PageView)).reverse, isTrue);
      await tester.drag(find.byType(PageView), const Offset(-650, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('第4章'), findsOneWidget);
      expect(find.text('2/2 · 4/5章'), findsOneWidget);
    } finally {
      SharedPreferences.setMockInitialValues({});
      dir.deleteSync(recursive: true);
    }
  });

  testWidgets('单页图片失败后可重试', (tester) async {
    var recovered = false;
    final validPage = validPng;
    await tester.pumpWidget(
      MaterialApp(
        home: RetryablePageImage(
          page: const ComicPage('test-page'),
          providerBuilder: () => MemoryImage(
            recovered ? validPage : Uint8List.fromList([1, 2, 3]),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('图片加载失败，点击重试'), findsOneWidget);

    recovered = true;
    await tester.tap(find.text('图片加载失败，点击重试'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('图片加载失败，点击重试'), findsNothing);
  });

  testWidgets('签名页 403 自动刷新一次并显示新图', (tester) async {
    var refreshed = false;
    var refreshCalls = 0;
    final valid = MemoryImage(validPng);
    await precacheTestImage(valid);
    await tester.pumpWidget(
      MaterialApp(
        home: RetryablePageImage(
          page: const ComicPage('https://example.test/expired.jpg'),
          providerBuilder: () => refreshed ? valid : _StatusImage(403),
          pageRefresher: (old) async {
            refreshCalls++;
            expect(old.location, 'https://example.test/expired.jpg');
            refreshed = true;
            return const ComicPage('https://example.test/fresh.jpg');
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(refreshCalls, 1);
    expect(find.text('图片加载失败，点击重试'), findsNothing);
  });

  testWidgets('签名页 429 不自动刷新，用户重试可恢复', (tester) async {
    var refreshed = false;
    var refreshCalls = 0;
    final valid = MemoryImage(validPng);
    await precacheTestImage(valid);
    await tester.pumpWidget(
      MaterialApp(
        home: RetryablePageImage(
          page: const ComicPage('https://example.test/rate-limited.jpg'),
          providerBuilder: () => refreshed ? valid : _StatusImage(429),
          pageRefresher: (_) async {
            refreshCalls++;
            refreshed = true;
            return const ComicPage('https://example.test/fresh.jpg');
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(refreshCalls, 0);
    await tester.tap(find.text('图片加载失败，点击重试'));
    await tester.pumpAndSettle();
    expect(refreshCalls, 1);
    expect(find.text('图片加载失败，点击重试'), findsNothing);
  });

  testWidgets('阅读画面不显示固定署名和许可栏', (tester) async {
    final dir = Directory.systemTemp.createTempSync('paopao-credit-test-');
    try {
      final file = File('${dir.path}/page.png');
      file.writeAsBytesSync(validPng);
      const chapters = [
        Chapter(id: 'one', title: '第1章', number: 1),
        Chapter(id: 'two', title: '第2章', number: 2),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: ReaderScreen(
            source: FakePepperSource(file.path),
            comic: const Comic(
              id: 'peppercarrot',
              title: '样本',
              sourceId: 'peppercarrot-ja',
            ),
            chapters: chapters,
            initialChapter: chapters.first,
            prefs: null,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('原作 David Revoy · 官方日文译本'), findsNothing);
      expect(find.text('翻訳: 第一章译者.'), findsNothing);
      expect(find.text('CC BY 4.0 许可 ↗'), findsNothing);
      expect(find.text('查看原章 ↗'), findsNothing);

      await tester.tap(find.byTooltip('下一页'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('第2章'), findsOneWidget);
      expect(find.text('翻訳: 第二章译者.'), findsNothing);
    } finally {
      dir.deleteSync(recursive: true);
    }
  });
}
