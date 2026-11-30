import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../network/lina_api_client.dart';
import '../pages/auth/auth_page.dart';
import '../pages/splash/splash_page.dart';
import 'app_config.dart';
import 'app_navigator.dart';
import 'app_session.dart';

class LiNaMobileApp extends StatefulWidget {
  const LiNaMobileApp({super.key});

  @override
  State<LiNaMobileApp> createState() => _LiNaMobileAppState();
}

class _LiNaMobileAppState extends State<LiNaMobileApp> {
  late final AppSession _session = AppSession();

  /// 多个请求同时返回 401 时，只处理一次跳转和提示。
  bool _handlingSessionExpired = false;

  @override
  void initState() {
    super.initState();
    LiNaApiClient.instance.onSessionExpired = _handleSessionExpired;
    // 登记全局会话：训练快照同步等无 context 的模块从这里取 userId。
    AppSession.current = _session;
  }

  @override
  void dispose() {
    LiNaApiClient.instance.onSessionExpired = null;
    if (AppSession.current == _session) AppSession.current = null;
    super.dispose();
  }

  /// 任意带 token 的请求返回 401（或后台返回会话过期文案）时：
  /// 清理本地登录态 → 清空路由栈 → 回到登录页，避免用户返回已失效的页面。
  Future<void> _handleSessionExpired() async {
    if (_handlingSessionExpired) {
      return;
    }
    _handlingSessionExpired = true;
    try {
      await _session.clearLocalSession();
      if (!mounted) {
        return;
      }
      final navigator = appNavigatorKey.currentState;
      if (navigator == null) {
        return;
      }
      // 清空整个路由栈，避免用户返回已经失效的页面（包括登录页上方的
      // 问卷页、网页等），只保留一个全新的登录页。
      navigator.pushAndRemoveUntil(
        MaterialPageRoute<void>(builder: (_) => const AuthPage()),
        (route) => false,
      );
      // 等登录页的 Scaffold 挂载后再弹提示，避免 SnackBar 挂在被移除的旧页面上。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final messenger = appScaffoldMessengerKey.currentState;
        messenger
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('登录过期了，重新登录一下'),
              behavior: SnackBarBehavior.floating,
            ),
          );
      });
    } finally {
      // 同时失败的请求可能连续触发 401，1 秒内的后续通知直接忽略。
      await Future<void>.delayed(const Duration(seconds: 1));
      _handlingSessionExpired = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF246BFE);

    return AppSessionScope(
      session: _session,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        title: AppConfig.name,
        navigatorKey: appNavigatorKey,
        scaffoldMessengerKey: appScaffoldMessengerKey,
        // App 全中文，Material 组件（日期区间选择器等）也要跟着中文。
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
        locale: const Locale('zh', 'CN'),
        theme: ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(seedColor: seed),
          scaffoldBackgroundColor: const Color(0xFFF4F7FB),
          visualDensity: VisualDensity.standard,
          appBarTheme: const AppBarTheme(
            centerTitle: true,
            elevation: 0,
            scrolledUnderElevation: 0,
            backgroundColor: Color(0xFFF4F7FB),
            foregroundColor: Color(0xFF172033),
            titleTextStyle: TextStyle(
              color: Color(0xFF172033),
              fontSize: 17,
              fontWeight: FontWeight.w700,
            ),
          ),
          cardTheme: CardThemeData(
            color: Colors.white,
            elevation: 0.6,
            shadowColor: const Color(0x1A1B365D),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
            ),
          ),
          filledButtonTheme: FilledButtonThemeData(
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(50),
              backgroundColor: seed,
              foregroundColor: Colors.white,
              textStyle: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ),
          inputDecorationTheme: InputDecorationTheme(
            filled: true,
            fillColor: Colors.white,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide.none,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: const BorderSide(color: Color(0xFFE4EAF3)),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: const BorderSide(color: seed, width: 1.4),
            ),
          ),
          navigationBarTheme: NavigationBarThemeData(
            backgroundColor: Colors.white,
            indicatorColor: const Color(0xFFE9F1FF),
            labelTextStyle: WidgetStateProperty.resolveWith(
              (states) => TextStyle(
                fontSize: 12,
                fontWeight: states.contains(WidgetState.selected)
                    ? FontWeight.w700
                    : FontWeight.w500,
              ),
            ),
          ),
        ),
        home: const SplashPage(),
      ),
    );
  }
}
