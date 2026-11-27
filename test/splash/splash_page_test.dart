import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/app/app_session.dart';
import 'package:flutter_lina/app/privacy_consent.dart';
import 'package:flutter_lina/pages/splash/splash_page.dart';

void main() {
  testWidgets('首次进入欢迎页时直接展示隐私同意面板，未同意不跳转', (tester) async {
    _useDesignSize(tester);
    final consent = _FakePrivacyConsent(accepted: false);

    await tester.pumpWidget(_wrap(consent));
    await tester.pumpAndSettle();

    expect(find.text('隐私政策与用户协议'), findsOneWidget);
    expect(find.text('同意并继续'), findsOneWidget);

    // 未点同意时既不恢复登录态也不跳转
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('隐私政策与用户协议'), findsOneWidget);
    expect(find.text('验证码登录'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点不同意会二次确认，返回后仍停留在欢迎页', (tester) async {
    _useDesignSize(tester);
    final consent = _FakePrivacyConsent(accepted: false);

    await tester.pumpWidget(_wrap(consent));
    await tester.pumpAndSettle();

    await tester.tap(find.text('不同意'));
    await tester.pumpAndSettle();
    expect(find.text('暂时无法使用'), findsOneWidget);
    expect(find.text('退出应用'), findsOneWidget);

    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();

    expect(find.text('隐私政策与用户协议'), findsOneWidget);
    expect(consent.acceptCalls, 0);
    expect(tester.takeException(), isNull);
  });
}

Widget _wrap(PrivacyConsent consent) {
  return AppSessionScope(
    session: AppSession(),
    child: MaterialApp(home: SplashPage(consent: consent)),
  );
}

class _FakePrivacyConsent extends PrivacyConsent {
  _FakePrivacyConsent({required this.accepted});

  bool accepted;
  int acceptCalls = 0;

  @override
  Future<bool> isAccepted() async => accepted;

  @override
  Future<void> accept() async {
    accepted = true;
    acceptCalls += 1;
  }
}

/// 设计稿是 390 × 844，按 3 倍屏换算成物理像素。
void _useDesignSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}
