import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_lina/api/business/schedule_api.dart';
import 'package:flutter_lina/app/app_session.dart';
import 'package:flutter_lina/call/call_models.dart';
import 'package:flutter_lina/call/chat_inbox.dart';
import 'package:flutter_lina/call/reminder_planner.dart';
import 'package:flutter_lina/call/plan_tools.dart';
import 'package:flutter_lina/call/reminder_notification.dart';
import 'package:flutter_lina/call/reminder_scheduler.dart';
import 'package:flutter_lina/call/reminder_system.dart';
import 'package:flutter_lina/call/ringer.dart';
import 'package:flutter_lina/call/reminder_settings_store.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/models/user_plan_schedule.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_lina/pages/call/reminder_host.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeSchedule extends ScheduleApi {
  FakeSchedule(this.rows) : super(LiNaApiClient(baseUrl: 'http://localhost'));
  List<UserPlanSchedule> rows;
  int calls = 0;
  @override
  Future<List<UserPlanSchedule>> listMine({
    DateTime? beginDate,
    DateTime? endDate,
    String? status,
  }) async {
    calls++;
    return rows;
  }
}

class RecordingBackend implements ReminderBackend {
  final log = <String>[];
  @override
  Future<bool> isPermitted() async => true;
  @override
  Future<void> schedule(PlannedReminder r) async => log.add('schedule ${r.id}');
  @override
  Future<void> cancel(String id) async => log.add('cancel $id');
  @override
  Future<void> cancelAll() async => log.add('cancelAll');
}

class FakeSystem implements ReminderSystem {
  FakeSystem(this.backend);
  @override
  final ReminderBackend backend;
  final controller = StreamController<TappedReminder>.broadcast();
  TappedReminder? coldStart;
  @override
  Stream<TappedReminder> get taps => controller.stream;
  @override
  Future<TappedReminder?> launchTap() async => coldStart;
  @override
  Future<bool> requestPermission() async => true;
  @override
  Future<bool> isPermitted() async => true;
  @override
  Future<void> openSystemSettings() async {}
}

class FakeRinger implements Ringer {
  final log = <String>[];
  @override
  Future<void> start() async => log.add('start');
  @override
  Future<void> stop() async => log.add('stop');
  @override
  Future<void> startRingback() async {}
  @override
  Future<void> stopRingback() async {}
  @override
  Future<void> hangUp() async {}
  @override
  Future<bool> setSpeaker(bool on) async => true;
}

