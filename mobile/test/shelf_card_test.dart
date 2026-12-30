import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/experience.dart';

void main() {
  testWidgets('shelf card and resume action open different destinations', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    var detailOpens = 0;
    var readerOpens = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 288,
                child: ShelfComicCard(
                  title: '一个很长的漫画作品名称',
                  source: '在线漫画',
                  progress: '从第 12 页继续',
                  cover: const ColoredBox(color: Colors.purple),
                  showContinue: true,
                  onOpenDetail: () => detailOpens++,
                  onContinue: () => readerOpens++,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(
      find.byKey(const Key('shelfDetail')).first,
      warnIfMissed: false,
    );
    await tester.pump();
    expect(detailOpens, 1);
    expect(readerOpens, 0);
    await tester.tap(find.byKey(const Key('shelfContinue')));
    await tester.pump();
    expect(detailOpens, 1);
    expect(readerOpens, 1);
    expect(tester.takeException(), isNull);
  });
}
