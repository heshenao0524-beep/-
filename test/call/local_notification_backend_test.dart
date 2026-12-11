import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_lina/call/local_notification_backend.dart';
import 'package:flutter_lina/call/reminder_notification.dart';
import 'package:flutter_lina/call/reminder_planner.dart';
import 'package:flutter_test/flutter_test.dart';

/// 只验证“我们发给原生层的调用对不对”，不验证系统真的会不会准点弹出。
/// 后者只能真机验证。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  final calls = <MethodCall>[];
  var enabled = true;
  var failInit = false;

  setUp(() {
    // 真机上由 Flutter 工具在启动时自动注册平台实现，测试里要手动做同样的事。
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    calls.clear();
    enabled = true;
    failInit = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (failInit && call.method == 'initialize') {
            throw PlatformException(code: 'x');
          }
          switch (call.method) {
            case 'areNotificationsEnabled':
              return enabled;
            case 'initialize':
            case 'createNotificationChannel':
            case 'zonedSchedule':
            case 'cancel':
              return true;
            case 'requestNotificationsPermission':
            case 'requestFullScreenIntentPermission':
            case 'requestExactAlarmsPermission':
              return true;
            case 'getNotificationAppLaunchDetails':
              return null;
          }
          return null;
        });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  PlannedReminder reminder(String id, DateTime fire) => PlannedReminder(
    id: id,
    fireAt: fire,
    trainingAt: fire.add(const Duration(minutes: 30)),
    scheduleId: 1,
  );

  test('init sets up the plugin and the call channel once', () async {
    final b = LocalNotificationBackend(timezoneName: 'Asia/Shanghai');
    expect(await b.init(), isTrue);
    expect(await b.init(), isTrue);
    expect(calls.where((c) => c.method == 'initialize'), hasLength(1));
  });

  test('a failing init reports false instead of throwing', () async {
    failInit = true;
    final b = LocalNotificationBackend();
    expect(await b.init(), isFalse);
    await expectLater(
      b.schedule(reminder('r', DateTime.now().add(const Duration(hours: 1)))),
      throwsStateError,
    );
    await b.cancel('r');
    expect(await b.isPermitted(), isFalse);
  });

  test('cancel uses the same number the reminder was scheduled with', () async {
    final b = LocalNotificationBackend(timezoneName: 'Asia/Shanghai');
    await b.cancel('remind-1');
    final c = calls.lastWhere((c) => c.method == 'cancel');
    final args = Map<Object?, Object?>.from(c.arguments as Map);
    expect(args['id'], ReminderNotification.notificationId('remind-1'));
  });

  test('permission follows what the system says', () async {
    final b = LocalNotificationBackend(timezoneName: 'Asia/Shanghai');
    expect(await b.isPermitted(), isTrue);
    enabled = false;
    expect(await b.isPermitted(), isFalse);
  });

  test('a time that has already passed is not scheduled', () async {
    final b = LocalNotificationBackend(timezoneName: 'Asia/Shanghai');
    await expectLater(
      b.schedule(
        reminder('r', DateTime.now().subtract(const Duration(minutes: 5))),
      ),
      throwsStateError,
    );
    expect(calls.where((c) => c.method == 'zonedSchedule'), isEmpty);
  });

  test('a future reminder is scheduled with the call settings', () async {
    final b = LocalNotificationBackend(timezoneName: 'Asia/Shanghai');
    final r = reminder(
      'remind-7',
      DateTime.now().add(const Duration(hours: 2)),
    );
    await b.schedule(r);
    final c = calls.lastWhere((c) => c.method == 'zonedSchedule');
    final a = Map<Object?, Object?>.from(c.arguments as Map);
    expect(a['id'], ReminderNotification.notificationId('remind-7'));
    expect(a['title'], 'Lumi 来电');
    expect(a['payload'], ReminderNotification.payload(r));
    final platform = Map<Object?, Object?>.from(a['platformSpecifics'] as Map);
    expect(platform['channelId'], ReminderNotification.channelId);
    expect(platform['fullScreenIntent'], isTrue);
    expect(platform['category'], 'call');
    expect(platform['timeoutAfter'], 30000);
  });

  test(
    'scheduling the same reminder twice uses the same id, so it replaces',
    () async {
      final b = LocalNotificationBackend(timezoneName: 'Asia/Shanghai');
      final r = reminder(
        'remind-7',
        DateTime.now().add(const Duration(hours: 2)),
      );
      await b.schedule(r);
      await b.schedule(r);
      final ids = calls
          .where((c) => c.method == 'zonedSchedule')
          .map((c) => (c.arguments as Map)['id'])
          .toSet();
      expect(ids, hasLength(1));
    },
  );

  test('an unknown time zone name does not break scheduling', () async {
    final b = LocalNotificationBackend(timezoneName: 'Not/AZone');
    await b.schedule(
      reminder('r', DateTime.now().add(const Duration(hours: 2))),
    );
    expect(calls.where((c) => c.method == 'zonedSchedule'), hasLength(1));
  });

  test('launch details with no tap give null', () async {
    final b = LocalNotificationBackend(timezoneName: 'Asia/Shanghai');
    await b.init();
    expect(await b.launchTap(), isNull);
  });
}
