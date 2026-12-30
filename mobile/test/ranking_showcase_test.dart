import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/copy_manga_source.dart';
import 'package:paopao_manga/experience.dart';
import 'package:paopao_manga/manga.dart';
import 'package:paopao_manga/street_ui.dart';

void main() {
  final first = [
    for (var rank = 1; rank <= 6; rank++)
      CopyPopularItem(
        comic: Comic(
          id: '$rank',
          title: '一部很长的漫画名称 $rank',
          sourceId: 'source-a',
        ),
        rank: rank,
        author: rank.isEven ? '作者 $rank' : null,
        tags: rank.isEven ? const ['奇幻'] : const [],
      ),
  ];
  final second = [
    const CopyPopularItem(
      comic: Comic(id: 'other', title: '另一来源作品', sourceId: 'source-b'),
      rank: 1,
    ),
  ];

  for (final width in [320.0, 390.0]) {
    for (final theme in ['dark', 'light']) {
      testWidgets('$width dp 1.3 倍 $theme 排行前三台阶和后续长卡可读', (tester) async {
        StreetTheme.setMode(theme);
        tester.view.physicalSize = Size(width, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(() {
          StreetTheme.setMode('dark');
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        Comic? opened;
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
              child: Scaffold(
                body: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: RankingShowcase(
                      rankings: {'source-a': first, 'source-b': second},
                      sourceNames: const {
                        'source-a': '再漫画',
                        'source-b': '拷贝漫画',
                      },
                      onOpen: (comic) => opened = comic,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final one = find.byKey(const Key('rankingPodium-1'));
        final two = find.byKey(const Key('rankingPodium-2'));
        final three = find.byKey(const Key('rankingPodium-3'));
        expect(one, findsOneWidget);
        expect(two, findsOneWidget);
        expect(three, findsOneWidget);
        expect(
          tester.getSize(find.byKey(const Key('rankingCover-1'))).height,
          greaterThan(
            tester.getSize(find.byKey(const Key('rankingCover-2'))).height,
          ),
        );
        expect(
          tester.getTopLeft(one).dx,
          greaterThan(tester.getTopLeft(two).dx),
        );
        expect(
          tester.getTopLeft(three).dx,
          greaterThan(tester.getTopLeft(one).dx),
        );
        expect(find.byKey(const Key('rankingRow-4')), findsOneWidget);
        expect(find.byKey(const Key('rankingRow-6')), findsOneWidget);
        await tester.tap(one);
        expect(opened?.id, '1');
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const Key('rankingSourcePicker')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('拷贝漫画').last);
        await tester.pumpAndSettle();
        expect(find.text('另一来源作品'), findsOneWidget);
        expect(find.byKey(const Key('rankingRow-4')), findsNothing);
      });
    }
  }
}
