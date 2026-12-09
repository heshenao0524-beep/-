import 'package:flutter/material.dart';

/// 全局导航 key：通知点击 / 全屏 Intent 拉起时，需要在没有页面 context
/// 的情况下把来电页压到最上层；会话过期时也用它统一回登录页。
final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();

/// 全局 ScaffoldMessenger key：没有页面 context 时也能提示
/// （例如会话过期后已经清空路由栈）。
final GlobalKey<ScaffoldMessengerState> appScaffoldMessengerKey =
    GlobalKey<ScaffoldMessengerState>();
