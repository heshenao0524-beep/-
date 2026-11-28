import 'package:flutter/foundation.dart';

/// 训练是否正在进行。
///
/// 训练页开始时置 true，结束或离开时置 false。对话页和电话改“今天的计划”时读它：
/// 训练进行中不能改今天的计划。全 App 只有一个训练，所以用一个全局开关。
class TrainingActivity {
  TrainingActivity._();

  static final ValueNotifier<bool> inProgress = ValueNotifier<bool>(false);
}
