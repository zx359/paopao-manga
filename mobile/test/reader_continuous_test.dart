import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/main.dart';
import 'package:paopao_manga/app_database.dart';
import 'package:paopao_manga/manga.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _ContinuousSource implements MangaSource {
  @override
  String get id => 'local-zip';
  @override
  String get name => '测试';
  @override
  Future<List<Comic>> comics() async => const [
    Comic(id: 'continuous', title: '测试', sourceId: 'local-zip'),
  ];
  @override
  Future<List<Chapter>> chapters(Comic comic) async => const [
    Chapter(id: 'one', title: '第一章', number: 1),
    Chapter(id: 'two', title: '第二章', number: 2),
  ];
  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) async => [
    ComicPage('${chapter.id}-0', local: true),
    ComicPage('${chapter.id}-1', local: true),
  ];
}

class _DeferredPreviousSource extends _ContinuousSource {
  _DeferredPreviousSource(this.previous);
  final Completer<List<ComicPage>> previous;
  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) =>
      chapter.id == 'one' ? previous.future : super.pages(comic, chapter);
}

class _FlakyNextSource extends _ContinuousSource {
  int nextAttempts = 0;
  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) async {
    if (chapter.id == 'two' && nextAttempts++ == 0) {
      throw const FormatException('受控章节失败');
    }
    return super.pages(comic, chapter);
  }
}

class _ShortStripSource implements MangaSource {
  @override
  String get id => 'local-zip';
  @override
  String get name => '短页测试';
  @override
  Future<List<Comic>> comics() async => const [
    Comic(id: 'short-strip', title: '短页测试', sourceId: 'local-zip'),
  ];
  @override
  Future<List<Chapter>> chapters(Comic comic) async => const [
    Chapter(id: 'strip', title: '短页章', number: 1),
  ];
  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) async => [
    for (var index = 0; index < 5; index++)
      ComicPage('strip-$index', local: true),
  ];
}

class _DeferredNextShortSource extends _ShortStripSource {
  _DeferredNextShortSource(this.nextPages);
  final Completer<List<ComicPage>> nextPages;
  @override
  Future<List<Chapter>> chapters(Comic comic) async => const [
    Chapter(id: 'strip', title: '短页章', number: 1),
    Chapter(id: 'next', title: '下一章', number: 2),
  ];
  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) =>
      chapter.id == 'next' ? nextPages.future : super.pages(comic, chapter);
}

class _DelayedImage extends ImageProvider<_DelayedImage> {
  _DelayedImage(this.image, this.gate, {this.fail = false});
  final ui.Image image;
  final Completer<void> gate;
  final bool fail;

  @override
  Future<_DelayedImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_DelayedImage>(this);

  @override
  ImageStreamCompleter loadImage(
    _DelayedImage key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(
    gate.future.then((_) {
      if (fail) throw const FormatException('受控图片失败');
      return ImageInfo(image: image.clone());
    }),
  );
}

Future<Uint8List> _png(int width, int height) async {
  final image = await createTestImage(width: width, height: height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  late Uint8List portraitPng;
  late Uint8List landscapePng;
  late Uint8List shortPng;
  late ui.Image tallImage;
  setUpAll(() async {
    sqfliteFfiInit();
    portraitPng = await _png(100, 200);
    landscapePng = await _png(200, 100);
    shortPng = await _png(100, 25);
    tallImage = await createTestImage(width: 100, height: 300);
  });
  tearDownAll(() => tallImage.dispose());

  testWidgets('纵向图片按原始比例连续排布，滚动停在任意位置', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    SharedPreferences.setMockInitialValues({
      'paopao:mode:local-zip:continuous': 'vertical',
    });
    final prefs = await SharedPreferences.getInstance();
    final portrait = MemoryImage(portraitPng);
    final landscape = MemoryImage(landscapePng);
    await precacheTestImage(portrait);
    await precacheTestImage(landscape);
    const chapters = [
      Chapter(id: 'one', title: '第一章', number: 1),
      Chapter(id: 'two', title: '第二章', number: 2),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          source: _ContinuousSource(),
          comic: const Comic(
            id: 'continuous',
            title: '测试',
            sourceId: 'local-zip',
          ),
          chapters: chapters,
          initialChapter: chapters.first,
          prefs: prefs,
          pageImageProviderBuilder: (page) =>
              page.location.endsWith('-0') ? portrait : landscape,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('vertical-reader')), findsOneWidget);
    expect(find.byType(PageView), findsNothing);
    final first = tester.getSize(
      find.byKey(const ValueKey('reader-page-one-0')),
    );
    expect(first.width, closeTo(390, 1));
    expect(first.height, closeTo(780, 2));
    final scrollable = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byKey(const ValueKey('vertical-reader')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    final before = scrollable.position.pixels;
    await tester.drag(
      find.byKey(const ValueKey('vertical-reader')),
      const Offset(0, -70),
    );
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels - before, closeTo(50, 5));
    expect(prefs.getInt('paopao:progress:local-zip:continuous:page'), 0);
  });

