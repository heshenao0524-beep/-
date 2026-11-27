import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/app/privacy_consent.dart';

void main() {
  testWidgets('隐私同意面板展示协议入口并回调按钮', (tester) async {
    _useDesignSize(tester);
    var agreed = 0;
    var declined = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PrivacyConsentPanel(
            onAgree: () => agreed += 1,
            onDecline: () => declined += 1,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('隐私政策与用户协议'), findsOneWidget);
    expect(find.text('《用户服务协议》'), findsOneWidget);
    expect(find.text('《隐私政策》'), findsOneWidget);
    expect(find.text('同意并继续'), findsOneWidget);

    await tester.tap(find.text('同意并继续'));
    expect(agreed, 1);

    await tester.tap(find.text('不同意'));
    expect(declined, 1);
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
