import 'memory_models.dart';

/// 一个动作的成长档案：他在这个动作上所有的变化，好的、坏的、改正过的。
///
/// 从每组历史算出来，不另外存：历史是事实，档案只是换个说法交给教练。
/// 档案里不挑“该说哪条”，全部写出来，什么时候提、提哪件由教练自己判断。
class GrowthProfile {
  const GrowthProfile._();

  /// 连续这么多组没再出现，算改好了。
  static const fixedAfterSets = 3;

  /// [history] 是这个用户全部的每组历史（新的在后）。返回每个动作一段话，
  /// 按最近练过的在前。没有历史返回空。
  ///
  /// [monthly] 是被压缩掉的更早记录（所有动作的，按动作代码对应）。
  static List<String> describeAll(
    List<SetHistory> history,
    DateTime now, {
    List<MonthlyStat> monthly = const [],
  }) {
    final byCode = <String, List<SetHistory>>{};
    for (final h in history) {
      byCode.putIfAbsent(h.exerciseCode, () => []).add(h);
    }
    final codes = byCode.keys.toList()
      ..sort((a, b) => byCode[b]!.last.date.compareTo(byCode[a]!.last.date));
    return [
      for (final c in codes)
        describe(
          byCode[c]!,
          now,
          monthly: [
            for (final m in monthly)
              if (m.exerciseCode == c) m,
          ],
        ),
    ];
  }

  /// 一个动作的档案。[sets] 是这个动作的每组历史，旧的在前。
  ///
  /// [monthly] 是这个动作更早的月统计（旧的在前），只用来补一句“更早的记录”；
  /// “改好了/在好转”仍然只看 [sets] 里的明细。
  static String describe(
    List<SetHistory> sets,
    DateTime now, {
    List<MonthlyStat> monthly = const [],
  }) {
    final name = sets.last.exerciseName;
    final days = {for (final s in sets) _day(s.date)}.length;
    final out = <String>[
      '$name：练过 $days 天、${sets.length} 组，最近一次${_ago(now, sets.last.date)}',
    ];

    final load = _load(sets);
    if (load != null) out.add(load);
    final reps = _reps(sets);
    if (reps != null) out.add(reps);

    final problems = _problems(sets, now);
    if (problems.isEmpty) {
      out.add('一直没出现过问题');
    } else {
      out.addAll(problems);
    }

    final clean = sets.where((s) => s.problems.isEmpty && s.reps > 0).length;
    if (clean > 0 && problems.isNotEmpty) out.add('$clean 组全程没问题');

    final earlier = _earlier(monthly);
    if (earlier != null) out.add(earlier);

    final disputed = {for (final s in sets) ...s.disputed};
    if (disputed.isNotEmpty) {
      out.add('他说过没有这些问题：${disputed.join('、')}（提醒前要更有把握）');
    }
    return out.join('；');
  }

  /// 更早的记录：只写首尾月份、合计组数、重量区间和问题合计（最多 3 个）。
  static String? _earlier(List<MonthlyStat> monthly) {
    if (monthly.isEmpty) return null;
    final ms = [...monthly]..sort((a, b) => a.month.compareTo(b.month));
    final sets = ms.fold<int>(0, (a, m) => a + m.sets);
    final range = ms.first.month == ms.last.month
        ? ms.first.month
        : '${ms.first.month} 至 ${ms.last.month}';
    final b = StringBuffer('更早的记录（$range）共 $sets 组');
    final mins = [for (final m in ms) ?m.minKg];
    final maxs = [for (final m in ms) ?m.maxKg];
    if (mins.isNotEmpty && maxs.isNotEmpty) {
      final lo = mins.reduce((a, c) => a < c ? a : c);
      final hi = maxs.reduce((a, c) => a > c ? a : c);
      b.write(lo == hi ? '，重量${_kg(lo)}公斤' : '，重量${_kg(lo)}到${_kg(hi)}公斤');
    }
    final total = <String, int>{};
    for (final m in ms) {
      m.problems.forEach((k, v) => total[k] = (total[k] ?? 0) + v);
    }
    if (total.isNotEmpty) {
      final top = total.entries.toList()
        ..sort((a, c) => c.value.compareTo(a.value));
      b.write(
        '，出现过${top.take(3).map((e) => '${e.key} ${e.value} 组').join('、')}',
      );
    }
    return b.toString();
  }

