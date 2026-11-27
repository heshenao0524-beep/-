import 'package:flutter_lina/api/business/preferred_time_api.dart';
import 'package:flutter_lina/api/business/schedule_api.dart';
import 'package:flutter_lina/call/call_models.dart';
import 'package:flutter_lina/call/plan_editor.dart';
import 'package:flutter_lina/models/user_plan_schedule.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeSchedule extends ScheduleApi {
  FakeSchedule(this.rows) : super(LiNaApiClient(baseUrl: 'http://localhost'));

  List<UserPlanSchedule> rows;
  final updated = <UserPlanSchedule>[];
  bool failUpdate = false;

  @override
  Future<List<UserPlanSchedule>> listMine({
    DateTime? beginDate,
    DateTime? endDate,
    String? status,
  }) async => rows;

  @override
  Future<void> updateSchedule(UserPlanSchedule schedule) async {
    if (failUpdate) throw StateError('network');
    updated.add(schedule);
  }
}

class FakePreferredTime extends PreferredTimeApi {
  FakePreferredTime()
    : super(LiNaApiClient(baseUrl: 'http://localhost'), enabled: true);
  final saved = <String>[];
  @override
  Future<void> update({
    required int hour,
    required int minute,
  }) async => saved.add(
    '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}',
  );
}

final now = DateTime(2026, 11, 26, 15, 0);

UserPlanSchedule sched(
  int id,
  DateTime at, {
  String status = 'planned',
  int plan = 7,
}) => UserPlanSchedule(
  id: id,
  planTemplateId: plan,
  scheduledDate: at,
  status: status,
);

PlanEditor editor(FakeSchedule api) => PlanEditor(api: api, now: () => now);

