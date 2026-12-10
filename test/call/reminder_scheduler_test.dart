import 'package:fake_async/fake_async.dart';
import 'package:flutter_lina/api/business/schedule_api.dart';
import 'package:flutter_lina/call/incoming_call_watcher.dart';
import 'package:flutter_lina/call/reminder_planner.dart';
import 'package:flutter_lina/call/reminder_scheduler.dart';
import 'package:flutter_lina/models/user_plan_schedule.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeSchedule extends ScheduleApi {
  FakeSchedule(this.rows) : super(LiNaApiClient(baseUrl: 'http://localhost'));
  List<UserPlanSchedule> rows;
  bool fail = false;
  @override
  Future<List<UserPlanSchedule>> listMine({
    DateTime? beginDate,
    DateTime? endDate,
    String? status,
  }) async {
    if (fail) throw StateError('network');
    return rows;
  }
}

class RecordingBackend implements ReminderBackend {
  final log = <String>[];
  @override
  Future<bool> isPermitted() async => true;
  @override
  Future<void> schedule(PlannedReminder r) async =>
      log.add('schedule ${r.id}@${r.fireAt.hour}:${r.fireAt.minute}');
  @override
  Future<void> cancel(String id) async => log.add('cancel $id');
  @override
  Future<void> cancelAll() async => log.add('cancelAll');
}

final now = DateTime(2026, 11, 26, 10, 0);

UserPlanSchedule sched(int id, DateTime at, {String status = 'planned'}) =>
    UserPlanSchedule(
      id: id,
      planTemplateId: 7,
      scheduledDate: at,
      status: status,
    );

PlannedReminder reminder(int id, DateTime fire) => PlannedReminder(
  id: 'remind-$id',
  fireAt: fire,
  trainingAt: fire.add(const Duration(minutes: 30)),
  scheduleId: id,
);

