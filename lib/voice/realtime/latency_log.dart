/// 一次开口的时间点（毫秒，单调时钟）。
///
/// t0 感知事件；t1 观察发出；t2 触发生成；t3 首个有效音频包；t4 提交本地播放队列（非扬声器回执）。
class LatencyRecord {
  LatencyRecord({required this.id, required this.kind, this.t0});

  final int id;

  /// 开口类型，如 count / reminder / safety / opening。
  final String kind;
  int? t0, t1, t2, t3, t4;
  bool expired = false;
  bool cancelled = false;

  /// 顶点到开口（t0 到 t4）。缺少任一端返回 null。
  int? get peakToSpeech => (t0 == null || t4 == null) ? null : t4! - t0!;
}

/// 收集延迟记录并计算 P90 与未开口率。只在内存里，不含用户内容。
class LatencyLog {
  final List<LatencyRecord> records = [];

  LatencyRecord start(int id, String kind, {int? t0}) {
    final r = LatencyRecord(id: id, kind: kind, t0: t0);
    records.add(r);
    return r;
  }

  /// 已开口记录的 t0 到 t4 的第 [percent] 分位（nearest-rank）。
  int? percentile(double percent) {
    final values = [
      for (final r in records)
        if (r.peakToSpeech != null) r.peakToSpeech!,
    ]..sort();
    if (values.isEmpty) return null;
    final rank = (percent / 100 * values.length).ceil().clamp(1, values.length);
    return values[rank - 1];
  }

  /// 需要回应却没开口的比例（不含过期作废和被取消的）。
  double get silentRate {
    final eligible = records.where((r) => !r.expired && !r.cancelled).toList();
    if (eligible.isEmpty) return 0;
    final silent = eligible.where((r) => r.t4 == null).length;
    return silent / eligible.length;
  }

  /// 过期作废的比例。
  double get expiredRate {
    if (records.isEmpty) return 0;
    return records.where((r) => r.expired).length / records.length;
  }
}
