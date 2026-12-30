import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/experience.dart';
import 'package:paopao_manga/street_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('我的→关于→免责声明可离线读到末尾，返回保留关于滚动位置', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      StreetTheme.setMode('dark');
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: ExperienceScreen(
            readerLauncher: (_, _, _, _, _, _, _, _) async => null,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('我的').last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('关于'), 220);
    await tester.tap(find.text('关于'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('免责声明'), 220);
    final aboutScroll = tester
        .widget<ListView>(find.byType(ListView).first)
        .controller!;
    final before = aboutScroll.offset;
    await tester.tap(find.text('免责声明'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('disclaimerPage')), findsOneWidget);
    expect(find.textContaining('阅读适龄提醒'), findsOneWidget);
    await tester.scrollUntilVisible(find.textContaining('书架、收藏'), 260);
    expect(find.textContaining('书架、收藏'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('免责声明'), findsOneWidget);
    expect(aboutScroll.offset, closeTo(before, 2));
    await tester.tap(find.text('免责声明'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回关于'));
    await tester.pumpAndSettle();
    expect(find.text('免责声明'), findsOneWidget);
    await tester.scrollUntilVisible(find.byTooltip('返回我的'), -260);
    await tester.tap(find.byTooltip('返回我的'));
    await tester.pumpAndSettle();
    expect(find.text('我的'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置中的关于页可滚动，版权入口在我的页且返回后仍回到设置', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      StreetTheme.setMode('dark');
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: ExperienceScreen(
            readerLauncher: (_, _, _, _, _, _, _, _) async => null,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('我的').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置').first);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('关于泡泡漫画'), 220);
    await tester.tap(find.text('关于泡泡漫画'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('aboutPage')), findsOneWidget);
    expect(find.textContaining('请仅阅读或导入你有权使用的内容'), findsOneWidget);
    expect(find.text('版权与内容来源'), findsNothing);
    await tester.tap(find.byTooltip('返回设置').first);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('preferencesPage')), findsOneWidget);
    await tester.scrollUntilVisible(find.text('应用主题'), -220);
    await tester.tap(find.text('应用主题'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('appThemeLight')));
    await tester.pumpAndSettle();
    expect(StreetTheme.isLight, isTrue);
    await tester.scrollUntilVisible(find.text('关于泡泡漫画'), 220);
    await tester.tap(find.text('关于泡泡漫画'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('aboutPage')), findsOneWidget);
    await tester.scrollUntilVisible(find.text('免责声明'), 220);
    await tester.tap(find.text('免责声明'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.textContaining('书架、收藏'), 260);
    expect(find.textContaining('书架、收藏'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('我的应用信息显示唯一版权入口与版本更新链接', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      StreetTheme.setMode('dark');
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: ExperienceScreen(
            readerLauncher: (_, _, _, _, _, _, _, _) async => null,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('我的').last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('版本更新'), 220);
    expect(find.text('版权与内容来源'), findsOneWidget);
    await tester.tap(find.text('版本更新'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('https://pan.quark.cn/s/e0fd6cd622eb'),
      findsOneWidget,
    );
    expect(find.textContaining('NLmY'), findsOneWidget);
    expect(find.byKey(const Key('copyVersionUpdate')), findsOneWidget);
    expect(find.byKey(const Key('openVersionUpdate')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
