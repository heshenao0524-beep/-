enum Fatigue { none, rising, high }

/// 一种错误在本组的记录。
class ErrorRecord {
  ErrorRecord({this.side});

  final List<int> reps = [];
  String? side;

  /// 用户说没犯这个错之后为 true。
  bool disputed = false;

  int get count => reps.length;
}

/// 一组内的统计。每组开始时新建。
class SetStats {
  SetStats({this.fatigueRising = 0.25, this.fatigueHigh = 0.40});

  final double fatigueRising;
  final double fatigueHigh;

  final Map<String, ErrorRecord> errors = {};
  final List<int> concentricMs = [];

  /// 用户要求的次数修正；null 表示以感知为准。
  int? repOverride;

  void addError(String type, int repIndex, {String? side}) {
    final rec = errors.putIfAbsent(type, () => ErrorRecord(side: side));
    if (!rec.reps.contains(repIndex)) rec.reps.add(repIndex);
    rec.side ??= side;
  }

  void dispute(String type) {
    errors.putIfAbsent(type, ErrorRecord.new).disputed = true;
  }

  bool isDisputed(String type) => errors[type]?.disputed ?? false;

  /// 疲劳只看速度：最近 3 次向心时长比本组前 3 次均值长多少。
  /// 少于 6 次时不判断。
  Fatigue get fatigue {
    if (concentricMs.length < 6) return Fatigue.none;
    final first = concentricMs.take(3);
    final last = concentricMs.skip(concentricMs.length - 3);
    final base = first.reduce((a, b) => a + b) / 3;
    if (base <= 0) return Fatigue.none;
    final recent = last.reduce((a, b) => a + b) / 3;
    final ratio = (recent - base) / base;
    if (ratio >= fatigueHigh) return Fatigue.high;
    if (ratio >= fatigueRising) return Fatigue.rising;
    return Fatigue.none;
  }

  /// 出现过错误的次数合计（同一次动作的多个错误只算一次）。
  int get repsWithErrors => {for (final r in errors.values) ...r.reps}.length;
}
