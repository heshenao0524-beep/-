import 'package:flutter/foundation.dart';

/// 首页刷新信号：加入今日动作/删除排期后调用 [trigger]，首页监听后重新拉数据。
class HomeRefresh {
  const HomeRefresh._();

  static final ValueNotifier<int> tick = ValueNotifier<int>(0);

  static void trigger() => tick.value++;
}
