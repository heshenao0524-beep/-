import '../coach/session_plan.dart';

/// 用一次训练的真实数据拼一句话摘要（不超过 [maxChars] 个字）。
///
/// 只写实际发生的事实，不评价、不编造。没有可写的内容时返回 null，宁可不记。
/// 例：“夹胸做了3组，塌腕出现最多”“练了2个动作，共24次”。
class SessionSummaryBuilder {
  const SessionSummaryBuilder._();

  static String? build({
    required List<PlannedExercise> plan,
    required List<({int exerciseIndex, SetResult result})> sets,
    bool finishedAll = true,
    int maxChars = 40,
  }) {
    final done = [
      for (final s in sets)
        if (s.result.reps > 0) s,
    ];
    if (done.isEmpty) return null;

    // 按动作汇总。
    final byEx = <int, List<SetResult>>{};
    for (final s in done) {
      byEx.putIfAbsent(s.exerciseIndex, () => []).add(s.result);
    }
    final parts = <String>[];
    final totalReps = done.fold<int>(0, (a, s) => a + s.result.reps);

    if (byEx.length == 1) {
      final i = byEx.keys.single;
      final name = _name(plan, i);
      final rs = byEx[i]!;
      parts.add('$name做了${rs.length}组');
      final err = _topError(rs);
      if (err != null) parts.add('$err出现最多');
      if (!finishedAll || rs.any((r) => r.stoppedEarly)) parts.add('没有做完');
    } else {
      parts.add('练了${byEx.length}个动作，共$totalReps次');
      final err = _topError([for (final s in done) s.result]);
      if (err != null) parts.add('$err出现最多');
      if (!finishedAll) parts.add('提前结束');
    }

    var text = parts.join('，');
    if (text.runes.length > maxChars) {
      text = String.fromCharCodes(text.runes.take(maxChars));
    }
    return text;
  }

  static String _name(List<PlannedExercise> plan, int i) =>
      (i >= 0 && i < plan.length) ? plan[i].name : '这个动作';

  /// 出现次数最多的问题；平局取先出现的。
  static String? _topError(List<SetResult> rs) {
    final counts = <String, int>{};
    for (final r in rs) {
      for (final e in r.errors.entries) {
        if (e.value.isEmpty || r.disputed.contains(e.key)) continue;
        counts[e.key] = (counts[e.key] ?? 0) + e.value.length;
      }
    }
    if (counts.isEmpty) return null;
    return counts.entries.reduce((a, b) => b.value > a.value ? b : a).key;
  }
}
