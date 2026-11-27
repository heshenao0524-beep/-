import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:permission_handler/permission_handler.dart';

import 'local_notification_backend.dart';
import 'reminder_notification.dart';
import 'reminder_scheduler.dart';

/// 提醒来电依赖的系统能力：本地通知、权限、系统设置、点击通知。
///
/// 做成接口是为了让界面和宿主能用假的实现测试；真实实现是 [NativeReminderSystem]。
abstract interface class ReminderSystem {
  ReminderBackend get backend;

  /// 用户点了通知（App 在前台或后台）。
  Stream<TappedReminder> get taps;

  /// 点通知冷启动 App 时的那次点击。
  Future<TappedReminder?> launchTap();

  /// 弹系统授权框。返回是否已授权。
  Future<bool> requestPermission();

  Future<bool> isPermitted();

  Future<void> openSystemSettings();
}

class NativeReminderSystem implements ReminderSystem {
  NativeReminderSystem() {
    _backend = LocalNotificationBackend(
      onTap: _taps.add,
      timezoneResolver: () async =>
          (await FlutterTimezone.getLocalTimezone()).identifier,
    );
  }

  /// 全 App 共用一个：插件只能初始化一份。
  static final NativeReminderSystem instance = NativeReminderSystem();

  final _taps = StreamController<TappedReminder>.broadcast();
  late final LocalNotificationBackend _backend;

  @override
  ReminderBackend get backend => _backend;

  @override
  Stream<TappedReminder> get taps => _taps.stream;

  @override
  Future<TappedReminder?> launchTap() async {
    if (!await _backend.init()) return null;
    return _backend.launchTap();
  }

  @override
  Future<bool> requestPermission() => _backend.requestPermissions();

  @override
  Future<bool> isPermitted() => _backend.isPermitted();

  @override
  Future<void> openSystemSettings() async {
    try {
      await openAppSettings();
    } catch (e) {
      debugPrint('打开系统设置失败：$e');
    }
  }
}
