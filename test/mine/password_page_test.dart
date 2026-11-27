import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/pages/mine/password_page.dart';

void main() {
  testWidgets('修改密码页按当前风格展示并校验空值', (tester) async {
    _useDesignSize(tester);

    await tester.pumpWidget(const MaterialApp(home: PasswordPage()));
    await tester.pumpAndSettle();

    expect(find.text('修改密码'), findsOneWidget);
    expect(find.text('旧密码'), findsOneWidget);
    expect(find.text('新密码'), findsOneWidget);
    expect(find.text('确认密码'), findsOneWidget);
    expect(find.text('确认修改'), findsOneWidget);
    expect(find.textContaining('账号安全'), findsOneWidget);
    expect(find.byType(TextFormField), findsNWidgets(3));
    expect(find.byIcon(Icons.visibility_outlined), findsNWidgets(3));

    await tester.tap(find.text('确认修改'));
    await tester.pumpAndSettle();

    expect(find.text('旧密码不能为空'), findsOneWidget);
    expect(find.text('新密码不能为空'), findsOneWidget);
    expect(find.text('确认密码不能为空'), findsOneWidget);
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
