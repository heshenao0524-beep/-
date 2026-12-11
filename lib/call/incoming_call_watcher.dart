import 'dart:async';

import 'reminder_planner.dart';

/// App 在前台时，到点了就通知界面弹出来电。
///
/// 只管“该不该响”，不画界面；界面通过 [onIncoming] 弹出应用内来电弹窗。
/// 后台和锁屏时的来电要靠系统通知（见 `ReminderBackend`），这里不负责。
class IncomingCallWatcher {
  IncomingCallWatcher({
    required this.onIncoming,
    this.onMissed,
    this.ringTimeout = const Duration(seconds: 30),
    this.lateTolerance = const Duration(minutes: 2),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// 该响了。界面弹出来电弹窗，返回是否接听；超时没人理就是未接。
  final void Function(PlannedReminder r) onIncoming;

  /// 响了没人接（超时或拒接）。落一条“未接来电”，**不重拨**。
  final void Function(PlannedReminder r)? onMissed;

  /// 响铃多久没人接算未接。iOS 通知铃声不超过 30 秒，这里保持一致。
  final Duration ringTimeout;

  /// 到点后最多晚多久还补响。App 刚从后台回来时可能已经晚了一会儿。
  /// 超过这个时间就直接算未接，不再响（电话晚了很久再响没有意义）。
  final Duration lateTolerance;

  final DateTime Function() _now;

  List<PlannedReminder> _planned = const [];
  final Set<String> _handled = {};
  Timer? _timer;
  PlannedReminder? _ringing;
  Timer? _ringTimer;

  PlannedReminder? get ringing => _ringing;

  /// 排期或设置变化后，更新要盯的提醒。已经处理过的不会再响。
  void update(List<PlannedReminder> planned) {
    _planned = [...planned]..sort((a, b) => a.fireAt.compareTo(b.fireAt));
    _arm();
  }

  bool _foreground = true;

  void setForeground(bool foreground) {
    _foreground = foreground;
    _arm();
  }

  void _arm() {
    _timer?.cancel();
    _timer = null;
    if (!_foreground || _ringing != null) return;
    final next = _nextUnhandled();
    if (next == null) return;
    final wait = next.fireAt.difference(_now());
    _timer = Timer(wait.isNegative ? Duration.zero : wait, _fire);
  }

  PlannedReminder? _nextUnhandled() {
    for (final r in _planned) {
      if (!_handled.contains(_key(r))) return r;
    }
    return null;
  }

  void _fire() {
    final r = _nextUnhandled();
    if (r == null || _ringing != null) return;
    _handled.add(_key(r));
    final late = _now().difference(r.fireAt);
    if (late > lateTolerance) {
      // 太晚了：不响，直接记未接。
      onMissed?.call(r);
      _arm();
      return;
    }
    _ringing = r;
    onIncoming(r);
    _ringTimer = Timer(ringTimeout, () {
      if (_ringing == r) {
        _ringing = null;
        onMissed?.call(r);
        _arm();
      }
    });
  }

  /// 用户接听了。
  void answered() {
    _ringTimer?.cancel();
    _ringing = null;
    _arm();
  }

  /// 用户拒接。算未接，不重拨。
  void declined() {
    final r = _ringing;
    _ringTimer?.cancel();
    _ringing = null;
    if (r != null) onMissed?.call(r);
    _arm();
  }

  /// 这个来电已经在别处处理了（比如用户点了系统通知接听），不要再响。
  void markHandled(PlannedReminder r) {
    _handled.add(_key(r));
    _arm();
  }

  /// App 回到前台时调用：补上期间错过的。
  void resume() => _arm();

  void dispose() {
    _timer?.cancel();
    _ringTimer?.cancel();
  }

  static String _key(PlannedReminder r) =>
      '${r.id}@${r.fireAt.toIso8601String()}';
}
