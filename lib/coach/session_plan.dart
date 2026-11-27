/// 一次训练里的一个动作。数据来自当天计划，缺的字段用默认值，不编造。
class PlannedExercise {
  const PlannedExercise({
    required this.name,
    required this.code,
    this.sets = 3,
    this.reps = 12,
    this.restSeconds = 90,
    this.keyPoints = const [],
  });

  final String name;
  final String code;
  final int sets;
  final int reps;
  final int restSeconds;

  /// 动作要领：标题和说明。
  final List<({String title, String detail})> keyPoints;
}

/// 本组的结果，由训练页在一组结束时汇总。
class SetResult {
  const SetResult({
    required this.setIndex,
    required this.reps,
    required this.targetReps,
    this.weightKg,
    this.errors = const {},
    this.stoppedEarly = false,
    this.forcedReview = false,
  });

  final int setIndex;
  final int reps;
  final int targetReps;
  final double? weightKg;

  /// 错误名称 -> 出现的第几次。
  final Map<String, List<int>> errors;

  /// 用户做不动、提前结束。
  final bool stoppedEarly;

  /// 教练强制复盘（动作暂停页）。
  final bool forcedReview;

  bool get completed => reps >= targetReps;
  int get errorTypes => errors.length;

  /// 出现错误的次数合计（同一次动作多个错误只算一次）。
  int get repsWithErrors => {for (final r in errors.values) ...r}.length;
}

/// 训练流程中的页面阶段。
enum SessionStage {
  /// 动作演示页（静音）。
  demo,

  /// 正在做组。
  inSet,

  /// 动作暂停页（强制复盘）。
  forcedReview,

  /// 组间复盘与休息。
  rest,

  /// 全部完成。
  done,
}
