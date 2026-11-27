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

  /// 每次动作发力那一段用了多久（秒），按动作先后。
  /// 个别次数拿不到时长，所以可能比做的次数少。只给数字，不下结论：
  /// 慢不慢、是不是累了，由教练结合动作和他说的话自己判断。
  List<double> get concentricSeconds => [
    for (final ms in concentricMs) ms / 1000,
  ];

  /// 前 3 次和最近 3 次的平均用时（秒）。不足 6 次不给，数据太少比不出来。
  ({double first, double last})? get paceSeconds {
    if (concentricMs.length < 6) return null;
    double avg(Iterable<int> xs) => xs.reduce((a, b) => a + b) / xs.length / 1000;
    return (
      first: avg(concentricMs.take(3)),
      last: avg(concentricMs.skip(concentricMs.length - 3)),
    );
  }

  /// 出现过错误的次数合计（同一次动作的多个错误只算一次）。
  int get repsWithErrors => {for (final r in errors.values) ...r.reps}.length;
}
