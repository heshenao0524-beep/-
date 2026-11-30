import 'package:flutter_lina/api/business/plan_template_api.dart';
import 'package:flutter_lina/api/business/schedule_api.dart';
import 'package:flutter_lina/api/v1/plan_v1_api.dart';
import 'package:flutter_lina/app/session_recovery.dart';
import 'package:flutter_lina/models/plan_template.dart';
import 'package:flutter_lina/models/user_plan_schedule.dart';
import 'package:flutter_lina/models/v1/today_plan.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

/// 契约接口还没在后端上线：真机实测返回 HTTP 404。
class NotFoundTodayPlan extends PlanV1Api {
  NotFoundTodayPlan() : super(LiNaApiClient(baseUrl: 'http://localhost'));

  @override
  Future<TodayPlan> getTodayPlan() async =>
      throw const LiNaRequestException('系统接口404异常');
}

class FakeTodayPlan extends PlanV1Api {
  FakeTodayPlan(this.plan) : super(LiNaApiClient(baseUrl: 'http://localhost'));
  final TodayPlan plan;

  @override
  Future<TodayPlan> getTodayPlan() async => plan;
}

class FakeSchedule extends ScheduleApi {
  FakeSchedule(this.rows) : super(LiNaApiClient(baseUrl: 'http://localhost'));
  final List<UserPlanSchedule> rows;
  DateTime? askedBegin;
  DateTime? askedEnd;

  @override
  Future<List<UserPlanSchedule>> listMine({
    DateTime? beginDate,
    DateTime? endDate,
    String? status,
  }) async {
    askedBegin = beginDate;
    askedEnd = endDate;
    return rows;
  }
}

class FakePlans extends PlanTemplateApi {
  FakePlans(this.plans) : super(LiNaApiClient(baseUrl: 'http://localhost'));
  final Map<int, PlanTemplate> plans;

  @override
  Future<PlanTemplate> getTemplate(Object id) async => plans[id]!;
}

PlanTemplateItem item(String name, {int? orderNo}) => PlanTemplateItem(
  exerciseId: 1,
  exerciseCode: name,
  exerciseName: name,
  recordMode: 'ai_coaching',
  targetSets: 3,
  targetReps: 12,
  orderNo: orderNo,
);

UserPlanSchedule row(int plan, {String status = 'pending', int day = 30}) =>
    UserPlanSchedule(
      id: 1,
      planTemplateId: plan,
      scheduledDate: DateTime(2026, 11, day),
      status: status,
    );

void main() {
  final now = DateTime(2026, 11, 30, 9);

  test('the contract plan is used when it is available', () async {
    final actions = await recoveryItems(
      planApi: FakeTodayPlan(
        const TodayPlan(
          actions: [PlannedAction(code: 'a', name: '坐姿推胸', sets: 4, reps: 10)],
        ),
      ),
      scheduleApi: FakeSchedule([row(7)]),
      templateApi: FakePlans({}),
      now: now,
    );
    expect([for (final a in actions) a.name], ['坐姿推胸']);
  });

  test(
    'a 404 falls back to the unfinished plans of today, in plan order',
    () async {
      final schedule = FakeSchedule([
        row(7, status: 'done'),
        row(8),
        row(9, day: 29),
      ]);
      final actions = await recoveryItems(
        planApi: NotFoundTodayPlan(),
        scheduleApi: schedule,
        templateApi: FakePlans({
          7: PlanTemplate(id: 7, items: [item('练完的')]),
          8: PlanTemplate(
            id: 8,
            items: [item('第二个', orderNo: 2), item('第一个', orderNo: 1)],
          ),
          9: PlanTemplate(id: 9, items: [item('别的日子')]),
        }),
        now: now,
      );
      expect([for (final a in actions) a.name], ['第一个', '第二个']);
      expect(schedule.askedBegin, DateTime(2026, 11, 30));
      expect(schedule.askedEnd, DateTime(2026, 11, 30));
    },
  );
}
