import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/street_ui.dart';

void main() {
  testWidgets('320dp 1.3 倍字体五个底栏入口完整可点', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    StreetTab? chosen;
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: Scaffold(
            bottomNavigationBar: StreetNavBar(
              current: StreetTab.discover,
              onSelect: (tab) => chosen = tab,
            ),
          ),
        ),
      ),
    );
    for (final tab in StreetTab.values) {
      expect(find.text(tab.label), findsOneWidget);
    }
    await tester.tap(find.text('排行'));
    expect(chosen, StreetTab.ranking);
    expect(tester.takeException(), isNull);
  });
}
