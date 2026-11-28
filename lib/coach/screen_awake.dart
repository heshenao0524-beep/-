import 'package:wakelock_plus/wakelock_plus.dart';

import 'training_state.dart';

/// 屏幕常亮的底层开关。抽出来是为了单测不依赖原生插件。
abstract interface class WakelockBackend {
  Future<void> enable();
  Future<void> disable();
}

class PluginWakelock implements WakelockBackend {
  @override
  Future<void> enable() => WakelockPlus.enable();

  @override
  Future<void> disable() => WakelockPlus.disable();
}

/// 训练期间保持屏幕常亮：用户组中不看手机，锁屏会让相机停止。
///
/// 有会话的状态常亮；没有会话（演示页、机位页之外的 noSession）和结束后释放。
/// 暂停时也保持常亮，因为暂停后用户很快会继续。
class ScreenAwake {
  ScreenAwake({WakelockBackend? backend})
    : _backend = backend ?? PluginWakelock();

  final WakelockBackend _backend;
  bool _on = false;

  bool get isOn => _on;

  /// 串行化：同一时刻只有一个底层调用在飞，期间的请求只记最后一个目标状态。
  bool _want = false;
  Future<void>? _applying;

  /// 根据当前训练状态更新。幂等；多次快速调用只有最后一次的状态生效。
  Future<void> update(TrainingState state) {
    _want = state != TrainingState.noSession && state != TrainingState.closing;
    return _apply();
  }

  Future<void> _apply() {
    return _applying ??= _drain().whenComplete(() => _applying = null);
  }

  Future<void> _drain() async {
    while (_want != _on) {
      final want = _want;
      try {
        if (want) {
          await _backend.enable();
        } else {
          await _backend.disable();
        }
        _on = want;
      } catch (_) {
        // 常亮失败不能影响训练；下次状态变化会重试。
        return;
      }
    }
  }

  /// 页面销毁时强制释放。
  Future<void> release() async {
    _want = false;
    final running = _applying;
    if (running != null) await running;
    if (!_on) return;
    try {
      await _backend.disable();
    } catch (_) {}
    _on = false;
  }
}
