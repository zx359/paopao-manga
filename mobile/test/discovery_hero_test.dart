import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/experience.dart';
import 'package:paopao_manga/manga.dart';

void main() {
  const comics = [
    Comic(id: 'one', title: '授权作品甲', sourceId: 'peppercarrot-ja'),
    Comic(id: 'two', title: '授权作品乙', sourceId: 'peppercarrot-ja'),
    Comic(id: 'three', title: '授权作品丙', sourceId: 'peppercarrot-ja'),
  ];

  testWidgets('single licensed work is a static card at 320dp and 1.3x text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: DiscoveryHeroCarousel(
                comics: comics.take(1).toList(),
                loading: false,
                onOpen: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('discoveryHeroPage')), findsNothing);
    expect(find.text('左右滑动看更多'), findsNothing);
    expect(find.text('授权作品甲'), findsOneWidget);
    expect(find.text('授权作品乙'), findsNothing);
    expect(find.text('在线漫画'), findsNothing);
    expect(
      tester.getSize(find.byKey(const Key('discoveryHeroCarousel'))).height,
      greaterThan(350),
    );
    expect(
      tester.widget<ComicCover>(find.byType(ComicCover)).fit,
      BoxFit.cover,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('horizontal swipe changes page without opening the work', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    var opens = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: DiscoveryHeroCarousel(
                comics: comics,
                loading: false,
                onOpen: (_) => opens++,
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('discoveryHeroPage')), findsNothing);
    await tester.drag(
      find.byKey(const Key('discoveryHeroCarousel')),
      const Offset(-260, 0),
    );
    await tester.pumpAndSettle();
    expect(find.text('授权作品乙'), findsOneWidget);
    expect(opens, 0);
    expect(tester.takeException(), isNull);
  });
}
