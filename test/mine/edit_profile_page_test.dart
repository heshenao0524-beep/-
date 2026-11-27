import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/pages/mine/edit_profile_page.dart';

void main() {
  testWidgets('编辑资料：每个字段都有标签，字段之间留出间距', (tester) async {
    _useDesignSize(tester);

    await tester.pumpWidget(
      MaterialApp(
        home: EditProfilePage(
          profileLoader: () async => {
            'data': {
              'nickName': '林娜',
              'phonenumber': '13800138000',
              'email': 'lina@example.com',
              'sex': '1',
            },
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('用户名称'), findsOneWidget);
    expect(find.text('手机号码'), findsOneWidget);
    expect(find.text('邮箱'), findsOneWidget);
    expect(find.text('用户性别'), findsOneWidget);

    // 回填接口数据
    expect(find.text('林娜'), findsOneWidget);
    expect(find.text('13800138000'), findsOneWidget);
    expect(find.text('lina@example.com'), findsOneWidget);
    // sex = 1，选中「女」，只有选中项带勾选图标
    expect(find.text('女'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);

    // 改版前几个输入框紧贴在一起；这里要求相邻字段至少留 16 的间距。
    final fields = find.byType(TextFormField);
    expect(fields, findsNWidgets(3));
    final rects = [for (var i = 0; i < 3; i++) tester.getRect(fields.at(i))];
    for (var i = 1; i < rects.length; i++) {
      expect(rects[i].top - rects[i - 1].bottom, greaterThanOrEqualTo(16));
    }

    expect(find.text('提交'), findsOneWidget);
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
