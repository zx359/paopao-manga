import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:paopao_manga/mascot.dart';

void main() {
  testWidgets('吉祥物在减少动画模式下保持静态与固定尺寸', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(MaterialApp(home: MediaQuery(
      data: const MediaQueryData(disableAnimations: true),
      child: Scaffold(body: Center(child: RepaintBoundary(
        key: const Key('mascot-capture'),
        child: const PaoMascot(width: 240, scene: MascotScene.empty,
          onDark: true, idleBlink: true),
      ))),
    )));

    expect(tester.getSize(find.byType(PaoMascot)), const Size(240, 270));
    expect(find.bySemanticsLabel('泡泡漫画吉祥物，漫画页小精灵'), findsOneWidget);
    await tester.pump(const Duration(seconds: 8));
    expect(tester.binding.hasScheduledFrame, isFalse);

    // Opt in when inspecting the Flutter painter against the SVG master.
    if (Platform.environment['PAOPAO_CAPTURE_MASCOT'] == '1') {
      await tester.runAsync(() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const Key('mascot-capture')));
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('../design/mascot-flutter.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }
    semantics.dispose();
  });

  testWidgets('空态与成功动作完成后不持续绘制', (tester) async {
    Widget scene(MascotScene value) => MaterialApp(home: Scaffold(
      body: Center(child: PaoMascot(
        key: const Key('mascot'), width: 96, scene: value)),
    ));
    await tester.pumpWidget(scene(MascotScene.empty));
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);

    await tester.pumpWidget(scene(MascotScene.success));
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(tester.getSize(find.byKey(const Key('mascot'))),
      const Size(96, 108));
  });

  testWidgets('失活路由和不可见空态停止待机', (tester) async {
    Widget scene({required bool ticker, required bool visible}) =>
      MaterialApp(home: TickerMode(enabled: ticker, child: Scaffold(
        body: Center(child: PaoMascot(
          key: const Key('mascot'), width: 72,
          scene: MascotScene.empty, idleBlink: true, visible: visible)),
      )));

    await tester.pumpWidget(scene(ticker: false, visible: true));
    await tester.pump(const Duration(seconds: 8));
    expect(tester.binding.hasScheduledFrame, isFalse);

    await tester.pumpWidget(scene(ticker: true, visible: false));
    await tester.pump(const Duration(seconds: 8));
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(tester.getSize(find.byKey(const Key('mascot'))),
      const Size(72, 81));
  });

  testWidgets('后台暂停后静止，72dp 深浅背景可绘制', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(
      child: RepaintBoundary(key: const Key('small-capture'), child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 110, height: 130, color: const Color(0xff07100c),
            alignment: Alignment.center, child: const PaoMascot(
              width: 72, scene: MascotScene.empty, onDark: true,
              idleBlink: true)),
          Container(width: 110, height: 130, color: const Color(0xffe7efd6),
            alignment: Alignment.center, child: const PaoMascot(
              width: 72, scene: MascotScene.empty)),
        ],
      )),
    ))));
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 8));
    expect(tester.binding.hasScheduledFrame, isFalse);

    if (Platform.environment['PAOPAO_CAPTURE_MASCOT'] == '1') {
      await tester.runAsync(() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const Key('small-capture')));
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('../design/mascot-72.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  testWidgets('加载与失败直接静止，并中断入场和迟到动作', (tester) async {
    Widget scene(MascotScene value) => MaterialApp(home: Scaffold(
      body: Center(child: PaoMascot(
        key: const Key('mascot'), scene: value)),
    ));

    await tester.pumpWidget(scene(MascotScene.loading));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pumpWidget(scene(MascotScene.failure));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.binding.hasScheduledFrame, isFalse);

    await tester.pumpWidget(scene(MascotScene.empty));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.pumpWidget(scene(MascotScene.loading));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.binding.hasScheduledFrame, isFalse);

    await tester.pumpWidget(scene(MascotScene.success));
    await tester.pumpAndSettle();
    await tester.pumpWidget(scene(MascotScene.empty));
    await tester.pumpWidget(scene(MascotScene.failure));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
