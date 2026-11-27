import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_session.dart';
import '../../app/privacy_consent.dart';
import '../auth/auth_page.dart';
import '../shell/main_shell.dart';

/// 启动页（欢迎页）：全屏展示 assets/splash.png，同时恢复本地登录态。
///
/// 首次启动时，隐私同意面板直接展示在欢迎页底部；用户点「同意并继续」后
/// 才开始恢复登录态并进入 [MainShell] / [AuthPage]——避免在同意前发起任何请求。
class SplashPage extends StatefulWidget {
  const SplashPage({super.key, this.consent = const PrivacyConsent()});

  /// 同意状态存储，测试可注入假实现。
  final PrivacyConsent consent;

  @override
  State<SplashPage> createState() => _SplashPageState();
}

class _SplashPageState extends State<SplashPage> {
  Timer? _timer;
  Future<bool>? _restoreFuture;
  AppSession? _session;
  bool _started = false;

  bool _consentChecked = false;
  bool _consented = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) {
      return;
    }
    _started = true;
    _session = AppSessionScope.of(context);
    _checkConsent();
  }

  Future<void> _checkConsent() async {
    final accepted = await widget.consent.isAccepted();
    if (!mounted) {
      return;
    }
    setState(() {
      _consentChecked = true;
      _consented = accepted;
    });
    if (accepted) {
      _startBoot();
    }
  }

  /// 同意之后才恢复登录态、启动 2 秒后跳转。
  void _startBoot() {
    _restoreFuture = _session!.restore();
    _timer = Timer(const Duration(seconds: 2), _goNext);
  }

  Future<void> _agree() async {
    if (_consented) {
      return;
    }
    await widget.consent.accept();
    if (!mounted) {
      return;
    }
    setState(() => _consented = true);
    _startBoot();
  }

  Future<void> _decline() async {
    final exit = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text('暂时无法使用'),
        content: const Text('需要同意《隐私政策》与《用户服务协议》后才能使用聆悦健身。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('返回'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('退出应用'),
          ),
        ],
      ),
    );
    if (exit == true) {
      await SystemNavigator.pop();
    }
  }

  Future<void> _goNext() async {
    var restored = false;
    try {
      restored = await (_restoreFuture ?? Future<bool>.value(false));
    } catch (_) {
      // 恢复失败按未登录处理，不让启动页卡住。
    }
    if (!mounted) {
      return;
    }
    final loggedIn = restored && (_session?.isLoggedIn ?? false);
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => loggedIn ? const MainShell() : const AuthPage(),
      ),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final showConsent = _consentChecked && !_consented;
    return Scaffold(
      backgroundColor: const Color(0xFF0B1B2B),
      body: Stack(
        fit: StackFit.expand,
        children: [
          Image.asset(
            'assets/splash.png',
            // 与原生启动页 gravity="fill" 保持一致，衔接时不跳动
            fit: BoxFit.fill,
            gaplessPlayback: true,
          ),
          if (showConsent) ...[
            // 底部渐隐，保证白色面板上方的画面不过渡生硬
            Align(
              alignment: Alignment.bottomCenter,
              child: Container(
                width: double.infinity,
                height: 380,
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0x000B1B2B), Color(0xE60B1B2B)],
                  ),
                ),
              ),
            ),
            Align(
              alignment: Alignment.bottomCenter,
              child: PrivacyConsentPanel(onAgree: _agree, onDecline: _decline),
            ),
          ],
        ],
      ),
    );
  }
}
