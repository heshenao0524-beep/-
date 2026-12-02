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
  SetStats();

  final Map<String, ErrorRecord> errors = {};
  final Set<int> evaluatedReps = {};

  /// 每次动作发力那一段用了多久（毫秒），按第几次记。个别次数拿不到时长
  /// （暂停后接着做、补发的顶点），所以不一定每次都有。只记数字，不下结论：
  /// 慢不慢、是不是累了，由教练结合动作和他说的话自己判断。
  final Map<int, int> concentricMsByRep = {};

  void addConcentric(int repIndex, int ms) => concentricMsByRep[repIndex] = ms;

  /// 用户要求的次数修正；null 表示以感知为准。
  int? repOverride;

  void addError(String type, int repIndex, {String? side}) {
    evaluatedReps.add(repIndex);
    final rec = errors.putIfAbsent(type, () => ErrorRecord(side: side));
    if (!rec.reps.contains(repIndex)) rec.reps.add(repIndex);
    rec.side ??= side;
  }

  void dispute(String type) {
    errors.putIfAbsent(type, ErrorRecord.new).disputed = true;
  }

  bool isDisputed(String type) => errors[type]?.disputed ?? false;

  /// 有用时记录的动作，按第几次排好：(第几次, 秒)。
  List<(int, double)> get timedReps {
    final reps = concentricMsByRep.keys.toList()..sort();
    return [for (final r in reps) (r, concentricMsByRep[r]! / 1000)];
  }

  /// 最先记到的 3 次和最近记到的 3 次的平均用时（秒）。
  /// 不足 6 次有记录的不给，数据太少比不出来。
  ({double first, double last})? get paceSeconds {
    final t = timedReps;
    if (t.length < 6) return null;
    double avg(Iterable<(int, double)> xs) =>
        xs.fold(0.0, (sum, e) => sum + e.$2) / xs.length;
    return (first: avg(t.take(3)), last: avg(t.skip(t.length - 3)));
  }

  /// 他说数错了，实际只做了 [n] 次：第 n 次以后的用时和错误不属于这一组。
  /// 被他否认过的错误记录留着，否认本身还要作数。
  void trimAfter(int n) {
    evaluatedReps.removeWhere((rep) => rep > n);
    concentricMsByRep.removeWhere((rep, _) => rep > n);
    for (final r in errors.values) {
      r.reps.removeWhere((rep) => rep > n);
    }
    errors.removeWhere((_, r) => r.reps.isEmpty && !r.disputed);
  }

  /// 出现过错误的次数合计（同一次动作的多个错误只算一次）。
  int get repsWithErrors => {for (final r in errors.values) ...r.reps}.length;
}