  testWidgets('纵向长拖与惯性不重显工具栏，轻点才重显', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    SharedPreferences.setMockInitialValues({
      'paopao:mode:local-zip:short-strip': 'vertical',
    });
    final prefs = await SharedPreferences.getInstance();
    final ready = MemoryImage(portraitPng);
    await precacheTestImage(ready);
    const chapter = Chapter(id: 'strip', title: '短页章', number: 1);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          source: _ShortStripSource(),
          comic: const Comic(
            id: 'short-strip',
            title: '测试',
            sourceId: 'local-zip',
          ),
          chapters: const [chapter],
          initialChapter: chapter,
          prefs: prefs,
          pageImageProviderBuilder: (_) => ready,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final top = find.byKey(const ValueKey('reader-top-toolbar'));
    expect(tester.widget<AnimatedSlide>(top).offset, Offset.zero);

    final gesture = await tester.startGesture(const Offset(200, 560));
    await gesture.moveBy(const Offset(0, -120));
    await tester.pump(const Duration(milliseconds: 250));
    await gesture.moveBy(const Offset(0, -260));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.widget<AnimatedSlide>(top).offset, const Offset(0, -1));

    await tester.tapAt(const Offset(200, 410));
    await tester.pump();
    expect(tester.widget<AnimatedSlide>(top).offset, Offset.zero);
  });

  testWidgets('视窗上方延迟图片变高时已解码页保持屏幕位置', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    SharedPreferences.setMockInitialValues({
      'paopao:mode:local-zip:continuous': 'vertical',
    });
    final prefs = await SharedPreferences.getInstance();
    final gate = Completer<void>();
    final delayed = _DelayedImage(tallImage, gate);
    final ready = MemoryImage(portraitPng);
    await precacheTestImage(ready);
    const chapters = [
      Chapter(id: 'one', title: '第一章', number: 1),
      Chapter(id: 'two', title: '第二章', number: 2),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          source: _ContinuousSource(),
          comic: const Comic(
            id: 'continuous',
            title: '测试',
            sourceId: 'local-zip',
          ),
          chapters: chapters,
          initialChapter: chapters.first,
          prefs: prefs,
          pageImageProviderBuilder: (page) =>
              page.location == 'one-0' ? delayed : ready,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const ValueKey('vertical-skip-wait')));
    await tester.pump();
    final reader = find.byKey(const ValueKey('vertical-reader'));
    await tester.drag(reader, const Offset(0, -300));
    await tester.pump(const Duration(milliseconds: 100));
    final visible = find.byKey(const ValueKey('reader-page-one-1'));
    expect(visible, findsOneWidget);
    final before = tester.getTopLeft(visible).dy;
    expect(before, lessThan(844));
    gate.complete();
    await tester.pumpAndSettle();
    final after = tester.getTopLeft(visible).dy;
    expect((after - before).abs(), lessThanOrEqualTo(4));
  });

  testWidgets('前章异步接入后当前章不回顶且可向上滚回', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    SharedPreferences.setMockInitialValues({
      'paopao:mode:local-zip:continuous': 'vertical',
    });
    final prefs = await SharedPreferences.getInstance();
    final previous = Completer<List<ComicPage>>();
    final ready = MemoryImage(portraitPng);
    await precacheTestImage(ready);
    const chapters = [
      Chapter(id: 'one', title: '第一章', number: 1),
      Chapter(id: 'two', title: '第二章', number: 2),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          source: _DeferredPreviousSource(previous),
          comic: const Comic(
            id: 'continuous',
            title: '测试',
            sourceId: 'local-zip',
          ),
          chapters: chapters,
          initialChapter: chapters.last,
          prefs: prefs,
          pageImageProviderBuilder: (_) => ready,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final current = find.byKey(const ValueKey('reader-page-two-0'));
    expect(current, findsOneWidget);
    final before = tester.getTopLeft(current).dy;
    previous.complete([
      const ComicPage('one-0', local: true),
      const ComicPage('one-1', local: true),
    ]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final after = tester.getTopLeft(current).dy;
    expect((after - before).abs(), lessThanOrEqualTo(4));
    await tester.drag(
      find.byKey(const ValueKey('vertical-reader')),
      const Offset(0, 450),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('reader-page-one-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-page-two-0')), findsOneWidget);
  });

  testWidgets('纵向底栏选章后仍可连续向上回看前章', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    SharedPreferences.setMockInitialValues({
      'paopao:mode:local-zip:continuous': 'vertical',
    });
    final prefs = await SharedPreferences.getInstance();
    final ready = MemoryImage(portraitPng);
    await precacheTestImage(ready);
    const chapters = [
      Chapter(id: 'one', title: '第一章', number: 1),
      Chapter(id: 'two', title: '第二章', number: 2),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          source: _ContinuousSource(),
          comic: const Comic(
            id: 'continuous',
            title: '测试',
            sourceId: 'local-zip',
          ),
          chapters: chapters,
          initialChapter: chapters.first,
          prefs: prefs,
          pageImageProviderBuilder: (_) => ready,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reader-chapter-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chapter-choice-two')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('vertical-reader')), findsOneWidget);
    expect(find.text('1/2 · 2/2章'), findsOneWidget);
    await tester.drag(
      find.byKey(const ValueKey('vertical-reader')),
      const Offset(0, 500),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('reader-page-one-1')), findsOneWidget);
  });

  testWidgets('SQLite 中的章节和阅读模式在重新打开时恢复', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    late Directory root;
    late AppDatabase store;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('paopao-reader-store-');
      store = await openAppDatabase(
        databaseRoot: Directory(p.join(root.path, 'db')),
        comicsRoot: Directory(p.join(root.path, 'comics')),
        legacyPrefs: prefs,
        factory: databaseFactoryFfi,
      );
      await store.saveMode('local-zip', 'continuous', 'vertical');
      await store.savePosition('local-zip', 'continuous', 'two', 1);
    });
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await store.close();
        await root.delete(recursive: true);
      });
    });
    final ready = MemoryImage(portraitPng);
    await precacheTestImage(ready);
    const chapters = [
      Chapter(id: 'one', title: '第一章', number: 1),
      Chapter(id: 'two', title: '第二章', number: 2),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          source: _ContinuousSource(),
          comic: const Comic(
            id: 'continuous',
            title: '测试',
            sourceId: 'local-zip',
          ),
          chapters: chapters,
          initialChapter: chapters.last,
          prefs: prefs,
          store: store,
          pageImageProviderBuilder: (_) => ready,
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('vertical-reader')), findsOneWidget);
    expect(find.text('第二章'), findsWidgets);
    expect(find.text('2/2 · 2/2章'), findsOneWidget);
    await tester.drag(
      find.byKey(const ValueKey('vertical-reader')),
      const Offset(0, 1200),
    );
    await tester.pumpAndSettle();
    expect(find.text('1/2 · 2/2章'), findsOneWidget);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final saved = await store.readPosition('local-zip', 'continuous');
      expect(saved?.pageIndex, 0);
      expect(saved?.chapterNumber, 2);
    });
  });

  testWidgets('下一章失败只在边界重试且可继续原章阅读', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    SharedPreferences.setMockInitialValues({
      'paopao:mode:local-zip:continuous': 'vertical',
    });
    final prefs = await SharedPreferences.getInstance();
    final source = _FlakyNextSource();
    final ready = MemoryImage(portraitPng);
    await precacheTestImage(ready);
    const chapters = [
      Chapter(id: 'one', title: '第一章', number: 1),
      Chapter(id: 'two', title: '第二章', number: 2),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          source: source,
          comic: const Comic(
            id: 'continuous',
            title: '测试',
            sourceId: 'local-zip',
          ),
          chapters: chapters,
          initialChapter: chapters.first,
          prefs: prefs,
          pageImageProviderBuilder: (_) => ready,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final reader = find.byKey(const ValueKey('vertical-reader'));
    await tester.drag(reader, const Offset(0, -1000));
    await tester.pumpAndSettle();
    final retry = find.text('下一章加载失败，点击重试');
    expect(retry, findsOneWidget);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(source.nextAttempts, 2);
    expect(find.byKey(const ValueKey('chapter-heading-two')), findsOneWidget);
    await tester.drag(reader, const Offset(0, 500));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('reader-page-one-1')), findsOneWidget);
  });

  testWidgets('短恢复页居中后相邻图片晚到或失败不移动画格与 SQLite 进度', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    late Directory root;
    late AppDatabase store;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('paopao-short-resume-');
      store = await openAppDatabase(
        databaseRoot: Directory(p.join(root.path, 'db')),
        comicsRoot: Directory(p.join(root.path, 'comics')),
        legacyPrefs: prefs,
        factory: databaseFactoryFfi,
      );
      await store.saveMode('local-zip', 'short-strip', 'vertical');
      await store.savePosition('local-zip', 'short-strip', 'strip', 1);
    });
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await store.close();
        await root.delete(recursive: true);
      });
    });
    final aboveGate = Completer<void>();
    final belowGate = Completer<void>();
    final above = _DelayedImage(tallImage, aboveGate, fail: true);
    final below = _DelayedImage(tallImage, belowGate);
    final short = MemoryImage(shortPng);
    await precacheTestImage(short);
    const chapter = Chapter(id: 'strip', title: '短页章', number: 1);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          source: _ShortStripSource(),
          comic: const Comic(
            id: 'short-strip',
            title: '短页测试',
            sourceId: 'local-zip',
          ),
          chapters: const [chapter],
          initialChapter: chapter,
          prefs: prefs,
          store: store,
          pageImageProviderBuilder: (page) => switch (page.location) {
            'strip-0' => above,
            'strip-2' => below,
            _ => short,
          },
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final target = find.byKey(const ValueKey('reader-page-strip-1'));
    expect(target, findsOneWidget);
    final before = tester.getCenter(target).dy;
    expect(find.text('2/5 · 1/1章'), findsOneWidget);
    belowGate.complete();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('2/5 · 1/1章'), findsOneWidget);
    expect((tester.getCenter(target).dy - before).abs(), lessThanOrEqualTo(4));
    final scrollable = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byKey(const ValueKey('vertical-reader')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    // Models a sliver offset correction caused by a late size estimate.
    scrollable.position.jumpTo(scrollable.position.pixels + 120);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect((tester.getCenter(target).dy - before).abs(), lessThanOrEqualTo(4));
    expect(find.text('2/5 · 1/1章'), findsOneWidget);
    aboveGate.complete();
    await tester.pumpAndSettle();
    expect(find.text('图片加载失败，点击重试'), findsOneWidget);
    expect(find.text('2/5 · 1/1章'), findsOneWidget);
    expect((tester.getCenter(target).dy - before).abs(), lessThanOrEqualTo(4));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(
        (await store.readPosition('local-zip', 'short-strip'))?.pageIndex,
        1,
      );
    });
  });

  testWidgets('恢复目标页延迟解码时先遮住前页，定位完成后画面不漂移', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    late Directory root;
    late AppDatabase store;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('paopao-early-resume-');
      store = await openAppDatabase(
        databaseRoot: Directory(p.join(root.path, 'db')),
        comicsRoot: Directory(p.join(root.path, 'comics')),
        legacyPrefs: prefs,
        factory: databaseFactoryFfi,
      );
      await store.saveMode('local-zip', 'short-strip', 'vertical');
      await store.savePosition('local-zip', 'short-strip', 'strip', 3);
    });
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await store.close();
        await root.delete(recursive: true);
      });
    });
    final gate = Completer<void>();
    final targetImage = _DelayedImage(tallImage, gate);
    final previousImage = MemoryImage(portraitPng);
    await precacheTestImage(previousImage);
    const chapter = Chapter(id: 'strip', title: '短页章', number: 1);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          source: _ShortStripSource(),
          comic: const Comic(
            id: 'short-strip',
            title: '短页测试',
            sourceId: 'local-zip',
          ),
          chapters: const [chapter],
          initialChapter: chapter,
          prefs: prefs,
          store: store,
          pageImageProviderBuilder: (page) =>
              page.location == 'strip-3' ? targetImage : previousImage,
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // The preceding page is laid out, but must not be shown while the saved
    // page still has an estimated height and a second seek is pending.
    expect(find.byKey(const ValueKey('reader-page-strip-2')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('vertical-initial-loading')),
      findsOneWidget,
    );
    expect(find.text('4/5 · 1/1章'), findsOneWidget);
    await tester.runAsync(() async {
      expect(
        (await store.readPosition('local-zip', 'short-strip'))?.pageIndex,
        3,
      );
    });

    gate.complete();
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('vertical-initial-loading')),
      findsNothing,
    );
    final target = find.byKey(const ValueKey('reader-page-strip-3'));
    final settledY = tester.getCenter(target).dy;
    await tester.pump(const Duration(seconds: 2));
    expect(
      (tester.getCenter(target).dy - settledY).abs(),
      lessThanOrEqualTo(4),
    );
    await tester.runAsync(() async {
      expect(
        (await store.readPosition('local-zip', 'short-strip'))?.pageIndex,
        3,
      );
    });
  });

  testWidgets('恢复目标页加载失败后显示页内重试', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    SharedPreferences.setMockInitialValues({
      'paopao:mode:local-zip:short-strip': 'vertical',
    });
    final prefs = await SharedPreferences.getInstance();
    final gate = Completer<void>();
    final failed = _DelayedImage(tallImage, gate, fail: true);
    final ready = MemoryImage(shortPng);
    await precacheTestImage(ready);
    const chapter = Chapter(id: 'strip', title: '短页章', number: 1);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          source: _ShortStripSource(),
          comic: const Comic(
            id: 'short-strip',
            title: '短页测试',
            sourceId: 'local-zip',
          ),
          chapters: const [chapter],
          initialChapter: chapter,
          initialPage: 1,
          prefs: prefs,
          pageImageProviderBuilder: (page) =>
              page.location == 'strip-1' ? failed : ready,
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(
      find.byKey(const ValueKey('vertical-initial-loading')),
      findsOneWidget,
    );
    gate.complete();
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('vertical-initial-loading')),
      findsNothing,
    );
    expect(find.text('图片加载失败，点击重试'), findsOneWidget);
    expect(prefs.getInt('paopao:progress:local-zip:short-strip:page'), isNull);
  });

  testWidgets('恢复页已解码后下一章边界加载不移动画格', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    SharedPreferences.setMockInitialValues({
      'paopao:mode:local-zip:short-strip': 'vertical',
    });
    final prefs = await SharedPreferences.getInstance();
    final next = Completer<List<ComicPage>>();
    final source = _DeferredNextShortSource(next);
    final short = MemoryImage(shortPng);
    final portrait = MemoryImage(portraitPng);
    await precacheTestImage(short);
    await precacheTestImage(portrait);
    const chapters = [
      Chapter(id: 'strip', title: '短页章', number: 1),
      Chapter(id: 'next', title: '下一章', number: 2),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          source: source,
          comic: const Comic(
            id: 'short-strip',
            title: '短页测试',
            sourceId: 'local-zip',
          ),
          chapters: chapters,
          initialChapter: chapters.first,
          initialPage: 1,
          prefs: prefs,
          pageImageProviderBuilder: (page) =>
              page.location.startsWith('next') ? portrait : short,
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final target = find.byKey(const ValueKey('reader-page-strip-1'));
    expect(target, findsOneWidget);
    final before = tester.getCenter(target).dy;
    next.complete([
      const ComicPage('next-0', local: true),
      const ComicPage('next-1', local: true),
    ]);
    await tester.pumpAndSettle();
    expect((tester.getCenter(target).dy - before).abs(), lessThanOrEqualTo(4));
    expect(find.text('2/5 · 1/2章'), findsOneWidget);
  });
}