void main() {
  late MemoryKeyValueStore kv;
  late ChatInbox inbox;
  late FakeSchedule api;
  late RecordingBackend backend;
  late DateTime clock;
  late FakeRinger ringer;

  Future<void> open(
    WidgetTester t, {
    List<CallMode>? opened,
    ReminderSettings? settings = const ReminderSettings(),
    ReminderSettingsStore? settingsStore,
    ReminderSystem? system,
    DateTime Function()? now,
    List<VoidCallback>? missedHooks,
  }) async {
    ringer = FakeRinger();
    t.view.physicalSize = const Size(900, 2000);
    t.view.devicePixelRatio = 2.0;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    await t.pumpWidget(
      MaterialApp(
        home: ReminderHost(
          userId: 'u1',
          settings: settings,
          settingsStore: settingsStore,
          inbox: inbox,
          system: system,
          now: now,
          ringer: ringer,
          scheduleApi: system != null ? api : null,
          scheduler: system != null
              ? null
              : ReminderScheduler(backend: backend, api: api),
          callBuilderWithMissed: missedHooks == null
              ? null
              : (ctx, mode, time, onMissed) {
                  missedHooks.add(onMissed);
                  return Scaffold(body: Text('通话页 $time'));
                },
          callBuilder: (ctx, mode, time) {
            opened?.add(mode);
            return Scaffold(body: Text('通话页 $time'));
          },
          child: const Scaffold(body: Text('主页')),
        ),
      ),
    );
    await t.pump();
    await t.pump();
  }

  setUp(() {
    // 宿主默认的设置存储走本机 SharedPreferences；测试里换成内存版。
    SharedPreferences.setMockInitialValues({});
    ReminderSettingsStore.resetShared();
    kv = MemoryKeyValueStore();
    inbox = ChatInbox(store: kv, userId: 'u1');
    backend = RecordingBackend();
    clock = DateTime.now();
    final training = clock.add(const Duration(minutes: 31));
    api = FakeSchedule([
      UserPlanSchedule(
        id: 1,
        planTemplateId: 7,
        scheduledDate: DateTime(
          training.year,
          training.month,
          training.day,
          training.hour,
          training.minute,
        ),
      ),
    ]);
  });

  testWidgets('shows the app and plans the reminder at start', (t) async {
    await open(t);
    expect(find.text('主页'), findsOneWidget);
    expect(backend.log, ['schedule remind-1']);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('退出登录会取消已排的提醒，宿主销毁后不再响应', (t) async {
    dotenv.loadFromString(envString: 'LINA_API_BASE_URL=http://localhost');
    await open(t);
    expect(backend.log, ['schedule remind-1']);
    await t.runAsync(() => AppSession().clearLocalSession());
    expect(backend.log, [
      'schedule remind-1',
      'cancel remind-1',
      'cancelAll',
    ], reason: '还要整体清一遍，上一个进程排的通知调度器不认识');
    await t.pumpWidget(const SizedBox());
    expect(AppSession.onClearSession, isEmpty, reason: '销毁时要注销钩子');
  });

  testWidgets('a silent timeout in the call records one missed call, once', (
    t,
  ) async {
    final hooks = <VoidCallback>[];
    // 走点通知的路径弹出来电界面，再接听。
    final system = FakeSystem(backend);
    await open(t, system: system, missedHooks: hooks);
    final fire = DateTime.now();
    system.controller.add(
      TappedReminder(
        id: 'remind-1',
        fireAt: fire,
        trainingAt: fire.add(const Duration(minutes: 29)),
      ),
    );
    await t.pump();
    await t.pump();
    await t.tap(find.byKey(const ValueKey('incoming-answer')));
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expect(hooks, hasLength(1));
    hooks.single();
    hooks.single();
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    expect(
      (await inbox.all()).where((n) => n.kind == InboxNotice.missedCall),
      hasLength(1),
    );
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('does nothing visible until the time comes', (t) async {
    await open(t);
    expect(find.byKey(const ValueKey('incoming-text')), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('with reminders switched off nothing is planned', (t) async {
    await open(t, settings: const ReminderSettings(enabled: false));
    expect(backend.log, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a server error at start leaves the app usable', (t) async {
    api = _ThrowingSchedule();
    await open(t);
    expect(find.text('主页'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('coming back to the foreground replans', (t) async {
    await open(t);
    final before = api.calls;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    await t.pump();
    expect(api.calls, greaterThan(before));
    await t.pumpWidget(const SizedBox());
  });

  /// 让提醒“现在就该响”：训练在 30 分钟后零 1 秒，fireAt 就是现在附近。
  void ringsAlmostNow() {
    final training = clock.add(const Duration(minutes: 30, milliseconds: 300));
    api.rows = [
      UserPlanSchedule(id: 1, planTemplateId: 7, scheduledDate: training),
    ];
  }

  /// 观察者用的是 Dart 计时器，在 widget 测试里要靠 pump 推进假时间才会触发。
  Future<void> waitForRing(WidgetTester t) async {
    for (var i = 0; i < 40; i++) {
      await t.pump(const Duration(milliseconds: 100));
      if (find.byKey(const ValueKey('incoming-text')).evaluate().isNotEmpty) {
        return;
      }
    }
  }

  testWidgets('at the time it rings, and answering opens the reminder call', (
    t,
  ) async {
    final modes = <CallMode>[];
    ringsAlmostNow();
    // 训练时间需要有“具体时间”，用整分钟的时间点。
    final tr = DateTime.now().add(const Duration(milliseconds: 1500));
    api.rows = [UserPlanSchedule(id: 1, planTemplateId: 7, scheduledDate: tr)];
    await open(
      t,
      opened: modes,
      settings: const ReminderSettings(leadTime: Duration(seconds: 1)),
    );
    await waitForRing(t);
    expect(find.byKey(const ValueKey('incoming-text')), findsOneWidget);
    expect(find.textContaining('训练提醒来电'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('incoming-answer')));
    await t.pumpAndSettle();
    expect(modes, [CallMode.reminder]);
    expect(find.textContaining('通话页'), findsOneWidget);
    expect(await inbox.all(), isEmpty, reason: '接了就不是未接');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('declining leaves a missed-call note and does not call back', (
    t,
  ) async {
    final training = DateTime.now().add(const Duration(milliseconds: 1500));
    api.rows = [
      UserPlanSchedule(id: 1, planTemplateId: 7, scheduledDate: training),
    ];
    final modes = <CallMode>[];
    await open(
      t,
      opened: modes,
      settings: const ReminderSettings(leadTime: Duration(seconds: 1)),
    );
    await waitForRing(t);
    await t.tap(find.byKey(const ValueKey('incoming-decline')));
    await t.pumpAndSettle();
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    expect(modes, isEmpty);
    final notes = await inbox.all();
    expect(notes.single.kind, InboxNotice.missedCall);
    expect(find.byKey(const ValueKey('incoming-text')), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  group('follows what the user saved', () {
    late ReminderSettingsStore settingsStore;
    setUp(() => settingsStore = ReminderSettingsStore(store: kv, userId: 'u1'));

    testWidgets('a saved "off" is respected at start', (t) async {
      await settingsStore.save(const ReminderSettings(enabled: false));
      await open(t, settings: null, settingsStore: settingsStore);
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump();
      expect(backend.log, isEmpty);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('with nothing saved the defaults apply', (t) async {
      await open(t, settings: null, settingsStore: settingsStore);
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump();
      expect(backend.log, ['schedule remind-1']);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('switching off in settings cancels the planned call at once', (
      t,
    ) async {
      await open(t, settings: null, settingsStore: settingsStore);
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump();
      expect(backend.log, ['schedule remind-1']);
      backend.log.clear();
      await t.runAsync(
        () => settingsStore.save(const ReminderSettings(enabled: false)),
      );
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump();
      expect(backend.log, ['cancel remind-1']);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('changing the lead time moves the planned call', (t) async {
      await open(t, settings: null, settingsStore: settingsStore);
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump();
      backend.log.clear();
      await t.runAsync(
        () => settingsStore.save(
          const ReminderSettings(leadTime: Duration(minutes: 10)),
        ),
      );
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump();
      expect(backend.log, ['cancel remind-1', 'schedule remind-1']);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('switching back on plans it again', (t) async {
      await settingsStore.save(const ReminderSettings(enabled: false));
      await open(t, settings: null, settingsStore: settingsStore);
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump();
      expect(backend.log, isEmpty);
      await t.runAsync(() => settingsStore.save(const ReminderSettings()));
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump();
      expect(backend.log, ['schedule remind-1']);
      await t.pumpWidget(const SizedBox());
    });
  });

  group('tapping the system call notification', () {
    late FakeSystem system;
    setUp(() => system = FakeSystem(backend));

    TappedReminder tapFor(DateTime now, {required Duration trainingIn}) =>
        TappedReminder(
          id: 'remind-1',
          fireAt: now.subtract(const Duration(seconds: 20)),
          trainingAt: now.add(trainingIn),
        );

    /// 来电界面有循环动画，pumpAndSettle 等不到“静止”，按帧推进。
    Future<void> frames(WidgetTester t, [int n = 10]) async {
      for (var i = 0; i < n; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('in time: shows the incoming screen, answering connects', (
      t,
    ) async {
      final modes = <CallMode>[];
      await open(t, opened: modes, system: system);
      system.controller.add(
        tapFor(DateTime.now(), trainingIn: const Duration(minutes: 29)),
      );
      await frames(t);
      expect(find.byKey(const ValueKey('incoming-answer')), findsOneWidget);
      expect(find.byKey(const ValueKey('incoming-decline')), findsOneWidget);
      expect(modes, isEmpty, reason: '点通知不等于接听');
      expect(ringer.log.last, 'start', reason: '接听前接着响铃');
      await t.tap(find.byKey(const ValueKey('incoming-answer')));
      await frames(t);
      expect(modes, [CallMode.reminder]);
      expect(ringer.log.last, 'stop');
      expect(await inbox.all(), isEmpty);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('in time: hanging up on the incoming screen is a missed call', (
      t,
    ) async {
      final modes = <CallMode>[];
      await open(t, opened: modes, system: system);
      system.controller.add(
        tapFor(DateTime.now(), trainingIn: const Duration(minutes: 29)),
      );
      await frames(t);
      await t.tap(find.byKey(const ValueKey('incoming-decline')));
      await frames(t);
      expect(modes, isEmpty);
      expect(find.text('主页'), findsOneWidget);
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      expect((await inbox.all()).single.kind, InboxNotice.missedCall);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('in time: nobody answering for 30 seconds is a missed call', (
      t,
    ) async {
      // 只测点通知这一路：排期挪到 3 小时后，免得假时间走 31 秒时
      // 碰上前台到点响铃（那是另一条路，有自己的测试）。
      api.rows = [
        UserPlanSchedule(
          id: 1,
          planTemplateId: 7,
          scheduledDate: clock.add(const Duration(hours: 3)),
        ),
      ];
      await open(t, system: system);
      system.controller.add(
        tapFor(DateTime.now(), trainingIn: const Duration(minutes: 29)),
      );
      await frames(t);
      await t.pump(const Duration(seconds: 31));
      await frames(t);
      expect(find.byKey(const ValueKey('incoming-answer')), findsNothing);
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      expect((await inbox.all()).single.kind, InboxNotice.missedCall);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('too late: a missed-call note, no call', (t) async {
      final modes = <CallMode>[];
      await open(t, opened: modes, system: system);
      system.controller.add(
        tapFor(DateTime.now(), trainingIn: const Duration(minutes: -30)),
      );
      await t.pump();
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      expect(modes, isEmpty);
      expect((await inbox.all()).single.kind, InboxNotice.missedCall);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('cold start from the notification shows the incoming screen', (
      t,
    ) async {
      final modes = <CallMode>[];
      system.coldStart = tapFor(
        DateTime.now(),
        trainingIn: const Duration(minutes: 29),
      );
      await open(t, opened: modes, system: system);
      await frames(t);
      expect(find.byKey(const ValueKey('incoming-answer')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('incoming-answer')));
      await frames(t);
      expect(modes, [CallMode.reminder]);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('a second tap does not stack another incoming screen or call', (
      t,
    ) async {
      final modes = <CallMode>[];
      await open(t, opened: modes, system: system);
      final tap = tapFor(
        DateTime.now(),
        trainingIn: const Duration(minutes: 29),
      );
      system.controller.add(tap);
      await frames(t);
      system.controller.add(tap);
      await frames(t);
      expect(find.byKey(const ValueKey('incoming-answer')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('incoming-answer')));
      await frames(t);
      system.controller.add(tap);
      await frames(t);
      expect(modes, [CallMode.reminder]);
      expect(find.byKey(const ValueKey('incoming-answer')), findsNothing);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('the host schedules through the system backend', (t) async {
      await open(t, system: system);
      expect(backend.log, ['schedule remind-1']);
      await t.pumpWidget(const SizedBox());
    });
  });

  group('ringing', () {
    Future<void> ringNow(
      WidgetTester t, {
      List<CallMode>? opened,
      ReminderSystem? system,
    }) async {
      final training = DateTime.now().add(const Duration(milliseconds: 1500));
      api.rows = [
        UserPlanSchedule(id: 1, planTemplateId: 7, scheduledDate: training),
      ];
      await open(
        t,
        opened: opened,
        system: system,
        settings: const ReminderSettings(leadTime: Duration(seconds: 1)),
      );
      await waitForRing(t);
      expect(find.byKey(const ValueKey('incoming-text')), findsOneWidget);
    }

    testWidgets('the in-app incoming call rings with the phone ringtone', (
      t,
    ) async {
      await ringNow(t);
      expect(ringer.log, ['start']);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('answering stops the ring', (t) async {
      await ringNow(t);
      await t.tap(find.byKey(const ValueKey('incoming-answer')));
      await t.pumpAndSettle();
      expect(ringer.log.last, 'stop');
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('declining stops the ring and only closes the dialog', (
      t,
    ) async {
      await ringNow(t);
      await t.tap(find.byKey(const ValueKey('incoming-decline')));
      await t.pumpAndSettle();
      expect(ringer.log.last, 'stop');
      expect(find.text('主页'), findsOneWidget, reason: '拒接只关弹窗，不能把主页也关掉');
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      expect((await inbox.all()).single.kind, InboxNotice.missedCall);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets(
      'nobody answering for 30 seconds stops the ring and closes the dialog',
      (t) async {
        await ringNow(t);
        await t.pump(const Duration(seconds: 31));
        await t.pumpAndSettle();
        expect(find.byKey(const ValueKey('incoming-text')), findsNothing);
        expect(find.text('主页'), findsOneWidget);
        expect(ringer.log.last, 'stop');
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        expect((await inbox.all()).single.kind, InboxNotice.missedCall);
        await t.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'tapping the notification while it rings in the app, then answering, is not a missed call',
      (t) async {
        final system = FakeSystem(backend);
        final modes = <CallMode>[];
        await ringNow(t, opened: modes, system: system);
        system.controller.add(
          TappedReminder(
            id: 'remind-1',
            fireAt: DateTime.now(),
            trainingAt: DateTime.now().add(const Duration(seconds: 1)),
          ),
        );
        await t.pump(const Duration(milliseconds: 300));
        // 应用内来电已经在响：点通知只是看到了，不再弹第二个来电界面。
        expect(find.byKey(const ValueKey('incoming-answer')), findsOneWidget);
        expect(modes, isEmpty);
        await t.tap(find.byKey(const ValueKey('incoming-answer')));
        for (var i = 0; i < 10; i++) {
          await t.pump(const Duration(milliseconds: 100));
        }
        expect(modes, [CallMode.reminder]);
        expect(ringer.log.last, 'stop');
        // 原来这里 30 秒后会被当成没接，记一条“未接来电”（真机出现过）。
        await t.pump(const Duration(seconds: 31));
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        expect(await inbox.all(), isEmpty);
        await t.pumpWidget(const SizedBox());
      },
    );
  });

  testWidgets('a schedule change made elsewhere replans the call at once', (
    t,
  ) async {
    await open(t);
    final before = api.calls;
    ScheduleChanges.notify();
    await t.pump();
    await t.pump();
    expect(api.calls, greaterThan(before), reason: '对话里改了时间，不用等 App 回到前台');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a postponed training moves the planned call after a refresh', (
    t,
  ) async {
    await open(t);
    backend.log.clear();
    final later = clock.add(const Duration(hours: 3));
    api.rows = [
      UserPlanSchedule(
        id: 1,
        planTemplateId: 7,
        scheduledDate: DateTime(
          later.year,
          later.month,
          later.day,
          later.hour,
          later.minute,
        ),
      ),
    ];
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    await t.pump();
    expect(backend.log, ['cancel remind-1', 'schedule remind-1']);
    await t.pumpWidget(const SizedBox());
  });
}

class _ThrowingSchedule extends FakeSchedule {
  _ThrowingSchedule() : super(const []);
  @override
  Future<List<UserPlanSchedule>> listMine({
    DateTime? beginDate,
    DateTime? endDate,
    String? status,
  }) async => throw StateError('network');
}
