import 'package:flutter/material.dart';
import 'package:flutter_lina/api/business/plan_template_api.dart';
import 'package:flutter_lina/api/business/schedule_api.dart';
import 'package:flutter_lina/app/app_session.dart';
import 'package:flutter_lina/coach/session_loader.dart';
import 'package:flutter_lina/coach/session_plan.dart';
import 'package:flutter_lina/models/exercise.dart';
import 'package:flutter_lina/models/plan_template.dart';
import 'package:flutter_lina/models/user_plan_schedule.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_lina/pages/home/home_page.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeSchedule extends ScheduleApi {
  FakeSchedule(this.rows) : super(LiNaApiClient(baseUrl: 'http://localhost'));
  final List<UserPlanSchedule> rows;

  @override
  Future<List<UserPlanSchedule>> listMine({
    DateTime? beginDate,
    DateTime? endDate,
    String? status,
  }) async => rows;
}

class FakePlans extends PlanTemplateApi {
  FakePlans(this.plan) : super(LiNaApiClient(baseUrl: 'http://localhost'));
  final PlanTemplate plan;

  @override
  Future<PlanTemplate> getTemplate(Object id) async => plan;
}

class FakeLoader implements SessionLoader {
  FakeLoader(this.result);
  final SessionLoadResult result;
  List<PlanTemplateItem>? asked;

  @override
  Future<SessionLoadResult> load(List<PlanTemplateItem> items) async {
    asked = items;
    return result;
  }
}

PlanTemplateItem item(String name, {String mode = 'ai_coaching'}) =>
    PlanTemplateItem(
      exerciseId: 1,
      exerciseCode: name,
      exerciseName: name,
      recordMode: mode,
      targetSets: 3,
      targetReps: 12,
    );

SessionEntry entry(String name) => SessionEntry(
  planned: PlannedExercise(name: name, code: name),
  exercise: Exercise(code: name, name: name),
);

