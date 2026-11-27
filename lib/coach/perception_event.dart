/// 感知模块输出给编排器的事件。时间 [t] 为毫秒（单调时钟）。
sealed class PerceptionEvent {
  const PerceptionEvent(this.t);
  final int t;
}

enum RepPhase { start, peak, end }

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

  /// 向心阶段耗时，用来判断疲劳。通常在 end 时才有。
  final int? concentricMs;
}

class FormErrorEvent extends PerceptionEvent {
  const FormErrorEvent(
    super.t, {
    required this.errorType,
    required this.repIndex,
    this.side,
    this.confidence = 1.0,
  });

  final String errorType;
  final int repIndex;

  /// 'left' / 'right'，没有左右之分时为 null。
  final String? side;
  final double confidence;
}

class PersonEvent extends PerceptionEvent {
  const PersonEvent(super.t, {required this.present});
  final bool present;
}
