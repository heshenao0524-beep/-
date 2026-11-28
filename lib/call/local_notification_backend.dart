import '../utils/lina_log.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'reminder_notification.dart';
import 'reminder_planner.dart';
import 'reminder_scheduler.dart';

/// 用系统本地通知实现“后台来电”。
///
/// - **安卓**：高重要性的“来电”类通知，带全屏意图和铃声，锁屏时直接亮屏。
/// - **iOS**：带铃声的时间敏感通知（不用 CallKit，方案 10.4）。
///
/// **这一层依赖原生，无法在单元测试里验证**：能否在后台、锁屏、省电模式下准时弹出，
/// 只能真机验证。纯逻辑（id 映射、内容、点击决策）在 `reminder_notification.dart`，
/// 有完整测试。
class LocalNotificationBackend implements ReminderBackend {
  LocalNotificationBackend({
    FlutterLocalNotificationsPlugin? plugin,
    this.onTap,
    this.timezoneName,
    this.timezoneResolver,
  }) : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;

  /// 用户点了通知（App 在后台或前台）。冷启动的点击用 [launchTap] 取。
  final void Function(TappedReminder tap)? onTap;

  /// 时区名，如 `Asia/Shanghai`。为空时用 UTC 偏移兜底。
  final String? timezoneName;

  /// 异步取设备当前时区名（如 `Asia/Shanghai`）。给了就优先于 [timezoneName]。
  final Future<String?> Function()? timezoneResolver;

  bool _ready = false;

  /// 初始化。重复调用无害。失败返回 false，调用方当作后台来电不可用。
  Future<bool> init() async {
    if (_ready) return true;
    try {
      tzdata.initializeTimeZones();
      try {
        String? name = timezoneName;
        if (timezoneResolver != null) {
          try {
            name = await timezoneResolver!() ?? name;
          } catch (_) {}
        }
        if (name != null) tz.setLocalLocation(tz.getLocation(name));
      } catch (_) {
        // 时区名不认识：下面按设备当前偏移换算，不影响准点。
      }
      const android = AndroidInitializationSettings('@mipmap/ic_launcher');
      const ios = DarwinInitializationSettings(
        // 权限在用户打开提醒时再请求，不在启动时弹。
        requestAlertPermission: false,
        requestSoundPermission: false,
        requestBadgePermission: false,
      );
      await _plugin.initialize(
        settings: const InitializationSettings(android: android, iOS: ios),
        onDidReceiveNotificationResponse: (r) {
          final t = ReminderNotification.parsePayload(r.payload);
          if (t != null) onTap?.call(t);
        },
      );
      await _createChannel();
      _ready = true;
      linaLog('remind', '系统通知已初始化，时区 ${tz.local.name}');
      return true;
    } catch (e) {
      linaLog('remind', '系统通知初始化失败：$e');
      return false;
    }
  }

  Future<void> _createChannel() async {
    final android = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (android == null) return;
    for (final old in ReminderNotification.oldChannelIds) {
      await android.deleteNotificationChannel(channelId: old);
    }
    await android.createNotificationChannel(
      AndroidNotificationChannel(
        ReminderNotification.channelId,
        ReminderNotification.channelName,
        description: ReminderNotification.channelDescription,
        importance: Importance.max,
        playSound: true,
        // 来电要用手机铃声，不是通知提示音（提示音“叮”一下就停，实测像没响）。
        sound: const UriAndroidNotificationSound(_ringtone),
        audioAttributesUsage: AudioAttributesUsage.notificationRingtone,
        enableVibration: true,
        vibrationPattern: _ringVibration,
      ),
    );
  }

  /// 系统默认铃声。
  static const _ringtone = 'content://settings/system/ringtone';

  /// 像来电一样：振一秒、停一秒。
  static final _ringVibration = Int64List.fromList([0, 1000, 1000, 1000]);

  /// 铃声和振动一直重复，直到用户处理或 [timeoutAfter] 到。安卓的 FLAG_INSISTENT。
  static final _insistent = Int32List.fromList([4]);

