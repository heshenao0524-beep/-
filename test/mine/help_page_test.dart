import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/pages/mine/feedback_page.dart';
import 'package:flutter_lina/pages/mine/help_page.dart';

void main() {
  testWidgets('帮助与反馈页展示反馈入口，并可进入意见反馈', (tester) async {
    _useDesignSize(tester);

    await tester.pumpWidget(const MaterialApp(home: HelpPage()));
    await tester.pumpAndSettle();

    expect(find.text('帮助与反馈'), findsOneWidget);
    expect(find.text('遇到问题或有建议？'), findsOneWidget);
    expect(find.text('意见反馈'), findsOneWidget);
    expect(find.text('我的反馈'), findsOneWidget);
    expect(find.text('问题、建议都可以告诉我们'), findsOneWidget);
    expect(find.text('查看处理进度与官方回复'), findsOneWidget);
    expect(find.text('反馈处理流程'), findsOneWidget);
    expect(find.text('提交反馈'), findsOneWidget);
    expect(find.text('后台处理'), findsOneWidget);
    expect(find.text('查看结果'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('意见反馈'));
    await tester.pumpAndSettle();
    expect(find.byType(FeedbackPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

/// 设计稿是 390 × 844，按 3 倍屏换算成物理像素。
void _useDesignSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}
