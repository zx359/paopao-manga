import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paopao_manga/manga.dart';

const _pngHeader = <int>[0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10];

File _zip(Directory root, String name, Map<String, List<int>> entries) {
  final archive = Archive();
  for (final entry in entries.entries) {
    archive.add(
      ArchiveFile.noCompress(entry.key, entry.value.length, entry.value),
    );
  }
  return File('${root.path}/$name')
    ..writeAsBytesSync(ZipEncoder().encodeBytes(archive));
}

void main() {
  test(
    'repeated imports retain both independent books and readable pages',
    () async {
      final root = await Directory.systemTemp.createTemp('paopao-repeat-');
      try {
        final archive = _zip(root, 'same.cbz', {'1.png': _pngHeader});
        final source = LocalZipSource(Directory('${root.path}/library'));
        final first = await source.importZip(archive.path, 'Same');
        final second = await source.importZip(archive.path, 'Same');
        expect(first.id, isNot(second.id));
        final reopened = LocalZipSource(Directory('${root.path}/library'));
        final books = await reopened.comics();
        expect(books.length, 2);
        for (final book in books) {
          final chapter = (await reopened.chapters(book)).single;
          final page = (await reopened.pages(book, chapter)).single;
          expect(await File(page.location).readAsBytes(), _pngHeader);
        }
      } finally {
        await root.delete(recursive: true);
      }
    },
  );

  test(
    'two source instances sharing one root preserve concurrent imports',
    () async {
      final root = await Directory.systemTemp.createTemp('paopao-shared-root-');
      try {
        final archive = _zip(root, 'same.cbz', {'1.png': _pngHeader});
        final libraryRoot = Directory('${root.path}/library');
        final first = LocalZipSource(libraryRoot);
        final second = LocalZipSource(libraryRoot);
        final results = await Future.wait([
          for (var i = 0; i < 4; i++) first.importZip(archive.path, 'A$i'),
          for (var i = 0; i < 4; i++) second.importZip(archive.path, 'B$i'),
        ]);
        expect(results.map((comic) => comic.id).toSet().length, 8);
        final reopened = LocalZipSource(libraryRoot);
        final books = await reopened.comics();
        expect(books.map((book) => book.title).toSet(), {
          for (var i = 0; i < 4; i++) 'A$i',
          for (var i = 0; i < 4; i++) 'B$i',
        });
      } finally {
        await root.delete(recursive: true);
      }
    },
  );

  test('rejects archive larger than 200 MB before extracting', () async {
    final root = await Directory.systemTemp.createTemp('paopao-size-');
    try {
      final file = File('${root.path}/oversize.cbz');
      final handle = file.openSync(mode: FileMode.write);
      try {
        handle.truncateSync(200 * 1024 * 1024 + 1);
      } finally {
        handle.closeSync();
      }
      final source = LocalZipSource(Directory('${root.path}/library'));
      await expectLater(
        source.importZip(file.path, 'too large'),
        throwsA(isA<FormatException>()),
      );
      expect(await source.comics(), isEmpty);
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('rejects 5001 image entries without leaving extracted files', () async {
    final root = await Directory.systemTemp.createTemp('paopao-page-count-');
    try {
      final entries = <String, List<int>>{
        for (var i = 0; i < 5001; i++) '$i.png': _pngHeader,
      };
      final archive = _zip(root, 'too-many.cbz', entries);
      final libraryRoot = Directory('${root.path}/library');
      final source = LocalZipSource(libraryRoot);
      await expectLater(
        source.importZip(archive.path, 'too many'),
        throwsA(isA<FormatException>()),
      );
      expect(await source.comics(), isEmpty);
      if (await libraryRoot.exists()) {
        expect(await libraryRoot.list().toList(), isEmpty);
      }
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('rejects a single image larger than 30 MB', () async {
    final root = await Directory.systemTemp.createTemp('paopao-image-size-');
    try {
      final image = List<int>.filled(30 * 1024 * 1024 + 1, 0);
      image.setRange(0, _pngHeader.length, _pngHeader);
      final archive = _zip(root, 'huge-image.cbz', {'1.png': image});
      final source = LocalZipSource(Directory('${root.path}/library'));
      await expectLater(
        source.importZip(archive.path, 'huge image'),
        throwsA(isA<FormatException>()),
      );
      expect(await source.comics(), isEmpty);
    } finally {
      await root.delete(recursive: true);
    }
  });
}