Future<void> open(
  WidgetTester t, {
  required List<PlanTemplateItem> items,
  required SessionLoader loader,
  List<String>? built,
  String status = 'planned',
}) async {
  t.view.physicalSize = const Size(900, 3200);
  t.view.devicePixelRatio = 2.0;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
  final today = DateTime.now();
  await t.pumpWidget(
    AppSessionScope(
      session: AppSession()..name = '林一',
      child: MaterialApp(
        home: HomePage(
          scheduleApi: FakeSchedule([
            UserPlanSchedule(
              id: 1,
              planTemplateId: 7,
              scheduledDate: DateTime(today.year, today.month, today.day),
              status: status,
            ),
          ]),
          planTemplateApi: FakePlans(PlanTemplate(id: 7, items: items)),
          sessionLoader: loader,
          sessionBuilder: (result) {
            built?.addAll(result.entries.map((e) => e.planned.name));
            return const Scaffold(body: Text('流程页'));
          },
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  const start = ValueKey('start-ai-guidance');

  testWidgets('the start button appears when today has AI actions', (t) async {
    await open(
      t,
      items: [item('坐姿推胸')],
      loader: FakeLoader(const SessionLoadResult()),
    );
    expect(find.byKey(start), findsOneWidget);
    expect(find.text('开始 AI 指导'), findsOneWidget);
  });

  testWidgets('no button when today has no AI actions', (t) async {
    await open(
      t,
      items: [item('平板支撑', mode: 'manual')],
      loader: FakeLoader(const SessionLoadResult()),
    );
    expect(find.byKey(start), findsNothing);
  });

  testWidgets('it sends only the AI actions, in plan order, to the loader', (
    t,
  ) async {
    final loader = FakeLoader(SessionLoadResult(entries: [entry('坐姿推胸')]));
    await open(
      t,
      items: [
        item('坐姿推胸'),
        item('平板支撑', mode: 'manual'),
        item('平板卧推'),
      ],
      loader: loader,
    );
    await t.tap(find.byKey(start));
    await t.pumpAndSettle();
    expect(loader.asked!.map((i) => i.exerciseName), ['坐姿推胸', '平板卧推']);
  });

  testWidgets('all loaded actions go into one continuous session', (t) async {
    final built = <String>[];
    await open(
      t,
      items: [item('坐姿推胸'), item('平板卧推'), item('上斜卧推')],
      loader: FakeLoader(
        SessionLoadResult(
          entries: [entry('坐姿推胸'), entry('平板卧推'), entry('上斜卧推')],
        ),
      ),
      built: built,
    );
    await t.tap(find.byKey(start));
    await t.pumpAndSettle();
    expect(find.text('流程页'), findsOneWidget);
    expect(built, ['坐姿推胸', '平板卧推', '上斜卧推']);
  });

  testWidgets('skipped actions are announced, not silently dropped', (t) async {
    await open(
      t,
      items: [item('坐姿推胸'), item('徒手深蹲')],
      loader: FakeLoader(
        SessionLoadResult(
          entries: [entry('坐姿推胸')],
          skipped: const [SkippedExercise('徒手深蹲', '暂不支持此动作的评价')],
        ),
      ),
    );
    await t.tap(find.byKey(start));
    await t.pumpAndSettle();
    // 确认框列出被跳过的动作，用户点开始前不进入流程页。
    expect(find.textContaining('徒手深蹲'), findsWidgets);
    expect(find.textContaining('暂不支持此动作的评价'), findsWidgets);
    expect(find.text('流程页'), findsNothing);
    await t.tap(find.text('开始'));
    await t.pumpAndSettle();
    expect(find.text('流程页'), findsOneWidget);
  });

  testWidgets('cancelling the confirmation stays on the home page', (t) async {
    await open(
      t,
      items: [item('坐姿推胸'), item('徒手深蹲')],
      loader: FakeLoader(
        SessionLoadResult(
          entries: [entry('坐姿推胸')],
          skipped: const [SkippedExercise('徒手深蹲', '暂不支持此动作的评价')],
        ),
      ),
    );
    await t.tap(find.byKey(start));
    await t.pumpAndSettle();
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    expect(find.text('流程页'), findsNothing);
  });

  testWidgets('manual actions are announced before starting', (t) async {
    await open(
      t,
      items: [
        item('坐姿推胸'),
        item('平板推胸', mode: 'manual'),
      ],
      loader: FakeLoader(SessionLoadResult(entries: [entry('坐姿推胸')])),
    );
    await t.tap(find.byKey(start));
    await t.pumpAndSettle();
    expect(find.textContaining('另有 1 个手动动作'), findsOneWidget);
    expect(find.text('流程页'), findsNothing);
    await t.tap(find.text('开始'));
    await t.pumpAndSettle();
    expect(find.text('流程页'), findsOneWidget);
  });

  testWidgets('items are sent to the loader sorted by orderNo', (t) async {
    final loader = FakeLoader(SessionLoadResult(entries: [entry('a')]));
    PlanTemplateItem ordered(String n, int? o) => PlanTemplateItem(
      exerciseCode: n,
      exerciseName: n,
      recordMode: 'ai_coaching',
      orderNo: o,
    );
    await open(
      t,
      items: [ordered('后飞鸟', 2), ordered('坐姿推肩', null), ordered('坐姿推胸', 1)],
      loader: loader,
    );
    await t.tap(find.byKey(start));
    await t.pumpAndSettle();
    expect(loader.asked!.map((i) => i.exerciseName), ['坐姿推胸', '后飞鸟', '坐姿推肩']);
  });

  testWidgets('a done schedule cannot be started again', (t) async {
    await open(
      t,
      items: [item('坐姿推胸')],
      loader: FakeLoader(const SessionLoadResult()),
      status: 'done',
    );
    expect(find.byKey(start), findsNothing);
  });

  testWidgets(
    'when nothing can be coached it explains why and stays on the page',
    (t) async {
      await open(
        t,
        items: [item('徒手深蹲')],
        loader: FakeLoader(
          const SessionLoadResult(
            skipped: [SkippedExercise('徒手深蹲', '暂不支持此动作的评价')],
          ),
        ),
      );
      await t.tap(find.byKey(start));
      await t.pump();
      expect(find.text('流程页'), findsNothing);
      expect(find.textContaining('暂不支持此动作的评价'), findsWidgets);
      await t.pumpAndSettle();
    },
  );

  testWidgets('a loading failure keeps the user on the home page', (t) async {
    await open(t, items: [item('坐姿推胸')], loader: _FailingLoader());
    await t.tap(find.byKey(start));
    await t.pumpAndSettle();
    expect(find.text('流程页'), findsNothing);
    expect(find.byKey(start), findsOneWidget, reason: '可以重试');
  });
}

class _FailingLoader implements SessionLoader {
  @override
  Future<SessionLoadResult> load(List<PlanTemplateItem> items) =>
      Future.error(StateError('network'));
}
