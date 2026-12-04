import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_lina/app/lumi_design.dart';

void main() {
  testWidgets('LumiMedallion 切换姿态不报错（含回退路径）', (tester) async {
    Widget host(String pose, {bool dark = false}) => MaterialApp(
      home: Scaffold(
        body: Center(
          child: LumiMedallion(pose: pose, size: 120, dark: dark),
        ),
      ),
    );

    await tester.pumpWidget(host('curl'));
    await tester.pump(const Duration(milliseconds: 100));
    for (final pose in ['lateral', 'press', 'listen', 'cheer', 'curl']) {
      await tester.pumpWidget(host(pose, dark: pose == 'listen'));
      await tester.pump(const Duration(milliseconds: 120));
    }
    await tester.tap(find.byType(LumiMedallion));
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
    expect(find.byType(LumiMedallion), findsOneWidget);

    // 卸载时不能残留 ticker。
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
}
