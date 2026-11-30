import 'training_state.dart';

class IllegalTransition implements Exception {
  IllegalTransition(this.from, this.to);
  final TrainingState from;
  final TrainingState to;

  @override
  String toString() => 'IllegalTransition($from -> $to)';
}

/// 训练状态机：只负责状态与转移合法性，不含任何话术。
///
/// 转移表是唯一依据（[allowedTransitions]），没有表外的特殊通道。
class TrainingStateMachine {
  TrainingStateMachine({TrainingState initial = TrainingState.prepareDemo})
    : _state = initial;

  TrainingState _state;
  final _listeners = <void Function(TrainingState from, TrainingState to)>[];

  TrainingState get state => _state;

  void addListener(void Function(TrainingState from, TrainingState to) cb) =>
      _listeners.add(cb);

  void removeListener(void Function(TrainingState from, TrainingState to) cb) =>
      _listeners.remove(cb);

  bool canGo(TrainingState to) {
    if (to == _state) return false;
    return allowedTransitions[_state]?.contains(to) ?? false;
  }

  /// 转移到 [to]。不合法抛 [IllegalTransition]。
  void go(TrainingState to) {
    if (!canGo(to)) throw IllegalTransition(_state, to);
    _apply(to);
  }

  /// 转移，不合法时返回 false，不抛异常。
  bool tryGo(TrainingState to) {
    if (!canGo(to)) return false;
    _apply(to);
    return true;
  }

  void _apply(TrainingState to) {
    final from = _state;
    _state = to;
    for (final cb in List.of(_listeners)) {
      cb(from, to);
    }
  }

  /// 语音工具 pause 的映射：文档没有独立 paused 状态，
  /// guiding 时用户主动暂停进入 forcedPause（与阈值强制暂停同一状态）。
  bool pause() => tryGo(TrainingState.forcedPause);

  /// 语音工具 resume 的映射：从 forcedPause 回到 guiding。
  bool resume() =>
      _state == TrainingState.forcedPause && tryGo(TrainingState.guiding);
}