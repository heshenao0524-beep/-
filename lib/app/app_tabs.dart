import 'package:flutter/foundation.dart';

/// 底部导航 Tab 下标：加入今日动作 / 从其他模块跳首页时用。
class AppTabs {
  const AppTabs._();

  static const home = 0;
  static const library = 1;
  static const coach = 2;
  static const mine = 3;

  static final ValueNotifier<int> index = ValueNotifier<int>(home);
}
