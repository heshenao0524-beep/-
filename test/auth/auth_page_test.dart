import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/pages/auth/auth_page.dart';

void main() {
  testWidgets('登录 / 注册页在手机尺寸下可切换且无布局异常', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(home: AuthPage()));
    await tester.pumpAndSettle();

    expect(find.text('登录'), findsOneWidget);
    expect(find.text('注册'), findsOneWidget);
    expect(find.text('验证码登录'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('密码登录'));
    await tester.pumpAndSettle();
    expect(find.text('忘记密码？'), findsOneWidget);
    // 账号密码登录不使用图形验证码，密码页只有手机号与密码两个输入框。
    final loginFields = find.descendant(
      of: find.byType(SingleChildScrollView).at(0),
      matching: find.byType(TextFormField),
    );
    expect(loginFields, findsNWidgets(2));
    expect(find.text('图形验证码'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('注册'));
    await tester.pumpAndSettle();
    expect(find.text('下一步 · 基础资料'), findsOneWidget);

    await tester.ensureVisible(find.text('下一步 · 基础资料'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下一步 · 基础资料'));
    await tester.pumpAndSettle();
    expect(find.text('请输入 11 位有效手机号'), findsOneWidget);
    expect(find.text('请输入 6 位验证码'), findsOneWidget);
    expect(find.text('8~20 位，含字母和数字'), findsOneWidget);

    // 三页都在滑轨里，按页面作用域定位注册页的输入框，避免填到登录页。
    final registerFields = find.descendant(
      of: find.byType(SingleChildScrollView).at(1),
      matching: find.byType(TextFormField),
    );
    await tester.enterText(registerFields.at(0), '13800138000');
    await tester.enterText(registerFields.at(1), '123456');
    await tester.enterText(registerFields.at(2), 'abc12345');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('下一步 · 基础资料'));
    await tester.pumpAndSettle();
    expect(find.text('下一步 · 基础资料'), findsOneWidget);

    // 未勾选协议时只提示，不发起注册、也不进入问卷。
    await tester.tap(find.text('下一步 · 基础资料'));
    await tester.pump();
    expect(find.text('请先勾选同意用户协议'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
