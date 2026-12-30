import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/street_ui.dart';

double contrast(Color a, Color b) {
  final first = a.computeLuminance();
  final second = b.computeLuminance();
  final lighter = first > second ? first : second;
  final darker = first > second ? second : first;
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  test('品牌色在明暗两套画布保持文字对比', () {
    StreetTheme.setMode('light');
    expect(StreetColor.background, StreetColor.cream);
    expect(StreetColor.canvas, StreetColor.paleGreen);
    expect(contrast(StreetColor.paper, StreetColor.cream), greaterThan(7));
    expect(contrast(StreetColor.paper, StreetColor.paleGreen), greaterThan(7));
    StreetTheme.setMode('dark');
    expect(StreetColor.canvas, StreetColor.forest);
    expect(contrast(StreetColor.paper, StreetColor.forest), greaterThan(7));
    expect(contrast(StreetColor.electric, StreetColor.forest), greaterThan(7));
  });

  testWidgets('constant section headings update when the theme changes', (
    tester,
  ) async {
    StreetTheme.setMode('dark');
    addTearDown(() => StreetTheme.setMode('dark'));
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              StreetSectionHead('阅读', number: ''),
              StreetSectionHead('显示', number: ''),
              StreetSectionHead('本机数据', number: ''),
            ],
          ),
        ),
      ),
    );

    expect(
      tester.widget<Text>(find.text('阅读')).style!.color,
      StreetColor.cream,
    );
    StreetTheme.setMode('light');
    await tester.pump();
    for (final title in ['阅读', '显示', '本机数据']) {
      expect(
        tester.widget<Text>(find.text(title)).style!.color,
        StreetColor.forest,
      );
    }
    expect(
      contrast(StreetColor.paper, const Color(0xffd6e9d3)),
      greaterThanOrEqualTo(3),
    );
  });
}
