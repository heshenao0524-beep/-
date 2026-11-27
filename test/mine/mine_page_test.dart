import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/app/app_session.dart';
import 'package:flutter_lina/pages/mine/help_page.dart';
import 'package:flutter_lina/pages/mine/mine_page.dart';

void main() {
  testWidgets('我的页按设计稿铺出顶栏 / 档案 / 目标卡 / 两个设置分组', (tester) async {
    _useDesignSize(tester);

    await tester.pumpWidget(
      AppSessionScope(
        session: AppSession()
          ..token = 'test-token'
          ..name = '林娜',
        child: const MaterialApp(home: MinePage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('我的'), findsOneWidget);
    expect(find.text('你好，林娜'), findsOneWidget);
    expect(find.text('每次开始，都值得被记住。'), findsOneWidget);
    expect(find.text('编辑个人档案'), findsOneWidget);
    expect(find.text('当前训练目标'), findsOneWidget);
    expect(find.text('健康与体能'), findsOneWidget);
    expect(find.text('每周 3 次 · 全身基础训练'), findsOneWidget);

    // 分组：用户偏好 / 身体数据 / 训练档案 / 训练计划带副标题，帮助组只有标题。
    // 「隐私与账号」入口已有意下线（账号信息从点用户名进入），不应再出现。
    for (final title in ['用户偏好', '身体数据', '训练档案', '训练计划', '帮助与反馈']) {
      expect(find.text(title), findsOneWidget);
    }
    expect(find.text('隐私与账号'), findsNothing);
    expect(find.text('查看你的历史问卷记录'), findsOneWidget);
    expect(find.text('查看体重与体脂变化'), findsOneWidget);
    expect(find.text('记录你的每一次训练信息'), findsOneWidget);
    expect(find.text('你安排的每一次训练计划'), findsOneWidget);
    expect(find.text('聆悦健身 · 陪你把训练变成习惯'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 点头像弹出底部「选择头像」
    await tester.tap(find.byType(Image).first);
    await tester.pumpAndSettle();
    expect(find.text('选择头像'), findsOneWidget);
    expect(find.text('相机'), findsOneWidget);
    expect(find.text('图库'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });

  testWidgets('未登录时问候语回落到「训练者」，帮助入口可进入常见问题', (tester) async {
    _useDesignSize(tester);

    await tester.pumpWidget(
      AppSessionScope(
        session: AppSession(),
        child: const MaterialApp(home: MinePage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('你好，训练者'), findsOneWidget);

    await tester.tap(find.text('帮助与反馈'));
    await tester.pumpAndSettle();
    expect(find.byType(HelpPage), findsOneWidget);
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
