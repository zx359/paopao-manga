import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/experience.dart';
import 'package:paopao_manga/manga.dart';
import 'package:paopao_manga/motion.dart';

void main() {
  late Uint8List validPng;
  late Directory cacheRoot;
  late File cachedFile;
  setUpAll(() async {
    final image = await createTestImage(width: 2, height: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    validPng = bytes!.buffer.asUint8List();
    cacheRoot = await Directory.systemTemp.createTemp('paopao-cover-ui-');
    cachedFile = File('${cacheRoot.path}/cover.img');
    await cachedFile.writeAsBytes(validPng);
  });
  tearDownAll(() => cacheRoot.delete(recursive: true));

  testWidgets('failed cover leaves skeleton and retries after repair', (
    tester,
  ) async {
    final invalid = Uint8List.fromList([1, 2, 3]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 150,
            height: 180,
            child: ComicCover(
              comic: const Comic(
                id: 'a',
                title: '漫画',
                sourceId: 'test',
                cover: 'mock://cover',
              ),
              imageProviderBuilder: (retry) =>
                  MemoryImage(retry == 0 ? invalid : validPng),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('封面加载失败，点击重试'), findsOneWidget);
    await tester.tap(find.text('封面加载失败，点击重试'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('封面加载失败，点击重试'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'remote cover cache waits with skeleton then displays cached file',
    (tester) async {
      final first = Completer<File>();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 150,
              height: 180,
              child: ComicCover(
                comic: const Comic(
                  id: 'remote',
                  title: '在线漫画',
                  sourceId: 'online',
                  cover: 'https://example.org/cover.png',
                ),
                cachedFileBuilderForTest: (comic, retry) => first.future,
              ),
            ),
          ),
        ),
      );
      expect(find.byType(BubbleSkeleton), findsOneWidget);
      first.complete(cachedFile);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('封面加载失败，点击重试'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
