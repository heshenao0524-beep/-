import 'package:flutter/services.dart';

/// 系统设置跳转。
///
/// Android 的普通 App 没有权限直接清理系统或其他应用的缓存，只能打开系统
/// 存储设置页，由用户手动清理。
class SystemSettings {
  const SystemSettings._();

  static const _channel = MethodChannel('lina/system_settings');

  /// 打开 Android「存储」设置页。
  static Future<void> openStorageSettings() {
    return _channel.invokeMethod<void>('openStorageSettings');
  }
}
