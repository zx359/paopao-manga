import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/main.dart';
import 'package:paopao_manga/manga.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TwoPageSource implements MangaSource {
  _TwoPageSource(this.first, this.second);
  final String first, second;

  @override
  String get id => 'local-zip';
  @override
  String get name => '测试源';
  @override
  Future<List<Comic>> comics() async => const [
    Comic(id: 'progress-test', title: '测试', sourceId: 'local-zip'),
  ];
  @override
  Future<List<Chapter>> chapters(Comic comic) async => const [
    Chapter(id: 'one', title: '第1章', number: 1),
  ];
  @override
  Future<List<ComicPage>> pages(Comic comic, Chapter chapter) async => [
    ComicPage(first, local: true),
    ComicPage(second, local: true),
  ];
}

void main() {
  late Uint8List validPng;
  setUpAll(() async {
    final image = await createTestImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    validPng = data!.buffer.asUint8List();
    image.dispose();
  });

  testWidgets('unreadable next page must not advance saved progress', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final valid = MemoryImage(validPng);
    final broken = MemoryImage(Uint8List.fromList([1, 2, 3, 4]));
    final source = _TwoPageSource('first', 'broken');
    await precacheTestImage(valid);
    const comic = Comic(
      id: 'progress-test',
      title: '测试',
      sourceId: 'local-zip',
    );
    const chapter = Chapter(id: 'one', title: '第1章', number: 1);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderScreen(
          source: source,
          comic: comic,
          chapters: const [chapter],
          initialChapter: chapter,
          prefs: prefs,
          pageImageProviderBuilder: (page) =>
              page.location == 'first' ? valid : broken,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump();
    expect(find.text('1/2 · 1/1章'), findsOneWidget);
    expect(find.byType(RetryablePageImage), findsWidgets);
    const progressKey = 'paopao:progress:local-zip:progress-test:page';
    expect(prefs.getInt(progressKey), 0);

    await tester.tap(find.byTooltip('下一页'));
    await tester.pumpAndSettle();
    expect(find.text('2/2 · 1/1章'), findsOneWidget);
    expect(find.text('图片加载失败，点击重试'), findsOneWidget);
    expect(prefs.getInt(progressKey), 0);
  });
}
