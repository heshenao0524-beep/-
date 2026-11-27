import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/pages/mine/avatar_picker_sheet.dart';

void main() {
  testWidgets('头像来源弹窗展示相机和图库，选择后返回来源', (tester) async {
    _useDesignSize(tester);

    AvatarSource? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () async {
                  selected = await showAvatarSourceSheet(context);
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(find.text('选择头像'), findsOneWidget);
    expect(find.text('相机'), findsOneWidget);
    expect(find.text('图库'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);

    await tester.tap(find.text('图库'));
    await tester.pumpAndSettle();

    expect(selected, AvatarSource.gallery);
    expect(find.text('选择头像'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('头像权限错误转换为可读文案', () {
    expect(
      avatarPickErrorMessage(PlatformException(code: 'camera_access_denied')),
      contains('相机权限'),
    );
    expect(
      avatarPickErrorMessage(PlatformException(code: 'photo_access_denied')),
      contains('相册权限'),
    );
    expect(avatarPickErrorMessage(const AvatarPickException('自定义错误')), '自定义错误');
  });
}

/// 设计稿是 390 × 844，按 3 倍屏换算成物理像素。
void _useDesignSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}
