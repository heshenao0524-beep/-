/// 一个动作的形态检测能到什么程度。教练要据此知道「没收到纠错」意味着什么：
/// 是动作没问题，还是这个动作压根没有（可靠的）检测。
enum ActionCoverage {
  /// 动作进行中就能实时发现问题（SDK 有开着的实时规则）。
  live,

  /// 只有动作结束后才出结果，而且阈值还没校准过：会漏、也可能误报。
  postRep,

  /// 只有计数，没有形态检测。
  none,
}

/// 各动作的覆盖情况，对应 assets/fitness/rules/*.rules.json 里实际开着的规则。
///
/// - pec_fly_handle、seated_chest_press、incline_chest_press：有开着的实时规则。
/// - dumbbell_lateral_raise、seated_shoulder_press、rear_delt_fly：规则全是
///   `feedback_enabled:false` 的占位，只有动作结束后才可能出纠错，阈值没校准。
/// - flat_chest_press：规则全关，只有腕部模型（Android）这一路。
///
/// 规则文件改了要同步这里；不认识的动作按「只有计数」处理，宁可不下结论。
ActionCoverage coverageFor(String? actionId) => switch (actionId) {
  'pec_fly_handle' ||
  'seated_chest_press' ||
  'incline_chest_press' => ActionCoverage.live,
  'dumbbell_lateral_raise' ||
  'seated_shoulder_press' ||
  'rear_delt_fly' ||
  'flat_chest_press' => ActionCoverage.postRep,
  _ => ActionCoverage.none,
};

/// 写给教练的一句说明，放进每次报数的观察里。live 不需要说明。
String? coverageNote(ActionCoverage c) => switch (c) {
  ActionCoverage.live => null,
  ActionCoverage.postRep =>
    '这个动作的纠错只在一次做完之后才出，而且不一定准：没收到纠错不等于动作标准，'
        '别说「标准」「完美」这类要检测来支撑的话',
  ActionCoverage.none =>
    '这个动作没有形态检测，只有计数：不能判断他做得对不对，'
        '只能按次数、节奏和动作要领带他',
};
