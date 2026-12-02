import 'dart:async';

import '../voice/realtime/realtime_bridge.dart';
import 'coach_link.dart';

/// 盯住桥接层的连接事件：断线时提示、自动重连、恢复后通知上层。
///
/// 重连用 [reconnect]（由运行时提供，用状态快照重建会话）。
/// 重试有次数上限，用完就进入 unavailable，不无限重试耗电耗流量。
class ConnectionSupervisor {
  ConnectionSupervisor({
    required this.events,
    required this.reconnect,
    required this.onLink,
    this.onDisconnectedTone,
    this.onRecovered,
    this.maxAttempts = 3,
    this.backoff = const [
      Duration(seconds: 1),
      Duration(seconds: 3),
      Duration(seconds: 6),
    ],
    Future<void> Function(Duration)? delay,
  }) : _delay = delay ?? Future<void>.delayed {
    _sub = events.listen(_onEvent);
  }

  final Stream<BridgeEvent> events;
  final Future<void> Function() reconnect;
  final void Function(CoachLink link) onLink;

  /// 断线时放一声提示音（不是教练语音）。
  final void Function()? onDisconnectedTone;

  /// 重连成功后调用：上层发快照，让教练从当前进度接着说。
  final void Function()? onRecovered;

  final int maxAttempts;
  final List<Duration> backoff;
  final Future<void> Function(Duration) _delay;

  late final StreamSubscription<BridgeEvent> _sub;
  bool _retrying = false;
  bool _disposed = false;
  CoachLink _link = CoachLink.idle;

  CoachLink get link => _link;

  void _set(CoachLink l) {
    if (_link == l) return;
    _link = l;
    onLink(l);
  }

  void markConnecting() => _set(CoachLink.connecting);
  void markReady() => _set(CoachLink.ready);
  void markUnavailable() => _set(CoachLink.unavailable);

  void _onEvent(BridgeEvent e) {
    if (_disposed || _retrying) return;
    if (e is ReconnectStarted && _link == CoachLink.ready) {
      _set(CoachLink.reconnecting);
    } else if (e is Reconnected && _link == CoachLink.reconnecting) {
      _set(CoachLink.ready);
      onRecovered?.call();
    } else if (e is Disconnected) {
      // 已经不可用或还没连上时，不重复提示。
      if (_link != CoachLink.ready && _link != CoachLink.reconnecting) return;
      unawaited(_recover());
    }
  }

  /// 用户点“重新连接”：自动重试用完进了不可用之后，再来一轮。没有提示音。
  /// 正在重试或已销毁时不重复。
  Future<void> retryNow() async {
    if (_retrying || _disposed) return;
    await _recover(tone: false);
  }

  Future<void> _recover({bool tone = true}) async {
    _retrying = true;
    _set(CoachLink.reconnecting);
    if (tone) onDisconnectedTone?.call();
    try {
      for (var i = 0; i < maxAttempts && !_disposed; i++) {
        await _delay(backoff[i < backoff.length ? i : backoff.length - 1]);
        if (_disposed) return;
        try {
          await reconnect();
          _set(CoachLink.ready);
          onRecovered?.call();
          return;
        } catch (_) {
          // 继续下一次。
        }
      }
      _set(CoachLink.unavailable);
    } finally {
      _retrying = false;
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    await _sub.cancel();
  }
}
