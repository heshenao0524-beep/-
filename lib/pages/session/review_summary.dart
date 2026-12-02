import '../../coach/session_plan.dart';

/// 这一组做得很好：做满目标次数，有问题的次数不超过一成，没被强制暂停、没中途放弃。
///
/// 它只表示训练表现；若记录了错误，休息仍去复盘页展示明细。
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
    required this.errorDetails,
  });

  /// “12 / 12”
  final String completedText;

  /// 动作稳定度：没有错误的次数占比，0 到 100。没做过动作时为 null。
  final int? stabilityPercent;

  /// 出现过的错误类型数。
  int get attentionCount => errorDetails.length;

  /// 本组各错误的名称与次数序号，出现得多的优先。
  final List<({String name, List<int> reps})> errorDetails;

  /// 出现次数最多的错误；没有错误时为 null。
  String? get mainError => hasError ? errorDetails.first.name : null;
  List<int> get mainErrorReps =>
      hasError ? errorDetails.first.reps : const <int>[];

  bool get hasError => errorDetails.isNotEmpty;

  factory ReviewSummary.from(SetResult r) {
    int? stability;
    if (r.hasFullAssessment) {
      final clean = r.reps - r.repsWithErrors;
      stability = ((clean < 0 ? 0 : clean) * 100 / r.reps).round();
    }
    final errors =
        [
          for (final e in r.errors.entries)
            if (e.value.isNotEmpty)
              (name: e.key, reps: e.value.toSet().toList()..sort()),
        ]..sort((a, b) {
          final count = b.reps.length.compareTo(a.reps.length);
          return count == 0 ? a.name.compareTo(b.name) : count;
        });
    return ReviewSummary(
      completedText: '${r.reps} / ${r.targetReps}',
      stabilityPercent: stability,
      errorDetails: errors,
    );
  }
}
