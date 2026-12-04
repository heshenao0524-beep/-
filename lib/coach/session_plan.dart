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

  Map<String, dynamic> toRecord() => {
    'name': name,
    'code': code,
    'sets': sets,
    'reps': reps,
    'rest_seconds': restSeconds,
    'key_points': [
      for (final p in keyPoints) {'title': p.title, 'detail': p.detail},
    ],
  };
  factory PlannedExercise.fromRecord(Map<String, dynamic> r) => PlannedExercise(
    name: r['name'],
    code: r['code'],
    sets: r['sets'],
    reps: r['reps'],
    restSeconds: r['rest_seconds'],
    keyPoints: [
      for (final p in r['key_points'])
        (title: p['title'] as String, detail: p['detail'] as String),
    ],
  );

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
    this.disputed = const [],
    this.evaluatedReps = 0,
    this.stoppedEarly = false,
    this.forcedPause = false,
  });

  final int setIndex;
  final int reps;
  final int targetReps;
  final double? weightKg;

  /// 错误名称 -> 出现的第几次。
  final Map<String, List<int>> errors;
  final List<String> disputed;
  final int evaluatedReps;
  Map<String, dynamic> toRecord() => {
    'set': setIndex,
    'reps': reps,
    'target_reps': targetReps,
    'weight_kg': weightKg,
    'errors': errors,
    'disputed': disputed,
    'evaluated_reps': evaluatedReps,
    'stopped_early': stoppedEarly,
    'forced_pause': forcedPause,
  };
  factory SetResult.fromRecord(Map<String, dynamic> r) => SetResult(
    setIndex: r['set'],
    reps: r['reps'],
    targetReps: r['target_reps'],
    weightKg: (r['weight_kg'] as num?)?.toDouble(),
    errors: {
      for (final e in (r['errors'] as Map).entries)
        e.key as String: (e.value as List).cast<int>(),
    },
    disputed: (r['disputed'] as List).cast<String>(),
    evaluatedReps: r['evaluated_reps'],
    stoppedEarly: r['stopped_early'],
    forcedPause: r['forced_pause'],
  );
  bool get hasFullAssessment => reps > 0 && evaluatedReps == reps;

  /// 用户做不动、提前结束。
  final bool stoppedEarly;

  /// 本组中途进入过强制暂停（阈值触发或用户主动暂停）。
  final bool forcedPause;

  bool get completed => reps >= targetReps;
  int get errorTypes => errors.length;

  /// 出现错误的次数合计（同一次动作多个错误只算一次）。
  int get repsWithErrors => {for (final r in errors.values) ...r}.length;
}