  /// 每个问题的来龙去脉：第一次、多少次、最近一次、改好了没有、改好后又犯没有。
  static List<String> _problems(List<SetHistory> sets, DateTime now) {
    final names = <String>{};
    for (final s in sets) {
      names.addAll(s.problems);
    }
    final lines = <String>[];
    for (final p in names) {
      final hit = [
        for (var i = 0; i < sets.length; i++)
          if (sets[i].problems.contains(p)) i,
      ];
      final first = sets[hit.first].date;
      final last = sets[hit.last].date;
      final after = sets.length - 1 - hit.last; // 最近一次之后又做了几组
      final total = hit.length;
      final b = StringBuffer('$p：$total 组出现过，第一次${_ago(now, first)}');
      if (after >= fixedAfterSets) {
        b.write('，已经改好了（最后一次${_ago(now, last)}，之后 $after 组都没再出现）');
      } else if (after > 0) {
        b.write('，最近一次${_ago(now, last)}，之后 $after 组没出现，在好转');
      } else {
        b.write('，最近这组还有');
        if (_relapsed(hit)) b.write('，之前改好过一阵又出现了');
      }
      lines.add(b.toString());
    }
    return lines;
  }

  static bool _relapsed(List<int> hit) {
    for (var i = 1; i < hit.length; i++) {
      if (hit[i] - hit[i - 1] - 1 >= fixedAfterSets) return true;
    }
    return false;
  }

  /// 重量变化：最早练的时候和最近一次。
  static String? _load(List<SetHistory> sets) {
    final kg = [
      for (final s in sets)
        if (s.weightKg != null) s,
    ];
    if (kg.isEmpty) return null;
    final a = kg.first.weightKg!;
    final b = kg.last.weightKg!;
    if (a == b) return '重量一直是${_kg(b)}公斤';
    return '重量从${_kg(a)}公斤${b > a ? '加到' : '降到'}${_kg(b)}公斤';
  }

  /// 次数：最近一天每组做满了没有，和以前比。
  static String? _reps(List<SetHistory> sets) {
    final lastDay = _day(sets.last.date);
    final recent = [
      for (final s in sets)
        if (_day(s.date) == lastDay) s,
    ];
    final full = recent
        .where((s) => s.reps >= s.targetReps && s.targetReps > 0)
        .length;
    final early = recent.where((s) => s.stoppedEarly).length;
    final parts = <String>[
      '最近一天 ${recent.length} 组，每组 ${recent.map((s) => s.reps).join('、')} 次',
    ];
    if (full == recent.length && recent.isNotEmpty) {
      parts.add('都做满了');
    } else if (early > 0) {
      parts.add('$early 组没做完');
    }
    final older = [
      for (final s in sets)
        if (_day(s.date) != lastDay) s,
    ];
    if (older.isNotEmpty) {
      final oldFull =
          older
              .where((s) => s.reps >= s.targetReps && s.targetReps > 0)
              .length /
          older.length;
      final nowFull = recent.isEmpty ? 0 : full / recent.length;
      if (nowFull > oldFull + 0.2) parts.add('比以前做得满');
      if (nowFull < oldFull - 0.2) parts.add('比以前吃力');
    }
    return parts.join('，');
  }

  static String _kg(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

  static String _ago(DateTime now, DateTime t) {
    final d = _day(now).difference(_day(t)).inDays;
    if (d <= 0) return '是今天';
    if (d == 1) return '是昨天';
    if (d < 7) return '是$d天前';
    if (d < 30) return '是${d ~/ 7}周前';
    return '是${d ~/ 30}个月前';
  }
}
