import 'training_state.dart';

class IllegalTransition implements Exception {
  IllegalTransition(this.from, this.to);
  final TrainingState from;
  final TrainingState to;

  @override
  String toString() => 'IllegalTransition($from -> $to)';
}

/// 训练状态机：只负责状态与转移合法性，不含任何话术。
class TrainingStateMachine {
  TrainingStateMachine({TrainingState initial = TrainingState.noSession})
    : _state = initial;

  TrainingState _state;
  TrainingState? _beforePause;
  final _listeners = <void Function(TrainingState from, TrainingState to)>[];

  TrainingState get state => _state;

  /// 暂停前所处的状态；不在暂停中为 null。
  TrainingState? get beforePause => _beforePause;

  void addListener(void Function(TrainingState from, TrainingState to) cb) =>
      _listeners.add(cb);

  bool canGo(TrainingState to) {
    if (to == _state) return false;
    if (_state == TrainingState.paused) {
      // 暂停只能回到暂停前的状态，或者结束。
      return to == _beforePause || to == TrainingState.closing;
    }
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
    if (to == TrainingState.paused) {
      _beforePause = from;
    } else if (from == TrainingState.paused) {
      _beforePause = null;
    }
    _state = to;
    for (final cb in List.of(_listeners)) {
      cb(from, to);
    }
  }

  /// 暂停；已暂停或没有会话时无效。
  bool pause() => tryGo(TrainingState.paused);

  /// 恢复到暂停前的状态。
  bool resume() {
    final back = _beforePause;
    if (_state != TrainingState.paused || back == null) return false;
    return tryGo(back);
  }
}
