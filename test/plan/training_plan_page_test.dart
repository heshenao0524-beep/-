import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/api/business/plan_template_api.dart';
import 'package:flutter_lina/api/business/schedule_api.dart';
import 'package:flutter_lina/models/plan_template.dart';
import 'package:flutter_lina/models/user_plan_schedule.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_lina/pages/plan/training_plan_page.dart';

void main() {
  test('排期保留时分，00:00 视为未设置时间', () {
    final timed = UserPlanSchedule.fromJson({
      'scheduledDate': '2026-11-04 19:30',
    });
    expect(timed.scheduledDate, DateTime(2026, 11, 4, 19, 30));
    expect(timed.hasScheduledTime, isTrue);
    expect(timed.scheduledTimeLabel, '19:30');

    final untimed = UserPlanSchedule.fromJson({'scheduledDate': '2026-11-04'});
    expect(untimed.scheduledDate, DateTime(2026, 11, 4));
    expect(untimed.hasScheduledTime, isFalse);
    expect(untimed.scheduledTimeLabel, '00:00');
  });

  testWidgets('训练计划按天展示排期和动作，支持切换查看范围', (tester) async {
    _useDesignSize(tester);

    final scheduleApi = _FakeScheduleApi(_schedules());
    await tester.pumpWidget(
      MaterialApp(
        home: TrainingPlanPage(
          scheduleApi: scheduleApi,
          planTemplateApi: _FakePlanTemplateApi(),
          now: DateTime(2026, 11, 4),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('训练计划'), findsOneWidget);
    expect(find.text('共 2 个训练日 · 2 个计划'), findsOneWidget);
    expect(find.text('11月4日'), findsOneWidget);
    expect(find.text('11月5日'), findsOneWidget);
    expect(find.text('今天'), findsOneWidget);
    expect(find.text('19:00'), findsOneWidget);
    expect(find.text('设置时间'), findsOneWidget);
    expect(find.text('全身基础'), findsNWidgets(2));
    expect(find.text('待训练'), findsNWidgets(2));
    expect(find.text('预计 30 分钟 · 2 个动作'), findsNWidgets(2));
    expect(find.text('跪姿俯卧撑'), findsNWidgets(2));
    expect(find.text('3 组 × 8 次'), findsNWidgets(2));
    expect(find.text('AI 指导'), findsNWidgets(2));

    // 默认查未来 30 天
    expect(scheduleApi.requests.single.begin, DateTime(2026, 11, 4));
    expect(scheduleApi.requests.single.end, DateTime(2026, 12, 3));

    await tester.tap(find.text('未来 7 天'));
    await tester.pumpAndSettle();
    expect(scheduleApi.requests.last.begin, DateTime(2026, 11, 4));
    expect(scheduleApi.requests.last.end, DateTime(2026, 11, 10));

    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();
    expect(scheduleApi.requests.last.begin, isNull);
    expect(scheduleApi.requests.last.end, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('左滑可以删除一整天的训练计划', (tester) async {
    _useDesignSize(tester);

    final scheduleApi = _FakeScheduleApi(_schedules());
    await tester.pumpWidget(
      MaterialApp(
        home: TrainingPlanPage(
          scheduleApi: scheduleApi,
          planTemplateApi: _FakePlanTemplateApi(),
          now: DateTime(2026, 11, 4),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.drag(find.text('11月4日'), const Offset(-500, 0));
    await tester.pumpAndSettle();

    expect(find.text('删除训练计划'), findsOneWidget);
    expect(find.text('11月4日 周三 · 全身基础'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(scheduleApi.deletedIds, [1]);
    expect(find.text('11月4日'), findsNothing);
    expect(find.text('11月5日'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('删除动作后所有日期同步更新，且至少保留一个动作', (tester) async {
    _useDesignSize(tester);

    final planApi = _FakePlanTemplateApi();
    await tester.pumpWidget(
      MaterialApp(
        home: TrainingPlanPage(
          scheduleApi: _FakeScheduleApi(_schedules()),
          planTemplateApi: planApi,
          now: DateTime(2026, 11, 4),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.delete_outline_rounded).first);
    await tester.pumpAndSettle();

    expect(find.text('删除动作'), findsOneWidget);
    expect(find.text('「跪姿俯卧撑」 · 全身基础'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(planApi.deletedItemIds, [1]);
    expect(find.text('跪姿俯卧撑'), findsNothing);
    expect(find.text('平板支撑'), findsNWidgets(2));

    // 只剩一个动作时不允许再删
    await tester.tap(find.byIcon(Icons.delete_outline_rounded).first);
    await tester.pumpAndSettle();
    expect(find.text('至少保留一个动作'), findsOneWidget);
    expect(planApi.deletedItemIds, [1]);
    expect(tester.takeException(), isNull);
  });
}

List<UserPlanSchedule> _schedules() {
  return [
    UserPlanSchedule(
      id: 1,
      planTemplateId: 10,
      scheduledDate: DateTime(2026, 11, 4, 19, 0),
      status: 'planned',
      planName: '全身基础',
      estMinutes: 30,
    ),
    UserPlanSchedule(
      id: 2,
      planTemplateId: 10,
      scheduledDate: DateTime(2026, 11, 5),
      status: 'planned',
      planName: '全身基础',
      estMinutes: 30,
    ),
  ];
}

class _FakeScheduleApi extends ScheduleApi {
  _FakeScheduleApi(this.schedules)
    : super(LiNaApiClient(baseUrl: 'http://localhost'));

  final List<UserPlanSchedule> schedules;
  final List<({DateTime? begin, DateTime? end})> requests = [];
  final List<int> deletedIds = [];

  @override
  Future<List<UserPlanSchedule>> listMine({
    DateTime? beginDate,
    DateTime? endDate,
    String? status,
  }) async {
    requests.add((begin: beginDate, end: endDate));
    return [
      for (final schedule in schedules)
        if (_inRange(schedule.scheduledDate, beginDate, endDate)) schedule,
    ];
  }

  @override
  Future<void> deleteSchedule(int id) async {
    deletedIds.add(id);
  }
}

class _FakePlanTemplateApi extends PlanTemplateApi {
  _FakePlanTemplateApi() : super(LiNaApiClient(baseUrl: 'http://localhost'));

  final List<int> deletedItemIds = [];
  List<PlanTemplateItem> items = const [
    PlanTemplateItem(
      id: 1,
      exerciseName: '跪姿俯卧撑',
      targetSets: 3,
      targetType: 'reps',
      targetReps: 8,
      recordMode: 'ai_coaching',
    ),
    PlanTemplateItem(
      id: 2,
      exerciseName: '平板支撑',
      targetSets: 3,
      targetType: 'duration',
      targetSeconds: 30,
      recordMode: 'manual',
    ),
  ];

  @override
  Future<PlanTemplate> getTemplate(Object id) async {
    return PlanTemplate(id: 10, name: '全身基础', estMinutes: 30, items: items);
  }

  @override
  Future<void> deleteItem(int itemId) async {
    deletedItemIds.add(itemId);
    items = [
      for (final item in items)
        if (item.id != itemId) item,
    ];
  }
}

bool _inRange(DateTime date, DateTime? begin, DateTime? end) {
  final day = DateTime(date.year, date.month, date.day);
  if (begin != null &&
      day.isBefore(DateTime(begin.year, begin.month, begin.day))) {
    return false;
  }
  if (end != null && day.isAfter(DateTime(end.year, end.month, end.day))) {
    return false;
  }
  return true;
}

/// 设计稿是 390 × 844，按 3 倍屏换算成物理像素。
void _useDesignSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}
