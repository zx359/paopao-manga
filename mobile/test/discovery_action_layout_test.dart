import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/experience.dart';

void main() {
  testWidgets(
    '390dp 1.3x import action shows its full title and separate arrow',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    const Expanded(flex: 7, child: SizedBox(height: 130)),
                    const SizedBox(width: 9),
                    Expanded(
                      flex: 3,
                      child: Builder(
                        builder: (context) => discoveryActionCard(
                          context,
                          '导入本地漫画',
                          'ZIP / CBZ',
                          () {},
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      final title = tester.widget<Text>(
        find.byKey(const Key('importActionTitle')),
      );
      expect(title.data, '导入本地漫画');
      expect(title.maxLines, 2);
      final painter =
          TextPainter(
            text: TextSpan(text: title.data, style: title.style),
            textDirection: TextDirection.ltr,
            textScaler: const TextScaler.linear(1.3),
            maxLines: title.maxLines,
          )..layout(
            maxWidth: tester
                .getSize(find.byKey(const Key('importActionTitle')))
                .width,
          );
      expect(painter.didExceedMaxLines, isFalse);
      final titleRect = tester.getRect(
        find.byKey(const Key('importActionTitle')),
      );
      final arrowRect = tester.getRect(
        find.byIcon(Icons.arrow_outward_rounded),
      );
      expect(titleRect.overlaps(arrowRect), isFalse);
      expect(tester.takeException(), isNull);
    },
  );
}