void main() {
  group('scheduler keeps the system in step with the plan', () {
    late FakeSchedule api;
    late RecordingBackend backend;
    late ReminderScheduler scheduler;

    setUp(() {
      api = FakeSchedule([sched(1, DateTime(2026, 11, 26, 19))]);
      backend = RecordingBackend();
      scheduler = ReminderScheduler(backend: backend, api: api, now: () => now);
    });

    test('plans a call for a new training', () async {
      final r = await scheduler.reconcile(const ReminderSettings());
      expect(r.ok, isTrue);
      expect(r.scheduled, 1);
      expect(backend.log, ['schedule remind-1@18:30']);
    });

    test('running again with nothing changed does nothing', () async {
      await scheduler.reconcile(const ReminderSettings());
      backend.log.clear();
      final r = await scheduler.reconcile(const ReminderSettings());
      expect(backend.log, isEmpty);
      expect(r.scheduled, 0);
      expect(r.cancelled, 0);
    });

    test('a postponed training moves its call', () async {
      await scheduler.reconcile(const ReminderSettings());
      backend.log.clear();
      api.rows = [sched(1, DateTime(2026, 11, 26, 20, 30))];
      final r = await scheduler.reconcile(const ReminderSettings());
      expect(backend.log, ['schedule remind-1@20:0']); // same OS id replaces the original alarm
      expect(r.cancelled, 0);
      expect(r.scheduled, 1);
    });

    test('a finished training cancels its call', () async {
      await scheduler.reconcile(const ReminderSettings());
      backend.log.clear();
      api.rows = [sched(1, DateTime(2026, 11, 26, 19), status: 'done')];
      await scheduler.reconcile(const ReminderSettings());
      expect(backend.log, ['cancel remind-1']);
    });

    test('switching reminders off cancels them all', () async {
      await scheduler.reconcile(const ReminderSettings());
      backend.log.clear();
      await scheduler.reconcile(const ReminderSettings(enabled: false));
      expect(backend.log, ['cancel remind-1']);
      expect(scheduler.current, isEmpty);
    });

    test(
      'a failing server leaves the earlier plan alone and never throws',
      () async {
        await scheduler.reconcile(const ReminderSettings());
        backend.log.clear();
        api.fail = true;
        final r = await scheduler.reconcile(const ReminderSettings());
        expect(r.ok, isFalse);
        expect(backend.log, isEmpty, reason: '拿不到排期时不能乱取消');
        expect(scheduler.current, hasLength(1));
      },
    );

    test('cancelAll clears everything, for logging out', () async {
      await scheduler.reconcile(const ReminderSettings());
      backend.log.clear();
      await scheduler.cancelAll();
      expect(backend.log, [
        'cancel remind-1',
        'cancelAll',
      ], reason: '还要让后端整体清一遍，包括上个进程排的');
      expect(scheduler.current, isEmpty);
    });

    test(
      'the default backend does nothing and says it is not permitted',
      () async {
        final b = NoopReminderBackend();
        expect(await b.isPermitted(), isFalse);
        await b.schedule(reminder(1, now));
        await b.cancel('x');
        await b.cancelAll();
      },
    );
  });

  group('in-app incoming call', () {
    late List<String> incoming;
    late List<String> missed;
    DateTime clock = now;

    IncomingCallWatcher watcher() => IncomingCallWatcher(
      onIncoming: (r) => incoming.add(r.id),
      onMissed: (r) => missed.add(r.id),
      now: () => clock,
    );

    setUp(() {
      incoming = [];
      missed = [];
      clock = now;
    });

    test('rings at the planned time and not before', () {
      fakeAsync((a) {
        clock = now;
        final w = watcher()
          ..update([reminder(1, now.add(const Duration(minutes: 5)))]);
        a.elapse(const Duration(minutes: 4, seconds: 59));
        expect(incoming, isEmpty);
        clock = now.add(const Duration(minutes: 5));
        a.elapse(const Duration(seconds: 2));
        expect(incoming, ['remind-1']);
        w.dispose();
      });
    });

    test('answering stops the ringing without a missed call', () {
      fakeAsync((a) {
        final w = watcher()..update([reminder(1, now)]);
        a.elapse(const Duration(seconds: 1));
        w.answered();
        a.elapse(const Duration(minutes: 5));
        expect(missed, isEmpty);
        expect(w.ringing, isNull);
        w.dispose();
      });
    });

    test('nobody answering for 30 seconds is a missed call', () {
      fakeAsync((a) {
        final w = watcher()..update([reminder(1, now)]);
        a.elapse(const Duration(seconds: 1));
        expect(w.ringing, isNotNull);
        a.elapse(const Duration(seconds: 31));
        expect(missed, ['remind-1']);
        expect(w.ringing, isNull);
        w.dispose();
      });
    });

    test('declining is a missed call and is not redialled', () {
      fakeAsync((a) {
        final w = watcher()..update([reminder(1, now)]);
        a.elapse(const Duration(seconds: 1));
        w.declined();
        expect(missed, ['remind-1']);
        a.elapse(const Duration(minutes: 10));
        expect(incoming, ['remind-1'], reason: '只响一次，不重拨');
        w.dispose();
      });
    });

    test('updating the plan does not make the same call ring again', () {
      fakeAsync((a) {
        final w = watcher()..update([reminder(1, now)]);
        a.elapse(const Duration(seconds: 1));
        w.answered();
        w.update([reminder(1, now)]);
        a.elapse(const Duration(minutes: 5));
        expect(incoming, hasLength(1));
        w.dispose();
      });
    });

    test(
      'if the app comes back long after the time, it is a missed call, not a late ring',
      () {
        fakeAsync((a) {
          clock = now.add(const Duration(minutes: 20));
          final w = watcher()..update([reminder(1, now)]);
          a.elapse(const Duration(seconds: 1));
          expect(incoming, isEmpty);
          expect(missed, ['remind-1']);
          w.dispose();
        });
      },
    );

    test('a call that is only a little late still rings', () {
      fakeAsync((a) {
        clock = now.add(const Duration(seconds: 40));
        final w = watcher()..update([reminder(1, now)]);
        a.elapse(const Duration(seconds: 1));
        expect(incoming, ['remind-1']);
        w.dispose();
      });
    });

    test('two calls ring one after the other, not on top of each other', () {
      fakeAsync((a) {
        final w = watcher()
          ..update([
            reminder(1, now),
            reminder(2, now.add(const Duration(seconds: 5))),
          ]);
        a.elapse(const Duration(seconds: 1));
        expect(incoming, ['remind-1']);
        clock = now.add(const Duration(seconds: 10));
        a.elapse(const Duration(seconds: 10));
        expect(incoming, ['remind-1'], reason: '第一个还在响，不能同时响第二个');
        w.answered();
        a.elapse(const Duration(seconds: 1));
        expect(incoming, ['remind-1', 'remind-2']);
        w.dispose();
      });
    });

    test('an empty plan rings nothing', () {
      fakeAsync((a) {
        final w = watcher()..update(const []);
        a.elapse(const Duration(hours: 5));
        expect(incoming, isEmpty);
        w.dispose();
      });
    });
  });
}
