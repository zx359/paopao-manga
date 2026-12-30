import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:paopao_manga/cover_cache.dart';

void main() {
  late Uint8List png;
  setUpAll(() async {
    final image = await createTestImage(width: 2, height: 2);
    png = (await image.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
    image.dispose();
  });

  test('same URL and headers coalesce, then restart reads local cover', () async {
    final root = await Directory.systemTemp.createTemp('paopao-cover-');
    addTearDown(() => root.delete(recursive: true));
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      expect(request.headers['Referer'], 'https://site.example/comic');
      return http.Response.bytes(png, 200);
    });
    final first = CoverDiskCache(root, client: client);
    final url = 'https://images.example/cover.webp';
    final files = await Future.wait([
      first.get(url, headers: const {'Referer': 'https://site.example/comic'}),
      first.get(url, headers: const {'Referer': 'https://site.example/comic'}),
    ]);
    expect(files[0].path, files[1].path);
    expect(requests, 1);
    expect(await first.usedBytes, png.length);
    final offline = CoverDiskCache(
      root,
      client: MockClient((_) async => throw StateError('offline')),
    );
    expect(
      await (await offline.get(
        url,
        headers: const {'Referer': 'https://site.example/comic'},
      )).readAsBytes(),
      png,
    );
    expect(requests, 1);
  });

  test('bad downloaded or cached image is rejected and reloaded', () async {
    final root = await Directory.systemTemp.createTemp('paopao-cover-bad-');
    addTearDown(() => root.delete(recursive: true));
    var requests = 0;
    final cache = CoverDiskCache(
      root,
      client: MockClient((_) async {
        requests++;
        return http.Response.bytes(requests == 1 ? [1, 2, 3] : png, 200);
      }),
    );
    final url = 'https://images.example/cover.png';
    await expectLater(cache.get(url), throwsFormatException);
    final file = await cache.get(url);
    expect(requests, 2);
    await file.writeAsBytes([1, 2, 3]);
    expect(await (await cache.get(url)).readAsBytes(), png);
    expect(requests, 3);
  });

  test('clear does not allow an in-flight cover to return to disk', () async {
    final root = await Directory.systemTemp.createTemp('paopao-cover-clear-');
    addTearDown(() => root.delete(recursive: true));
    final requestStarted = Completer<void>();
    final finishRequest = Completer<void>();
    final cache = CoverDiskCache(
      root,
      client: MockClient((_) async {
        requestStarted.complete();
        await finishRequest.future;
        return http.Response.bytes(png, 200);
      }),
    );
    final pending = cache.get('https://images.example/cover.png');
    await requestStarted.future;
    await cache.clear();
    expect(await cache.usedBytes, 0);
    finishRequest.complete();
    await expectLater(pending, throwsStateError);
    expect(await root.list().toList(), isEmpty);
  });
}
