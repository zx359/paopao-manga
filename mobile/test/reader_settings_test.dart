import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/app_database.dart';
import 'package:paopao_manga/main.dart';
import 'package:paopao_manga/manga.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _SettingsSource implements MangaSource {
  @override String get id => 'local-zip';
  @override String get name => '设置测试';
  @override Future<List<Comic>> comics() async => const [
    Comic(id: 'settings', title: '设置测试', sourceId: 'local-zip'),
  ];
  @override Future<List<Chapter>> chapters(Comic comic) async => const [
    Chapter(id: 'one', title: '第一章', number: 1),
  ];
  @override Future<List<ComicPage>> pages(Comic comic, Chapter chapter) async =>
    const [ComicPage('one-0', local: true), ComicPage('one-1', local: true)];
}

Future<void> _pumpFrames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  late Uint8List shortPng;
  setUpAll(() async {
    final image = await createTestImage(width: 100, height: 25);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    shortPng = data!.buffer.asUint8List();
  });

  testWidgets('阅读显示设置改变画面并从 SQLite 恢复', (tester) async {
    sqfliteFfiInit();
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
      root = await Directory.systemTemp.createTemp('paopao-reader-settings-');
      store = await openAppDatabase(
        databaseRoot: Directory(p.join(root.path, 'db')),
        comicsRoot: Directory(p.join(root.path, 'comics')),
        legacyPrefs: prefs,
        factory: databaseFactoryFfi,
      );
      await store.saveMode('local-zip', 'settings', 'vertical');
    });
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await store.close();
        await root.delete(recursive: true);
      });
    });
    final provider = MemoryImage(shortPng);
    await precacheTestImage(provider);
    const chapter = Chapter(id: 'one', title: '第一章', number: 1);
    Widget reader() => MaterialApp(home: ReaderScreen(
      source: _SettingsSource(),
      comic: const Comic(id: 'settings', title: '设置测试', sourceId: 'local-zip'),
      chapters: const [chapter], initialChapter: chapter,
      prefs: prefs, store: store,
      pageImageProviderBuilder: (_) => provider,
    ));

    await tester.pumpWidget(reader());
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await _pumpFrames(tester);
    expect(find.byKey(const ValueKey('vertical-reader')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('reader-settings-button')));
    await _pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('reader-gap-16')));
    await _pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('reader-page-number-switch')));
    await _pumpFrames(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('reader-background-warmPaper')));
    await tester.tap(find.byKey(const ValueKey('reader-background-warmPaper')));
    await _pumpFrames(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('reader-brightness-slider')));
    final slider = tester.widget<Slider>(
      find.byKey(const ValueKey('reader-brightness-slider')));
    slider.onChanged!(0.5);
    slider.onChangeEnd!(0.5);
    await _pumpFrames(tester);
    Navigator.of(tester.element(
      find.byKey(const ValueKey('reader-settings-button')))).pop();
    await _pumpFrames(tester);

    expect(find.text('1/1章'), findsOneWidget);
    expect(find.text('1/2 · 1/1章'), findsNothing);
    final first = find.byKey(const ValueKey('reader-page-one-0'));
    final second = find.byKey(const ValueKey('reader-page-one-1'));
    expect(tester.getTopLeft(second).dy - tester.getBottomLeft(first).dy,
      closeTo(16, 1));
    expect(tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
      const Color(0xffe8e2d4));
    final shade = tester.widget<ColoredBox>(
      find.byKey(const ValueKey('reader-brightness-shade')));
    expect(shade.color.a, closeTo(0.5, 0.01));
    await tester.runAsync(() async {
      expect(await store.readStringPreference('reader:page-gap'), '16');
      expect(await store.readStringPreference('reader:show-page-number'), 'false');
      expect(await store.readStringPreference('reader:background'), 'warmPaper');
      expect(await store.readStringPreference('reader:brightness'), '0.50');
    });

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(reader());
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await _pumpFrames(tester);
    expect(find.text('1/1章'), findsOneWidget);
    expect(tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
      const Color(0xffe8e2d4));
    expect(tester.widget<ColoredBox>(
      find.byKey(const ValueKey('reader-brightness-shade'))).color.a,
      closeTo(0.5, 0.01));
    expect(tester.getTopLeft(find.byKey(const ValueKey('reader-page-one-1'))).dy -
      tester.getBottomLeft(find.byKey(const ValueKey('reader-page-one-0'))).dy,
      closeTo(16, 1));
  });
}
