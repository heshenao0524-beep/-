/// 暂停、恢复和“从第 N 次接着做”的计数换算。
///
/// 识别器永远从 0 数起，它不知道暂停和续做。这里维护一个“已确认次数”：
/// - 正常运行时，已确认次数 = 起始次数 + 识别器次数 - 基线。
/// - 暂停时，已确认次数冻结。暂停期间识别器可能因为帧间隔过大，把暂停前未完成的
///   那一次结束并计入，这一次不算数。
/// - 恢复时，把基线设为识别器此刻的次数，之后只数新增的。
class RepCounterOffset {
  RepCounterOffset({int startFrom = 0}) : _start = startFrom;

  int _start;

  /// 识别器次数里不计入的部分。
  int _base = 0;

  /// 识别器最近一次报告的累计次数。
  int _sdk = 0;

  /// 暂停时冻结的显示次数；非暂停时为 null。
  int? _frozen;

  bool get paused => _frozen != null;

  /// 页面显示和上报的次数。
  int get shown => _frozen ?? (_start + (_sdk - _base));

  /// 识别器报告累计次数。返回显示次数是否变化。
  bool onSdkReps(int sdkReps) {
    final before = shown;
    // 识别器的次数只增不减；变小说明识别器被重建了，从它的 0 重新数。
    if (sdkReps < _sdk) _base = 0;
    _sdk = sdkReps;
    return shown != before;
  }

  void pause() {
    _frozen ??= shown;
  }

  /// 恢复：暂停期间识别器多数的那半次不算。
  void resume() {
    final frozen = _frozen;
    if (frozen == null) return;
    _frozen = null;
    // 让恢复这一刻的显示次数等于冻结值：start + sdk - base = frozen。
    _base = _start + _sdk - frozen;
  }

  /// 他说数错了：把显示的次数改成 [n]，之后接着往上数。
  /// 运行中改起点，识别器后面新数的次数照样累加；暂停中直接改冻结的数，
  /// 恢复时会按它重新对齐。
  void correctTo(int n) {
    if (_frozen != null) {
      _frozen = n;
      return;
    }
    _start += n - shown;
  }

  /// 新的一组（识别器重建，从 0 数起）。
  void reset({int startFrom = 0}) {
    _frozen = null;
    _base = 0;
    _sdk = 0;
    _start = startFrom;
  }
}
