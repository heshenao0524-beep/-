import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/pages/mine/setting_page.dart';

void main() {
  testWidgets('应用设置页展示分组，清理缓存先确认再打开系统设置', (tester) async {
    _useDesignSize(tester);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await tester.pumpWidget(const MaterialApp(home: SettingPage()));
      await tester.pumpAndSettle();

      expect(find.text('应用设置'), findsOneWidget);
      expect(find.text('账号与安全'), findsOneWidget);
      expect(find.text('修改密码'), findsOneWidget);
      expect(find.text('通用'), findsOneWidget);
      expect(find.text('版本更新'), findsOneWidget);
      expect(find.text('清理缓存'), findsOneWidget);
      expect(find.text('退出登录'), findsOneWidget);

      await tester.tap(find.text('清理缓存'));
      await tester.pumpAndSettle();
      expect(find.text('清理手机缓存'), findsOneWidget);
      expect(find.textContaining('App 无法直接清理系统或其他应用的缓存'), findsOneWidget);
      expect(find.text('去清理'), findsOneWidget);

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('清理手机缓存'), findsNothing);

      await tester.dragUntilVisible(
        find.text('注销账号'),
        find.byType(ListView),
        const Offset(0, -120),
      );
      // 通用分组里新增了协议入口。
      expect(find.text('用户协议'), findsOneWidget);
      expect(find.text('隐私政策'), findsOneWidget);
      await tester.tap(find.text('注销账号'));
      await tester.pumpAndSettle();
      expect(find.textContaining('账号、问卷、身体数据'), findsOneWidget);
      expect(find.text('确认注销'), findsOneWidget);

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('确认注销'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

/// 设计稿是 390 × 844，按 3 倍屏换算成物理像素。
void _useDesignSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}
