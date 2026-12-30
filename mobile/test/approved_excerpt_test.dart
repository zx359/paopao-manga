import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:paopao_manga/approved_excerpt_source.dart';
import 'package:paopao_manga/licensed_excerpt.dart';
import 'package:paopao_manga/manga.dart';
import 'package:paopao_manga/page_cache.dart';

void main() {
  test('held source exposes no comics or network pages', () async {
    const source = ApprovedExcerptSource();
    expect(await source.comics(), isEmpty);
    const comic = Comic(
      id: approvedExcerptComicId,
      title: approvedExcerptTitle,
      sourceId: approvedExcerptSourceId,
    );
    const chapter = Chapter(
      id: approvedExcerptChapterId,
      title: approvedExcerptChapterTitle,
      number: 1,
    );
    await expectLater(source.chapters(comic), throwsStateError);
    await expectLater(source.pages(comic, chapter), throwsStateError);

    final root = await Directory.systemTemp.createTemp('paopao-held-excerpt-');
    try {
      var requests = 0;
      final cache = OfficialPageCache(
        root,
        client: MockClient((_) async {
          requests++;
          throw StateError('held source must not request images');
        }),
      );
      final page = ComicPage(approvedExcerptPages.first.url);
      expect(identical(await cache.resolve(comic, page), page), isTrue);
      expect(requests, 0);
      expect(await root.list().toList(), isEmpty);
      cache.dispose();
    } finally {
      await root.delete(recursive: true);
    }
  });
}
