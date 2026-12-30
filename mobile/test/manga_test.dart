import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paopao_manga/manga.dart';

const signature = <int>[0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10];

File makeZip(Directory root, String filename, Map<String, List<int>> entries) {
  final archive = Archive();
  for (final entry in entries.entries) {
    archive.add(
      ArchiveFile.noCompress(entry.key, entry.value.length, entry.value),
    );
  }
  return File('${root.path}/$filename')
    ..writeAsBytesSync(ZipEncoder().encodeBytes(archive));
}

void main() {
  test('ZIP 导入分章、图片自然排序及重启后保留书库', () async {
    final root = await Directory.systemTemp.createTemp('paopao-mobile-test-');
    try {
      final zip = makeZip(root, 'book.cbz', {
        '漫画/第2章/10.png': [...signature, 10],
        '漫画/第1章/2.png': [...signature, 2],
        '漫画/第2章/2.png': [...signature, 2],
        '漫画/第1章/1.png': [...signature, 1],
      });
      final library = LocalZipSource(Directory('${root.path}/library'));
      final comic = await library.importZip(zip.path, '测试漫画');
      final chapters = await library.chapters(comic);
      expect(chapters.map((c) => c.title).toList(), ['第1章', '第2章']);
      final firstPages = await library.pages(comic, chapters.first);
      expect(
        [
          for (final page in firstPages)
            (await File(page.location).readAsBytes()).last,
        ],
        [1, 2],
      );
      final reopened = LocalZipSource(Directory('${root.path}/library'));
      expect((await reopened.comics()).single.title, '测试漫画');
      final secondPages = await reopened.pages(comic, chapters.last);
      expect(
        [
          for (final page in secondPages)
            (await File(page.location).readAsBytes()).last,
        ],
        [2, 10],
      );
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('同时导入多个 CBZ，重启后书库没有丢项或重复目录', () async {
    final root = await Directory.systemTemp.createTemp('paopao-mobile-test-');
    try {
      final zip = makeZip(root, 'book.cbz', {'1.png': signature});
      final library = LocalZipSource(Directory('${root.path}/library'));
      final imported = await Future.wait(
        List.generate(4, (i) => library.importZip(zip.path, '漫画 $i')),
      );
      expect(imported.map((comic) => comic.id).toSet().length, 4);
      final reopened = LocalZipSource(Directory('${root.path}/library'));
      final books = await reopened.comics();
      expect(books.map((comic) => comic.title).toSet(), {
        '漫画 0',
        '漫画 1',
        '漫画 2',
        '漫画 3',
      });
      for (final book in books) {
        final chapters = await reopened.chapters(book);
        final pages = await reopened.pages(book, chapters.single);
        expect(await File(pages.single.location).readAsBytes(), signature);
      }
      expect(
        Directory('${root.path}/library')
            .listSync()
            .whereType<File>()
            .map((file) => file.path.split(Platform.pathSeparator).last)
            .toList(),
        ['library.json'],
      );
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('坏图、空包和不安全路径均不进入书库，失败后仍可导入', () async {
    final root = await Directory.systemTemp.createTemp('paopao-mobile-test-');
    try {
      final library = LocalZipSource(Directory('${root.path}/library'));
      final badImage = makeZip(root, 'bad.cbz', {
        '1.png': 'not a PNG'.codeUnits,
      });
      final empty = makeZip(root, 'empty.cbz', {
        'readme.txt': 'hello'.codeUnits,
      });
      final traversal = makeZip(root, 'traversal.cbz', {
        '../escape.png': signature,
      });
      final malformed = File('${root.path}/malformed.cbz')
        ..writeAsBytesSync([1, 2, 3, 4]);
      await expectLater(
        library.importZip(badImage.path, '坏图'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        library.importZip(empty.path, '空包'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        library.importZip(traversal.path, '越界'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        library.importZip(malformed.path, '损坏包'),
        throwsA(isA<Exception>()),
      );
      expect(await library.comics(), isEmpty);
      expect(File('${root.path}/escape.png').existsSync(), isFalse);
      final good = makeZip(root, 'good.cbz', {'1.png': signature});
      final result = await library.importZip(good.path, '有效漫画');
      expect((await library.comics()).single.id, result.id);
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('索引不能写入时清理图片与临时索引', () async {
    final root = await Directory.systemTemp.createTemp('paopao-mobile-test-');
    try {
      final libraryRoot = Directory('${root.path}/library')..createSync();
      Directory('${libraryRoot.path}/library.json').createSync();
      final zip = makeZip(root, 'book.cbz', {'1.png': signature});
      final library = LocalZipSource(libraryRoot);
      await expectLater(
        library.importZip(zip.path, '无法保存'),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        libraryRoot
            .listSync()
            .map((item) => item.path.split(Platform.pathSeparator).last)
            .toList(),
        ['library.json'],
      );
      Directory('${libraryRoot.path}/library.json').deleteSync();
      expect(await library.comics(), isEmpty);
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('官方章节 HTML 提供章级署名与原章链接，缺署名返回 null', () async {
    const origin = 'https://www.peppercarrot.com';
    const firstId = 'ep01_Potion-of-Flight';
    const secondId = 'ep02_Rainbow-potions';
    const firstUrl = '$origin/ja/webcomic/$firstId.html';
    const secondUrl = '$origin/ja/webcomic/$secondId.html';
    final htmlByUrl = {
      PepperCarrotSource.catalog:
          '''
        <figure class="thumbnail"><figcaption><a href="/ja/webcomic/$firstId.html">第一章</a></figcaption></figure>
        <figure class="thumbnail"><figcaption><a href="$secondUrl">第二章</a></figcaption></figure>
        <figure class="thumbnail"><figcaption><a href="https://example.com/ja/webcomic/ep03_Fake.html">非官网</a></figcaption></figure>
      ''',
      firstUrl:
          '''
        <div class="translacredit">翻訳: <b>guruguru.</b> 協力: Hồ Nhựt Châu.</div>
        <div class="webcomic-page"><img src="$origin/0_sources/$firstId/low-res/ja_E01P01.jpg"></div>
        <div class="webcomic-page"><img src="$origin/0_sources/$firstId/low-res/ja_E01P02.jpg"></div>
      ''',
      secondUrl:
          '''
        <div class="webcomic-page"><img src="$origin/0_sources/$secondId/low-res/ja_E02P01.jpg"></div>
        <div class="webcomic-page"><img src="$origin/0_sources/$secondId/low-res/ja_E02P02.jpg"></div>
      ''',
    };
    final source = PepperCarrotSource(
      fetchHtml: (url) async => htmlByUrl[url]!,
    );
    final comic = (await source.comics()).single;
    final chapters = await source.chapters(comic);
    expect(chapters.map((chapter) => chapter.id), [firstId, secondId]);
    expect(source.chapterUrl(chapters.first), firstUrl);
    expect(source.chapterCredits(chapters.first), isNull);
    final pages = await source.pages(comic, chapters.first);
    expect(pages.length, 2);
    expect(pages.every((page) => !page.local), isTrue);
    expect(
      source.chapterCredits(chapters.first),
      '翻訳: guruguru. 協力: Hồ Nhựt Châu.',
    );
    await source.pages(comic, chapters.last);
    expect(source.chapterUrl(chapters.last), secondUrl);
    expect(source.chapterCredits(chapters.last), isNull);
  });

  test('官方章节清单共享在途请求与成功结果，失败可重试', () async {
    const origin = 'https://www.peppercarrot.com';
    const chapterId = 'ep01_Potion-of-Flight';
    const chapterUrl = '$origin/ja/webcomic/$chapterId.html';
    var chapterFetches = 0;
    var failChapter = true;
    final source = PepperCarrotSource(
      fetchHtml: (url) async {
        if (url == PepperCarrotSource.catalog) {
          return '<figure class="thumbnail"><figcaption><a href="$chapterUrl">第一章</a></figcaption></figure>';
        }
        expect(url, chapterUrl);
        chapterFetches++;
        if (failChapter) throw const HttpException('离线');
        return '''
        <div class="webcomic-page"><img src="$origin/0_sources/$chapterId/low-res/ja_E01P00.jpg"></div>
        <div class="webcomic-page"><img src="$origin/0_sources/$chapterId/low-res/ja_E01P01.jpg"></div>
      ''';
      },
    );
    final comic = (await source.comics()).single;
    final chapter = (await source.chapters(comic)).single;
    final failed = source.pages(comic, chapter);
    expect(identical(failed, source.pages(comic, chapter)), isTrue);
    await expectLater(failed, throwsA(isA<HttpException>()));
    expect(chapterFetches, 1);

    failChapter = false;
    final recovered = source.pages(comic, chapter);
    expect((await recovered).length, 2);
    expect(identical(recovered, source.pages(comic, chapter)), isTrue);
    expect(chapterFetches, 2);
    source.clearChapter(chapter);
    expect((await source.pages(comic, chapter)).length, 2);
    expect(chapterFetches, 3);
  });

  test('官网目录和页序重启后离线可读，损坏或过期元数据不回退', () async {
    final root = await Directory.systemTemp.createTemp('paopao-metadata-');
    try {
      const origin = 'https://www.peppercarrot.com';
      const chapterId = 'ep01_Potion-of-Flight';
      const chapterUrl = '$origin/ja/webcomic/$chapterId.html';
      final metadataRoot = Directory('${root.path}/official-metadata');
      var now = DateTime.utc(2026, 12, 27);
      final online = PepperCarrotSource(
        metadataRoot: metadataRoot,
        clock: () => now,
        fetchHtml: (url) async => url == PepperCarrotSource.catalog
            ? '<figure class="thumbnail"><figcaption><a href="$chapterUrl">第一章</a></figcaption></figure>'
            : '''
            <div class="translacredit">翻訳: guruguru.</div>
            <div class="webcomic-page"><img src="$origin/0_sources/$chapterId/low-res/ja_E01P00.jpg"></div>
            <div class="webcomic-page"><img src="$origin/0_sources/$chapterId/low-res/ja_E01P01.jpg"></div>
          ''',
      );
      final comic = (await online.comics()).single;
      final chapter = (await online.chapters(comic)).single;
      final originalPages = await online.pages(comic, chapter);
      expect(originalPages.length, 2);
      expect(File('${metadataRoot.path}/catalog.json').existsSync(), isTrue);
      final offline = PepperCarrotSource(
        metadataRoot: metadataRoot,
        clock: () => now,
        fetchHtml: (_) async => throw const SocketException('offline'),
      );
      final restoredChapter = (await offline.chapters(comic)).single;
      final restoredPages = await offline.pages(comic, restoredChapter);
      expect(
        restoredPages.map((page) => page.location),
        originalPages.map((page) => page.location),
      );
      expect(offline.chapterCredits(restoredChapter), '翻訳: guruguru.');

      now = now.add(const Duration(days: 31));
      final expired = PepperCarrotSource(
        metadataRoot: metadataRoot,
        clock: () => now,
        fetchHtml: (_) async => throw const SocketException('offline'),
      );
      await expectLater(
        expired.chapters(comic),
        throwsA(isA<SocketException>()),
      );
      now = DateTime.utc(2026, 12, 27);
      final catalog = File('${metadataRoot.path}/catalog.json');
      final validCatalog = await catalog.readAsString();
      await catalog.writeAsString('{broken');
      final damaged = PepperCarrotSource(
        metadataRoot: metadataRoot,
        clock: () => now,
        fetchHtml: (_) async => throw const SocketException('offline'),
      );
      await expectLater(
        damaged.chapters(comic),
        throwsA(isA<SocketException>()),
      );
      await catalog.writeAsString(validCatalog);
      await File('${metadataRoot.path}/chapter-$chapterId.json')
          .writeAsString('{broken');
      final badChapter = PepperCarrotSource(
        metadataRoot: metadataRoot,
        clock: () => now,
        fetchHtml: (_) async => throw const SocketException('offline'),
      );
      final listed = (await badChapter.chapters(comic)).single;
      await expectLater(
        badChapter.pages(comic, listed),
        throwsA(isA<SocketException>()),
      );
    } finally {
      await root.delete(recursive: true);
    }
  });
}
