import 'package:flutter/material.dart';
import 'package:flutter_lina/app/app_session.dart';
import 'package:flutter_lina/call/reminder_notification.dart';
import 'package:flutter_lina/call/reminder_planner.dart';
import 'package:flutter_lina/call/reminder_scheduler.dart';
import 'package:flutter_lina/call/reminder_system.dart';
import 'package:flutter_lina/call/reminder_settings_store.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/models/v1/lina_settings.dart';
import 'package:flutter_lina/pages/mine/reminder_settings_page.dart';
import 'package:flutter_lina/pages/mine/setting_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late MemoryKeyValueStore kv;
  late ReminderSettingsStore store;
  // 契约设置假实现：页面现在以 /api/v1/user/settings 为准，本机只是镜像。
  late LinaSettings contract;

  setUp(() {
    // 一次性迁移标记走 PrefsKeyValueStore，需要 mock shared_preferences。
    SharedPreferences.setMockInitialValues({});
    kv = MemoryKeyValueStore();
    store = ReminderSettingsStore(store: kv, userId: 'u1');
    contract = const LinaSettings();
  });

  Future<void> open(
    WidgetTester t, {
    ReminderSettingsStore? s,
    Future<TimeOfDay?> Function(BuildContext, TimeOfDay)? pick,
    Future<bool> Function()? permission,
    Future<void> Function()? openSettings,
    Future<bool> Function()? request,
  }) async {
    t.view.physicalSize = const Size(900, 2400);
    t.view.devicePixelRatio = 2.0;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    await t.pumpWidget(
      MaterialApp(
        home: ReminderSettingsPage(
          store: s ?? store,
          pickTime: pick,
          permissionStatus: permission,
          openSystemSettings: openSettings,
          requestPermission: request,
          settingsLoader: () async => contract,
          settingsSaver: (next) async => contract = next,
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  bool on(WidgetTester t, String key) =>
      t.widget<Switch>(find.byKey(ValueKey(key))).value;

  testWidgets('reminders are on by default with 30 minutes selected', (
    t,
  ) async {
    await open(t);
    expect(on(t, 'reminder-switch'), isTrue);
    expect(
      t.widget<ChoiceChip>(find.byKey(const ValueKey('lead-30'))).selected,
      isTrue,
    );
    expect(
      t.widget<ChoiceChip>(find.byKey(const ValueKey('lead-15'))).selected,
      isFalse,
    );
    expect(on(t, 'quiet-switch'), isFalse);
  });

  testWidgets('switching off saves, hides the options and says so', (t) async {
    await open(t);
    await t.tap(find.byKey(const ValueKey('reminder-switch')));
    await t.pumpAndSettle();
    expect(on(t, 'reminder-switch'), isFalse);
    expect((await store.load()).enabled, isFalse);
    expect(find.byKey(const ValueKey('lead-30')), findsNothing);
    expect(find.text('提醒已关闭，不会再给你打提醒电话。'), findsOneWidget);
  });

  testWidgets('a saved off state is shown when reopened', (t) async {
    await store.save(const ReminderSettings(enabled: false));
    await open(t);
    expect(on(t, 'reminder-switch'), isFalse);
  });

  testWidgets('picking a lead time saves it', (t) async {
    await open(t);
    await t.tap(find.byKey(const ValueKey('lead-60')));
    await t.pumpAndSettle();
    expect((await store.load()).leadTime, const Duration(minutes: 60));
    expect(
      t.widget<ChoiceChip>(find.byKey(const ValueKey('lead-60'))).selected,
      isTrue,
    );
    expect(
      t.widget<ChoiceChip>(find.byKey(const ValueKey('lead-30'))).selected,
      isFalse,
    );
  });

  testWidgets('quiet hours start at 22:00 to 07:00 when switched on', (
    t,
  ) async {
    await open(t);
    await t.tap(find.byKey(const ValueKey('quiet-switch')));
    await t.pumpAndSettle();
    final s = await store.load();
    expect(s.quietStartMinutes, 22 * 60);
    expect(s.quietEndMinutes, 7 * 60);
    expect(find.text('从 22:00'), findsOneWidget);
    expect(find.text('到 07:00'), findsOneWidget);
  });

  testWidgets('quiet hours can be changed and switched off again', (t) async {
    await open(
      t,
      pick: (ctx, initial) async => const TimeOfDay(hour: 23, minute: 30),
    );
    await t.tap(find.byKey(const ValueKey('quiet-switch')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('quiet-start')));
    await t.pumpAndSettle();
    expect((await store.load()).quietStartMinutes, 23 * 60 + 30);
    expect((await store.load()).quietEndMinutes, 7 * 60, reason: '另一边不变');
    await t.tap(find.byKey(const ValueKey('quiet-switch')));
    await t.pumpAndSettle();
    expect((await store.load()).hasQuietHours, isFalse);
  });

  testWidgets('cancelling the time picker changes nothing', (t) async {
    await open(t, pick: (ctx, initial) async => null);
    await t.tap(find.byKey(const ValueKey('quiet-switch')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('quiet-end')));
    await t.pumpAndSettle();
    expect((await store.load()).quietEndMinutes, 7 * 60);
  });

  testWidgets('a save that fails is rolled back and reported', (t) async {
    await open(
      t,
      s: ReminderSettingsStore(store: _FailingKv(), userId: 'u1'),
    );
    await t.tap(find.byKey(const ValueKey('reminder-switch')));
    await t.pumpAndSettle();
    expect(on(t, 'reminder-switch'), isTrue, reason: '保存失败要回到原样');
    expect(find.byKey(const ValueKey('reminder-error')), findsOneWidget);
  });

  testWidgets('unreadable storage opens with the defaults', (t) async {
    kv.data['lina_reminder_v1_u1'] = '{broken';
    await open(t);
    expect(on(t, 'reminder-switch'), isTrue);
  });

  group('system permission', () {
    testWidgets('no warning when the notification layer is not wired in', (
      t,
    ) async {
      await open(t);
      expect(find.byKey(const ValueKey('reminder-permission')), findsNothing);
    });

    testWidgets(
      'warns when the system blocks notifications, and offers to open settings',
      (t) async {
        var opened = 0;
        await open(
          t,
          permission: () async => false,
          openSettings: () async => opened++,
        );
        expect(
          find.byKey(const ValueKey('reminder-permission')),
          findsOneWidget,
        );
        await t.tap(find.byKey(const ValueKey('reminder-open-settings')));
        expect(opened, 1);
      },
    );

    testWidgets('no warning when permitted', (t) async {
      await open(t, permission: () async => true);
      expect(find.byKey(const ValueKey('reminder-permission')), findsNothing);
    });

    testWidgets(
      'turning reminders on asks for permission; a refusal shows the warning',
      (t) async {
        await store.save(const ReminderSettings(enabled: false));
        var asked = 0;
        await open(
          t,
          permission: () async => true,
          request: () async {
            asked++;
            return false;
          },
        );
        expect(asked, 0, reason: '打开页面不该弹授权');
        await t.tap(find.byKey(const ValueKey('reminder-switch')));
        await t.pumpAndSettle();
        expect(asked, 1);
        expect(
          find.byKey(const ValueKey('reminder-permission')),
          findsOneWidget,
        );
        expect((await store.load()).enabled, isTrue, reason: '没授权也保存设置');
      },
    );

    testWidgets('a granted permission clears the warning', (t) async {
      await store.save(const ReminderSettings(enabled: false));
      await open(t, permission: () async => false, request: () async => true);
      expect(find.byKey(const ValueKey('reminder-permission')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('reminder-switch')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('reminder-permission')), findsNothing);
    });

    testWidgets(
      'turning off does not ask, and a throwing request does not break the page',
      (t) async {
        var asked = 0;
        await open(
          t,
          request: () async {
            asked++;
            throw StateError('x');
          },
        );
        await t.tap(find.byKey(const ValueKey('reminder-switch')));
        await t.pumpAndSettle();
        expect(asked, 0);
        await t.tap(find.byKey(const ValueKey('reminder-switch')));
        await t.pumpAndSettle();
        expect(asked, 1);
        expect(on(t, 'reminder-switch'), isTrue);
      },
    );

    testWidgets('a failing permission check does not break the page', (
      t,
    ) async {
      await open(t, permission: () async => throw StateError('x'));
      expect(on(t, 'reminder-switch'), isTrue);
      expect(find.byKey(const ValueKey('reminder-permission')), findsNothing);
    });
  });

  testWidgets('the settings page links to it', (t) async {
    SharedPreferences.setMockInitialValues({});
    t.view.physicalSize = const Size(900, 2400);
    t.view.devicePixelRatio = 2.0;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    await t.pumpWidget(
      AppSessionScope(
        session: AppSession()..id = 'u-reminder',
        child: MaterialApp(home: SettingPage(reminderSystem: _FakeSystem())),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('提醒来电'), findsOneWidget);
    await t.tap(find.text('提醒来电'));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('reminder-switch')), findsOneWidget);
  });
}

class _FakeSystem implements ReminderSystem {
  @override
  ReminderBackend get backend => NoopReminderBackend();
  @override
  Stream<TappedReminder> get taps => const Stream.empty();
  @override
  Future<TappedReminder?> launchTap() async => null;
  @override
  Future<bool> requestPermission() async => true;
  @override
  Future<bool> isPermitted() async => true;
  @override
  Future<void> openSystemSettings() async {}
}

class _FailingKv implements KeyValueStore {
  @override
  Future<String?> read(String key) async => null;
  @override
  Future<void> write(String key, String value) async =>
      throw StateError('disk');
  @override
  Future<void> delete(String key) async {}
}
