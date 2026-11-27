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

  /// 根据当前训练状态更新。幂等。
  Future<void> update(TrainingState state) async {
    final want =
        state != TrainingState.noSession && state != TrainingState.closing;
    if (want == _on) return;
    try {
      if (want) {
        await _backend.enable();
      } else {
        await _backend.disable();
      }
      _on = want;
    } catch (_) {
      // 常亮失败不能影响训练；下次状态变化会重试。
    }
  }

  /// 页面销毁时强制释放。
  Future<void> release() async {
    if (!_on) return;
    try {
      await _backend.disable();
    } catch (_) {}
    _on = false;
  }
}