void main() {
  group('planning a postponement', () {
    test('moves today\'s training to a later time today', () async {
      final api = FakeSchedule([sched(1, DateTime(2026, 11, 26, 19))]);
      final r = await editor(
        api,
      ).planPostpone(to: DateTime(2026, 11, 26, 20, 30));
      expect(r.error, isNull);
      expect(r.change!.summary, '今天的训练：19:00 → 20:30');
      expect(r.change!.scheduleId, 1);
      expect(api.updated, isEmpty, reason: '只是计划，挂断前不写');
    });

    test('moving to another day says which day', () async {
      final api = FakeSchedule([sched(1, DateTime(2026, 11, 26, 19))]);
      final r = await editor(api).planPostpone(to: DateTime(2026, 11, 27, 19));
      expect(r.change!.summary, '今天的训练：19:00 → 19:00（明天）');
    });

    test('a training with no time set is described as such', () async {
      final api = FakeSchedule([sched(1, DateTime(2026, 11, 26))]);
      final r = await editor(api).planPostpone(to: DateTime(2026, 11, 26, 20));
      expect(r.change!.summary, contains('未设时间'));
    });

    test('can target another day', () async {
      final api = FakeSchedule([sched(2, DateTime(2026, 11, 28, 18))]);
      final r = await editor(api).planPostpone(
        to: DateTime(2026, 11, 28, 20),
        onDate: DateTime(2026, 11, 28),
      );
      expect(r.change!.summary, startsWith('后天的训练'));
    });

    test('a date further away is written as month and day', () async {
      final api = FakeSchedule([sched(2, DateTime(2026, 12, 3, 18))]);
      final r = await editor(api).planPostpone(
        to: DateTime(2026, 12, 3, 20),
        onDate: DateTime(2026, 12, 3),
      );
      expect(r.change!.summary, startsWith('12月3日的训练'));
    });

    test('refuses a time that has already passed', () async {
      final api = FakeSchedule([sched(1, DateTime(2026, 11, 26, 19))]);
      final r = await editor(api).planPostpone(to: DateTime(2026, 11, 26, 14));
      expect(r.change, isNull);
      expect(r.error, '新的时间已经过去了');
    });

    test('refuses when there is nothing to move that day', () async {
      final api = FakeSchedule([sched(1, DateTime(2026, 11, 28, 19))]);
      final r = await editor(api).planPostpone(to: DateTime(2026, 11, 26, 20));
      expect(r.error, contains('没有待训练的安排'));
    });

    test('does not touch a training that is already done', () async {
      final api = FakeSchedule([
        sched(1, DateTime(2026, 11, 26, 8), status: 'done'),
      ]);
      final r = await editor(api).planPostpone(to: DateTime(2026, 11, 26, 20));
      expect(r.change, isNull);
    });

    test('does not guess when there are several trainings that day', () async {
      final api = FakeSchedule([
        sched(1, DateTime(2026, 11, 26, 18)),
        sched(2, DateTime(2026, 11, 26, 19)),
      ]);
      final r = await editor(api).planPostpone(to: DateTime(2026, 11, 26, 21));
      expect(r.change, isNull);
      expect(r.error, contains('多个训练安排'));
    });

    test('refuses a time that clashes with another schedule', () async {
      final api = FakeSchedule([
        sched(1, DateTime(2026, 11, 26, 19)),
        sched(2, DateTime(2026, 11, 27, 20), plan: 8),
      ]);
      final r = await editor(api).planPostpone(to: DateTime(2026, 11, 27, 20));
      expect(r.error, '那个时间已经有一个训练安排了');
    });

    test('refuses a move to the same time', () async {
      final api = FakeSchedule([sched(1, DateTime(2026, 11, 26, 19))]);
      final r = await editor(api).planPostpone(to: DateTime(2026, 11, 26, 19));
      expect(r.error, '新的时间和原来一样');
    });

    test('refuses a schedule that is missing its ids', () async {
      final api = FakeSchedule([
        UserPlanSchedule(scheduledDate: DateTime(2026, 11, 26, 19)),
      ]);
      final r = await editor(api).planPostpone(to: DateTime(2026, 11, 26, 20));
      expect(r.change, isNull);
    });
  });

  group('applying a change', () {
    PendingChange change() => PendingChange(
      kind: 'postpone',
      scheduleId: 1,
      from: DateTime(2026, 11, 26, 19),
      to: DateTime(2026, 11, 26, 20, 30),
      summary: 'x',
      detail: const {'planTemplateId': 7, 'status': 'planned'},
    );

    test('writes the new time with the right ids', () async {
      final api = FakeSchedule([]);
      final r = await editor(api).apply(change());
      expect(r.ok, isTrue);
      final u = api.updated.single;
      expect(u.id, 1);
      expect(u.planTemplateId, 7);
      expect(u.scheduledDate, DateTime(2026, 11, 26, 20, 30));
      expect(u.status, 'planned');
    });

    test('a backend failure is reported, not thrown', () async {
      final api = FakeSchedule([])..failUpdate = true;
      final r = await editor(api).apply(change());
      expect(r.ok, isFalse);
      expect(r.reason, contains('计划页'));
    });

    test('an unsupported kind is refused', () async {
      final r = await editor(
        FakeSchedule([]),
      ).apply(const PendingChange(kind: 'replace_exercise', summary: 'x'));
      expect(r.ok, isFalse);
      expect(r.reason, '这种改法我还做不了');
    });

    test('incomplete information is refused', () async {
      final api = FakeSchedule([]);
      final r = await editor(
        api,
      ).apply(const PendingChange(kind: 'postpone', summary: 'x'));
      expect(r.ok, isFalse);
      expect(api.updated, isEmpty);
    });
  });

  group('changing the time from now on', () {
    // 现在 11/26 15:00；排期每天 19:30。
    List<UserPlanSchedule> week() => [
      sched(1, DateTime(2026, 11, 26, 19, 30)),
      sched(2, DateTime(2026, 11, 27, 19, 30)),
      sched(3, DateTime(2026, 11, 28, 19, 30), status: 'done'),
      sched(4, DateTime(2026, 11, 29, 19, 30)),
    ];

    test(
      'every later unfinished training moves to the new time, same day',
      () async {
        final api = FakeSchedule(week());
        final pref = FakePreferredTime();
        final e = PlanEditor(api: api, preferredTime: pref, now: () => now);
        final c = (await e.planLongTerm(hour: 20, minute: 0)).change!;
        expect(api.updated, isEmpty, reason: '确认前不写');
        final r = await e.apply(c);
        expect(r.ok, isTrue);
        expect(
          {for (final u in api.updated) u.id: u.scheduledDate},
          {
            1: DateTime(2026, 11, 26, 20),
            2: DateTime(2026, 11, 27, 20),
            4: DateTime(2026, 11, 29, 20),
          },
          reason: '已经练过的那天不动',
        );
        expect(pref.saved, ['20:00']);
        expect(c.summary, contains('以后每天的训练改到 20:00'));
      },
    );

    test('today stays put if the new time has already passed', () async {
      final api = FakeSchedule(week());
      final e = PlanEditor(
        api: api,
        preferredTime: FakePreferredTime(),
        now: () => now,
      );
      final c = (await e.planLongTerm(hour: 9, minute: 0)).change!;
      await e.apply(c);
      expect(
        api.updated.map((u) => u.id),
        isNot(contains(1)),
        reason: '不把今天挪到过去',
      );
      expect(api.updated.map((u) => u.id), containsAll([2, 4]));
    });

    test(
      'until the backend has the endpoint, schedules still move and it says so',
      () async {
        final api = FakeSchedule(week());
        final e = PlanEditor(
          api: api,
          preferredTime: PreferredTimeApi(
            LiNaApiClient(baseUrl: 'http://localhost'),
          ),
          now: () => now,
        );
        final r = await e.apply(
          (await e.planLongTerm(hour: 20, minute: 0)).change!,
        );
        expect(r.ok, isTrue);
        expect(api.updated, hasLength(3));
        expect(r.reason, contains('偏好时间暂时改不了'));
      },
    );

    test('a schedule failing to save is reported', () async {
      final api = FakeSchedule(week())..failUpdate = true;
      final e = PlanEditor(
        api: api,
        preferredTime: FakePreferredTime(),
        now: () => now,
      );
      final r = await e.apply(
        (await e.planLongTerm(hour: 20, minute: 0)).change!,
      );
      expect(r.ok, isFalse);
      expect(r.reason, contains('没改成'));
    });

    test('nonsense times are refused', () async {
      final e = editor(FakeSchedule(week()));
      expect((await e.planLongTerm(hour: 25, minute: 0)).error, isNotNull);
      expect((await e.planLongTerm(hour: 8, minute: 60)).error, isNotNull);
    });
  });

  test('only time changes are supported, and it says so', () {
    // 换动作、改组数、设休息日后端没有接口。
    expect(PlanEditor.supportedKinds, {'postpone', 'preferred_time'});
  });
}
