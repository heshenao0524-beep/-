import '../../coach/session_plan.dart';

/// 这一组做得很好：做满目标次数，有问题的次数不超过一成，没被强制暂停、没中途放弃。
///
/// 做得好就不打断他：留在训练画面休息，教练夸一句；
/// 问题多才进复盘页，坐下来看哪里要改。
bool isCleanSet(SetResult r) {
  if (!r.hasFullAssessment ||
      !r.completed ||
      r.stoppedEarly ||
      r.forcedPause ||
      r.reps <= 0) {
    return false;
  }
  return r.repsWithErrors * 10 <= r.reps;
}

/// 复盘页展示的数据，从一组的真实结果算出。算不出来的字段是 null，页面不显示。
///
/// 不编造：没有 AI 总结、没有对比视频时，页面就不画那一块。
class ReviewSummary {
  const ReviewSummary({
    required this.completedText,
    required this.stabilityPercent,
    required this.attentionCount,
    required this.mainError,
    required this.mainErrorReps,
  });

  /// “12 / 12”
  final String completedText;

  /// 动作稳定度：没有错误的次数占比，0 到 100。没做过动作时为 null。
  final int? stabilityPercent;

  /// 出现过的错误类型数。
  final int attentionCount;

  /// 出现次数最多的错误；没有错误时为 null。
  final String? mainError;
  final List<int> mainErrorReps;

  bool get hasError => mainError != null;

  factory ReviewSummary.from(SetResult r) {
    int? stability;
    if (r.hasFullAssessment) {
      final clean = r.reps - r.repsWithErrors;
      stability = ((clean < 0 ? 0 : clean) * 100 / r.reps).round();
    }
    String? main;
    var mainReps = const <int>[];
    for (final e in r.errors.entries) {
      if (e.value.isEmpty) continue;
      if (main == null || e.value.length > mainReps.length) {
        main = e.key;
        mainReps = List.of(e.value)..sort();
      }
    }
    return ReviewSummary(
      completedText: '${r.reps} / ${r.targetReps}',
      stabilityPercent: stability,
      attentionCount: r.errorTypes,
      mainError: main,
      mainErrorReps: mainReps,
    );
  }
}