  /// 点通知冷启动 App 时，取到的那次点击。没有返回 null。
  Future<TappedReminder?> launchTap() async {
    try {
      final d = await _plugin.getNotificationAppLaunchDetails();
      if (d == null || !d.didNotificationLaunchApp) return null;
      return ReminderNotification.parsePayload(d.notificationResponse?.payload);
    } catch (_) {
      return null;
    }
  }

  /// 请求通知权限。iOS 弹系统授权框；安卓 13 以上请求通知权限，再请求全屏意图
  /// 和精确闹钟（没有它们，来电不能锁屏亮屏、也可能不准时）。
  Future<bool> requestPermissions() async {
    if (!await init()) return false;
    try {
      final ios = _plugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >();
      if (ios != null) {
        return await ios.requestPermissions(
              alert: true,
              sound: true,
              badge: true,
            ) ??
            false;
      }
      final android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      if (android != null) {
        final ok = await android.requestNotificationsPermission() ?? true;
        final full = await android.requestFullScreenIntentPermission();
        final exact = await android.requestExactAlarmsPermission();
        linaLog('remind', '请求权限：通知 $ok，全屏 $full，精确闹钟 $exact');
        return ok;
      }
    } catch (e) {
      debugPrint('请求通知权限失败：$e');
    }
    return false;
  }

  @override
  Future<bool> isPermitted() async {
    if (!await init()) return false;
    try {
      final android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      if (android != null) {
        return await android.areNotificationsEnabled() ?? false;
      }
      final ios = _plugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >();
      if (ios != null) {
        final p = await ios.checkPermissions();
        return p?.isEnabled ?? false;
      }
    } catch (_) {}
    return false;
  }

  @override
  Future<void> schedule(PlannedReminder r) async {
    if (!await init()) return;
    final when = tz.TZDateTime.from(r.fireAt, tz.local);
    if (!when.isAfter(tz.TZDateTime.now(tz.local))) {
      linaLog('remind', '来电时间已过，不排系统通知：$when');
      return;
    }

    final details = NotificationDetails(
      android: AndroidNotificationDetails(
        ReminderNotification.channelId,
        ReminderNotification.channelName,
        channelDescription: ReminderNotification.channelDescription,
        importance: Importance.max,
        priority: Priority.max,
        category: AndroidNotificationCategory.call,
        fullScreenIntent: true,
        playSound: true,
        sound: const UriAndroidNotificationSound(_ringtone),
        enableVibration: true,
        vibrationPattern: _ringVibration,
        additionalFlags: _insistent,
        autoCancel: true,
        // 铃声别太久：iOS 限制 30 秒，安卓保持一致。
        timeoutAfter: 30 * 1000,
        audioAttributesUsage: AudioAttributesUsage.notificationRingtone,
      ),
      iOS: const DarwinNotificationDetails(
        presentAlert: true,
        presentSound: true,
        interruptionLevel: InterruptionLevel.timeSensitive,
      ),
    );
    await _plugin.zonedSchedule(
      id: ReminderNotification.notificationId(r.id),
      title: ReminderNotification.title(),
      body: ReminderNotification.body(r),
      scheduledDate: when,
      notificationDetails: details,
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      payload: ReminderNotification.payload(r),
    );
    linaLog('remind', '已排系统来电通知：$when（训练 ${r.trainingAt}）');
    await _logExactAlarm();
  }

  /// 安卓 12 以上没有精确闹钟权限时，通知会被系统推迟，可能晚很久才响。
  Future<void> _logExactAlarm() async {
    try {
      final android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      if (android == null) return;
      final exact = await android.canScheduleExactNotifications();
      final pending = await _plugin.pendingNotificationRequests();
      linaLog(
        'remind',
        '精确闹钟权限：${exact == true ? '有' : '没有（来电可能不准点）'}；系统里待响 ${pending.length} 个',
      );
    } catch (_) {}
  }

  @override
  Future<void> cancel(String id) async {
    if (!await init()) return;
    await _plugin.cancel(id: ReminderNotification.notificationId(id));
  }

  @override
  Future<void> cancelAll() async {
    if (!await init()) return;
    await _plugin.cancelAll();
  }
}
