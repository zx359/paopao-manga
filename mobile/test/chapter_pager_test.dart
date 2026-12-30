import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/experience.dart';
import 'package:paopao_manga/manga.dart';

void main() {
  testWidgets('保存后期章节时目录仍从第一话第一页展开', (tester) async {
    final chapters = List.generate(
      39,
      (index) => Chapter(
        id: 'chapter-$index',
        title: '第 ${index + 1} 话',
        number: index + 1,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ChapterPager(
              chapters: chapters,
              initialChapterId: 'chapter-35',
              onRead: (_) {},
            ),
          ),
        ),
      ),
    );
    expect(find.text('1 / 4'), findsOneWidget);
    expect(find.byKey(const Key('chapterRow-chapter-0')), findsOneWidget);
    expect(find.byKey(const Key('chapterRow-chapter-35')), findsNothing);
  });

  testWidgets('39 chapters paginate in tens and page picker reaches the end', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final chapters = List.generate(
      39,
      (index) => Chapter(
        id: 'chapter-$index',
        title: '章节 ${index + 1}',
        number: index + 1,
      ),
    );
    Chapter? opened;
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            textScaler: TextScaler.linear(1.3),
            disableAnimations: true,
          ),
          child: Scaffold(
            body: SingleChildScrollView(
              child: ChapterPager(
                chapters: chapters,
                initialChapterId: 'chapter-0',
                onRead: (chapter) => opened = chapter,
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('chapterPageIndicator')), findsOneWidget);
    expect(find.text('1 / 4'), findsOneWidget);
    expect(find.byKey(const Key('chapterRow-chapter-0')), findsOneWidget);
    expect(find.byKey(const Key('chapterRow-chapter-10')), findsNothing);
    await tester.drag(
      find.byKey(const Key('chapterPager')),
      const Offset(-250, 0),
    );
    await tester.pumpAndSettle();
    expect(find.text('2 / 4'), findsOneWidget);
    expect(opened, isNull);
    await tester.ensureVisible(find.byKey(const Key('chapterPageIndicator')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('chapterPageIndicator')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('chapterPageChoice-3')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('chapterPageChoice-3')));
    await tester.pumpAndSettle();
    expect(find.text('4 / 4'), findsOneWidget);
    expect(find.byKey(const Key('chapterRow-chapter-38')), findsOneWidget);
    expect(find.byKey(const Key('chapterRow-chapter-29')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
