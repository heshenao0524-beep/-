import 'package:flutter_lina/coach/training_journal.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter_lina/api/v1/report_v1_api.dart';
import 'package:flutter_lina/app/app_session.dart';
import 'package:flutter_lina/models/v1/training_report.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_lina/pages/mine/training_records_page.dart';

/// 报告接口还没在后端上线：真机实测返回 HTTP 404。
class _BrokenReportApi extends ReportV1Api {
  _BrokenReportApi() : super(LiNaApiClient(baseUrl: 'http://localhost'));

  @override
  Future<List<TrainingReport>> list() async =>
      throw const LiNaRequestException('系统接口404异常');
}

const localReport = TrainingReport(
  id: 'local-1',
  date: '2026-11-03',
  actions: [ReportActionSummary(name: '本机深蹲', sets: 2, reps: 20)],
  totalSets: 2,
  totalReps: 20,
);

class _EmptyJournal extends TrainingJournal {
  @override
  Future<List<RecordJson>> list(String owner) async => [];
}

void main() {
  setUp(() {
    AppSession.current = AppSession()..id = 'u1';
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('报告接口拿不到时，显示本机的训练记录', (tester) async {
    _useDesignSize(tester);
    SharedPreferences.setMockInitialValues({
      'lina_training_reports_v1_u1': jsonEncode([localReport.toJson()]),
    });

    await tester.pumpWidget(
      MaterialApp(
        home: TrainingRecordsPage(
          journal: _EmptyJournal(),
          api: _BrokenReportApi(),
          now: DateTime(2026, 11, 4),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('共 1 条记录'), findsOneWidget);
    expect(find.text('系统接口404异常'), findsNothing);
  });

  testWidgets('服务端有的记录不因为本机也存了一份而重复', (tester) async {
    _useDesignSize(tester);
    SharedPreferences.setMockInitialValues({
      'lina_training_reports_v1_u1': jsonEncode([
        localReport.toJson(),
        // r1 是服务端那一条的同 id 复制。
        TrainingReport(
          id: 'r1',
          date: '2026-11-03',
          totalSets: 3,
          totalReps: 36,
        ).toJson(),
      ]),
    });

    await tester.pumpWidget(
      MaterialApp(
        home: TrainingRecordsPage(
          journal: _EmptyJournal(),
          api: _FakeReportApi(),
          now: DateTime(2026, 11, 4),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('共 4 条记录'), findsOneWidget);
  });

  testWidgets('训练档案页展示报告列表，时间段在本机筛选', (tester) async {
    _useDesignSize(tester);

    final api = _FakeReportApi();
    await tester.pumpWidget(
      MaterialApp(
        home: TrainingRecordsPage(
          journal: _EmptyJournal(),
          api: api,
          now: DateTime(2026, 11, 4),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('训练档案'), findsOneWidget);
    expect(find.text('全部时间'), findsOneWidget);
    expect(find.text('共 3 条记录'), findsOneWidget);
    // 时间段只保留近 7 天 / 近 30 天
    expect(find.text('近 7 天'), findsOneWidget);
    expect(find.text('近 30 天'), findsOneWidget);
    expect(find.text('近 90 天'), findsNothing);
    expect(api.listCalls, 1);

    // 时间段展示区只读：点它不会弹日期选择器
    await tester.tap(find.text('全部时间'));
    await tester.pumpAndSettle();
    expect(find.text('选择训练时间段'), findsNothing);
    expect(api.listCalls, 1);

    // 近 7 天 = 2026-10-29 ~ 2026-11-04：本机过滤，不再请求接口
    await tester.tap(find.text('近 7 天'));
    await tester.pumpAndSettle();
    expect(find.text('2026-10-29 ~ 2026-11-04'), findsOneWidget);
    expect(find.text('共 2 条记录'), findsOneWidget);
    expect(api.listCalls, 1);

    // 近 30 天 = 2026-10-06 ~ 2026-11-04
    await tester.tap(find.text('近 30 天'));
    await tester.pumpAndSettle();
    expect(find.text('2026-10-06 ~ 2026-11-04'), findsOneWidget);
    expect(find.text('共 2 条记录'), findsOneWidget);

    // 重置回全部时间
    await tester.tap(find.text('重置'));
    await tester.pumpAndSettle();
    expect(find.text('全部时间'), findsOneWidget);
    expect(find.text('共 3 条记录'), findsOneWidget);

    // 列表在页面下半部分，需要滚动才能看到
    await tester.dragUntilVisible(
      find.text('徒手深蹲'),
      find.byType(CustomScrollView),
      const Offset(0, -300),
    );
    await tester.pumpAndSettle();
    expect(find.text('3 组 · 36 次'), findsOneWidget);
    expect(find.text('错误 2 次'), findsOneWidget);
    await tester.dragUntilVisible(
      find.text('箭步蹲'),
      find.byType(CustomScrollView),
      const Offset(0, -300),
    );
    await tester.pumpAndSettle();
    expect(find.text('箭步蹲'), findsOneWidget);

    // 再筛近 7 天：9 月的记录被过滤掉
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 3000));
    await tester.pumpAndSettle();
    await tester.tap(find.text('近 7 天'));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -3000));
    await tester.pumpAndSettle();
    expect(find.text('箭步蹲'), findsNothing);
    expect(find.text('没有更多了'), findsNothing, reason: '新接口一次拉全量，没有分页');
    expect(tester.takeException(), isNull);
  });
}

class _FakeReportApi extends ReportV1Api {
  _FakeReportApi() : super(LiNaApiClient(baseUrl: 'http://localhost'));

  int listCalls = 0;

  @override
  Future<List<TrainingReport>> list() async {
    listCalls++;
    return const [
      TrainingReport(
        id: 'r1',
        date: '2026-11-03',
        actions: [ReportActionSummary(name: '徒手深蹲', sets: 3, reps: 36)],
        totalSets: 3,
        totalReps: 36,
        errorCount: 2,
      ),
      TrainingReport(
        id: 'r2',
        date: '2026-10-30',
        actions: [ReportActionSummary(name: '平板支撑', sets: 2, reps: 20)],
        totalSets: 2,
        totalReps: 20,
      ),
      TrainingReport(
        id: 'r3',
        date: '2026-09-15',
        actions: [ReportActionSummary(name: '箭步蹲', sets: 1, reps: 12)],
        totalSets: 1,
        totalReps: 12,
      ),
    ];
  }
}

/// 设计稿是 390 × 844，按 3 倍屏换算成物理像素。
void _useDesignSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}
