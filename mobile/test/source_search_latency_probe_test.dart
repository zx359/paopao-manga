import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paopao_manga/app_database.dart';
import 'package:paopao_manga/configured_sources.dart';
import 'package:paopao_manga/copy_manga_source.dart';

void main() {
  test('live search separates source response from first image verification', () async {
    final sources = <ConfiguredOnlineSource>[
      ZaimanhuaSource(
        const SourceConfiguration(
          id: 'preset-zaimanhua',
          type: ConfiguredSourceType.zaimanhua,
          baseUrl: 'https://v4api.zaimanhua.com/app/v1',
          displayName: '再漫画',
          enabled: true,
        ),
      ),
      CopyMangaWebSource(
        const SourceConfiguration(
          id: 'preset-copymanga-web',
          type: ConfiguredSourceType.copyMangaWeb,
          baseUrl: 'https://www.copy20.com',
          displayName: '拷贝漫画',
          enabled: true,
        ),
      ),
    ];
    try {
      for (final source in sources) {
        final watch = Stopwatch()..start();
        final page = switch (source) {
          ZaimanhuaSource zai => await zai.searchPage('妖神记', limit: 10),
          CopyMangaWebSource copy => await copy.searchPage('妖神记', limit: 10),
          _ => throw StateError('unreachable'),
        };
        final responseMs = watch.elapsedMilliseconds;
        ComicReadability? firstStatus;
        if (page.items.isNotEmpty) {
          firstStatus = await source.comicReadability(page.items.first);
        }
        debugPrint(
          'SEARCH_TIMING source=${source.name} results=${page.items.length} '
          'apiMs=$responseMs firstImageMs=${watch.elapsedMilliseconds - responseMs} '
          'firstStatus=$firstStatus',
        );
      }
    } finally {
      for (final source in sources) {
        source.dispose();
      }
    }
  }, skip: !const bool.fromEnvironment('SOURCE_SEARCH_LIVE'));
}
