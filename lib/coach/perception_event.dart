/// 感知模块输出给编排器的事件。时间 [t] 为毫秒（单调时钟）。
sealed class PerceptionEvent {
  const PerceptionEvent(this.t);
  final int t;
}

enum RepPhase { peak, end }

class RepPhaseEvent extends PerceptionEvent {
  const RepPhaseEvent(
    super.t, {
    required this.phase,
    required this.repIndex,
    this.concentricMs,
  });

  final RepPhase phase;

  /// 第几次，从 1 开始。
  final int repIndex;

  /// 向心阶段耗时（毫秒）。适配器在顶点事件上给出；拿不到时为空。
  /// 只作为原始数字交给教练，本地不据此下结论。
  final int? concentricMs;
}

class FormErrorEvent extends PerceptionEvent {
  const FormErrorEvent(
    super.t, {
    required this.errorType,
    required this.repIndex,
    this.side,
    this.detail,
    this.cue,
    this.severity,
  });

  final String errorType;
  final int repIndex;

  /// 识别到的具体姿态，与可参考的调法分开。方向不明确时留空。
  final String? detail;

  /// 规则自带的中文提示（比如「打开幅度别过大，两臂与肩成一线即可」）。教练要纠正时
  /// 可以参考，比一个笼统的标签具体；没有就为空。
  final String? cue;

  /// 规则给的严重程度（如 high / medium / low），没有就为空。
  final String? severity;

  /// 'left' / 'right'，没有左右之分时为 null。
  final String? side;
}

/// A formal SDK verdict for this rule on this completed repetition, not a missing error.
class RulePassEvent extends PerceptionEvent {
  const RulePassEvent(
    super.t, {
    required this.ruleLabel,
    required this.repIndex,
  });
  final String ruleLabel;
  final int repIndex;
}

class PersonEvent extends PerceptionEvent {
  const PersonEvent(super.t, {required this.present});
  final bool present;
}

/// 画面质量：人在画面里但关键点长期低置信（poor=true），或恢复清晰（false）。
/// 处理策略（§8）：提示调整机位，暂停纠错但保留会话，不进 forcedPause。
class ViewQualityEvent extends PerceptionEvent {
  const ViewQualityEvent(super.t, {required this.poor});
  final bool poor;
}
