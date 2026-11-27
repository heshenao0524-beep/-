import 'package:flutter_lina/call/reminder_planner.dart';
import 'package:flutter_lina/models/user_plan_schedule.dart';
import 'package:flutter_test/flutter_test.dart';

final now = DateTime(2026, 11, 26, 10, 0);

UserPlanSchedule sched(int id, DateTime at, {String status = 'planned'}) =>
    UserPlanSchedule(
      id: id,
      planTemplateId: 7,
      scheduledDate: at,
      status: status,
    );

List<PlannedReminder> plan(
  List<UserPlanSchedule> s, {
  ReminderSettings settings = const ReminderSettings(),
  DateTime? at,
}) => const ReminderPlanner().plan(
  schedules: s,
  settings: settings,
  now: at ?? now,
);

void main() {
  group('timing', () {
    test('calls 30 minutes before the training', () {
      final r = plan([sched(1, DateTime(2026, 11, 26, 19, 0))]);
      expect(r.single.fireAt, DateTime(2026, 11, 26, 18, 30));
      expect(r.single.trainingAt, DateTime(2026, 11, 26, 19, 0));
    });

    test('the lead time is configurable', () {
      final r = plan([
        sched(1, DateTime(2026, 11, 26, 19, 0)),
      ], settings: const ReminderSettings(leadTime: Duration(minutes: 10)));
      expect(r.single.fireAt, DateTime(2026, 11, 26, 18, 50));
    });

    test('a call that should already have happened is not made up later', () {
      final r = plan([
        sched(1, DateTime(2026, 11, 26, 10, 20)),
      ], at: DateTime(2026, 11, 26, 10, 0));
      expect(r, isEmpty, reason: '10:20 的训练应当在 09:50 打，已经过了');
    });

    test('exactly now is treated as already past', () {
      final r = plan([sched(1, DateTime(2026, 11, 26, 10, 30))]);
      expect(r, isEmpty);
    });

    test('far-off trainings are not scheduled yet', () {
      final r = plan([sched(1, DateTime(2026, 12, 20, 19, 0))]);
      expect(r, isEmpty);
    });

    test('several days ahead are scheduled, in time order', () {
      final r = plan([
        sched(2, DateTime(2026, 11, 28, 19)),
        sched(1, DateTime(2026, 11, 27, 19)),
      ]);
      expect(r.map((e) => e.scheduleId), [1, 2]);
    });
  });

  group('which schedules get a call', () {
    test('a training with no time set gets none', () {
      expect(plan([sched(1, DateTime(2026, 11, 26))]), isEmpty);
    });

    test('done and skipped ones get none', () {
      expect(
        plan([
          sched(1, DateTime(2026, 11, 26, 19), status: 'done'),
          sched(2, DateTime(2026, 11, 27, 19), status: 'skipped'),
        ]),
        isEmpty,
      );
    });

    test(
      'once he has trained today, the other trainings that day get none',
      () {
        final r = plan([
          sched(1, DateTime(2026, 11, 26, 8), status: 'done'),
          sched(2, DateTime(2026, 11, 26, 19)),
          sched(3, DateTime(2026, 11, 27, 19)),
        ]);
        expect(r.map((e) => e.scheduleId), [3], reason: '今天已练过，不再打；明天照常');
      },
    );
  });

  group('switch and quiet hours', () {
    test('switched off: no calls at all', () {
      expect(
        plan([
          sched(1, DateTime(2026, 11, 26, 19)),
        ], settings: const ReminderSettings(enabled: false)),
        isEmpty,
      );
    });

    test('a call that falls inside quiet hours is dropped, not moved', () {
      // 训练 07:10，提前 30 分钟是 06:40，落在 22:00 到 07:00 免打扰里。
      final r = plan(
        [sched(1, DateTime(2026, 11, 27, 7, 10))],
        settings: const ReminderSettings(
          quietStartMinutes: 22 * 60,
          quietEndMinutes: 7 * 60,
        ),
      );
      expect(r, isEmpty);
    });

    test('a call just outside quiet hours is kept', () {
      final r = plan(
        [sched(1, DateTime(2026, 11, 27, 7, 40))], // 07:10 打
        settings: const ReminderSettings(
          quietStartMinutes: 22 * 60,
          quietEndMinutes: 7 * 60,
        ),
      );
      expect(r, hasLength(1));
    });

    test('quiet hours within one day work too', () {
      const s = ReminderSettings(
        quietStartMinutes: 12 * 60,
        quietEndMinutes: 14 * 60,
      );
      expect(s.isQuiet(DateTime(2026, 11, 26, 13)), isTrue);
      expect(s.isQuiet(DateTime(2026, 11, 26, 14)), isFalse, reason: '结束点不算');
      expect(s.isQuiet(DateTime(2026, 11, 26, 12)), isTrue, reason: '开始点算');
      expect(s.isQuiet(DateTime(2026, 11, 26, 11, 59)), isFalse);
    });

    test('quiet hours across midnight cover both sides', () {
      const s = ReminderSettings(
        quietStartMinutes: 22 * 60,
        quietEndMinutes: 7 * 60,
      );
      expect(s.isQuiet(DateTime(2026, 11, 26, 23)), isTrue);
      expect(s.isQuiet(DateTime(2026, 11, 26, 3)), isTrue);
      expect(s.isQuiet(DateTime(2026, 11, 26, 12)), isFalse);
    });

    test(
      'no quiet hours means never quiet; equal start and end means none',
      () {
        expect(
          const ReminderSettings().isQuiet(DateTime(2026, 11, 26, 3)),
          isFalse,
        );
        const same = ReminderSettings(
          quietStartMinutes: 600,
          quietEndMinutes: 600,
        );
        expect(same.isQuiet(DateTime(2026, 11, 26, 10)), isFalse);
      },
    );
  });

  group('rescheduling', () {
    const planner = ReminderPlanner();

    test('the id is stable so the same schedule is the same reminder', () {
      final a = plan([sched(1, DateTime(2026, 11, 26, 19))]).single;
      final b = plan([sched(1, DateTime(2026, 11, 26, 19))]).single;
      expect(a, b);
    });

    test('postponing cancels the old call and plans the new one', () {
      final before = plan([sched(1, DateTime(2026, 11, 26, 19))]);
      final after = plan([sched(1, DateTime(2026, 11, 26, 20, 30))]);
      expect(after.single.fireAt, DateTime(2026, 11, 26, 20));
      expect(planner.toCancel(before: before, after: after), [
        'remind-1',
      ], reason: '同一个排期的旧时间要取消');
    });

    test('nothing changed means nothing to cancel', () {
      final a = plan([sched(1, DateTime(2026, 11, 26, 19))]);
      expect(planner.toCancel(before: a, after: a), isEmpty);
    });

    test('a finished or deleted schedule is cancelled', () {
      final before = plan([sched(1, DateTime(2026, 11, 26, 19))]);
      final done = plan([sched(1, DateTime(2026, 11, 26, 19), status: 'done')]);
      final gone = plan(const []);
      expect(planner.toCancel(before: before, after: done), ['remind-1']);
      expect(planner.toCancel(before: before, after: gone), ['remind-1']);
    });

    test('switching the reminders off cancels everything', () {
      final before = plan([
        sched(1, DateTime(2026, 11, 26, 19)),
        sched(2, DateTime(2026, 11, 27, 19)),
      ]);
      final after = plan([
        sched(1, DateTime(2026, 11, 26, 19)),
        sched(2, DateTime(2026, 11, 27, 19)),
      ], settings: const ReminderSettings(enabled: false));
      expect(planner.toCancel(before: before, after: after), [
        'remind-1',
        'remind-2',
      ]);
    });

    test('a schedule with no id still gets a stable id from its time', () {
      final r = plan([
        UserPlanSchedule(scheduledDate: DateTime(2026, 11, 26, 19)),
      ]).single;
      expect(r.id, startsWith('remind-'));
      expect(r.scheduleId, isNull);
    });
  });
}
