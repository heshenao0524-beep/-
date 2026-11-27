import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/api/business/workout_session_report_api.dart';
import 'package:flutter_lina/models/workout_session_report.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_lina/pages/mine/training_records_page.dart';

void main() {
  test('训练档案接口按分页 + 时间段传参，并解析 rows/total', () async {
    final client = _RecordingClient();
    final api = WorkoutSessionReportApi(client);

    final page = await api.listMine(
      beginDate: DateTime(2026, 10, 1),
      endDate: DateTime(2026, 11, 4),
      pageNum: 2,
      pageSize: 10,
    );

    expect(client.requestPath, '/app/business/report/mine');
    expect(client.requestQuery?['pageNum'], 2);
    expect(client.requestQuery?['pageSize'], 10);
    expect(client.requestQuery?['beginDate'], '2026-10-01');
    expect(client.requestQuery?['endDate'], '2026-11-04');

    expect(page.total, 25);
    final report = page.rows.single;
    expect(report.exerciseName, '平板支撑');
    expect(report.sessionDate, DateTime(2026, 11, 3));
    expect(report.totalSets, 3);
    expect(report.completedReps, 30);
    expect(report.validReps, 28);
    expect(report.durationSeconds, 320);
    expect(report.formScore, 86.5);
    expect(report.recordMode, 'ai_coaching');
    expect(report.feeling, '刚刚好');
    expect(report.errorCount, 2);
  });

  testWidgets('训练档案页回填列表、切换时间段并分页加载更多', (tester) async {
    _useDesignSize(tester);

    final api = _FakeReportApi();
    await tester.pumpWidget(
      MaterialApp(
        home: TrainingRecordsPage(api: api, now: DateTime(2026, 11, 4)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('训练档案'), findsOneWidget);
    expect(find.text('全部时间'), findsOneWidget);
    expect(find.text('共 25 条记录'), findsOneWidget);
    // 时间段只保留近 7 天 / 近 30 天
    expect(find.text('近 7 天'), findsOneWidget);
    expect(find.text('近 30 天'), findsOneWidget);
    expect(find.text('全部'), findsNothing);
    expect(find.text('近 90 天'), findsNothing);
    expect(api.requestedPages, [1]);

    // 时间段展示区只读：点它不会弹日期选择器
    await tester.tap(find.text('全部时间'));
    await tester.pumpAndSettle();
    expect(find.text('选择训练时间段'), findsNothing);
    expect(api.requests.length, 1);

    // 近 7 天 = 2026-10-29 ~ 2026-11-04
    await tester.tap(find.text('近 7 天'));
    await tester.pumpAndSettle();
    expect(api.requests.last.begin, DateTime(2026, 10, 29));
    expect(api.requests.last.end, DateTime(2026, 11, 4));
    expect(find.text('2026-10-29 ~ 2026-11-04'), findsOneWidget);

    // 近 30 天 = 2026-10-06 ~ 2026-11-04
    await tester.tap(find.text('近 30 天'));
    await tester.pumpAndSettle();
    expect(api.requests.last.begin, DateTime(2026, 10, 6));
    expect(api.requests.last.end, DateTime(2026, 11, 4));

    // 重置回全部时间
    await tester.tap(find.text('重置'));
    await tester.pumpAndSettle();
    expect(api.requests.last.begin, isNull);
    expect(api.requests.last.end, isNull);
    expect(find.text('全部时间'), findsOneWidget);

    // 列表在页面下半部分，需要滚动才能看到
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(find.text('动作 1'), findsOneWidget);

    // 分页：滑到底部自动加载第二页
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -4000));
    await tester.pumpAndSettle();
    expect(api.requestedPages.where((page) => page == 2).length, 1);

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -4000));
    await tester.pumpAndSettle();
    expect(find.text('没有更多了'), findsOneWidget);
    expect(find.text('动作 25'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _RecordingClient extends LiNaApiClient {
  _RecordingClient() : super(baseUrl: 'http://localhost');

  String? requestPath;
  Map<String, Object?>? requestQuery;

  @override
  Future<Map<String, dynamic>> get(
    String path, {
    Map<String, Object?>? queryParameters,
    bool useToken = true,
    Duration? timeout,
  }) async {
    requestPath = path;
    requestQuery = queryParameters;
    return {
      'total': 25,
      'rows': [
        {
          'id': 1,
          'exerciseId': 3,
          'exerciseName': '平板支撑',
          'sessionDate': '2026-11-03',
          'totalSets': 3,
          'targetReps': 10,
          'completedReps': 30,
          'validReps': 28,
          'durationSeconds': 320,
          'recordMode': 'ai_coaching',
          'formScore': 86.5,
          'feeling': '刚刚好',
          'errorCount': 2,
          'note': '核心收紧',
          'createdAt': '2026-11-03 10:20:30',
        },
      ],
    };
  }
}

class _FakeReportApi extends WorkoutSessionReportApi {
  _FakeReportApi() : super(LiNaApiClient(baseUrl: 'http://localhost'));

  final List<int> requestedPages = [];
  final List<({DateTime? begin, DateTime? end})> requests = [];

  @override
  Future<WorkoutReportPage> listMine({
    DateTime? beginDate,
    DateTime? endDate,
    String? recordMode,
    int pageNum = 1,
    int pageSize = 20,
  }) async {
    requestedPages.add(pageNum);
    requests.add((begin: beginDate, end: endDate));
    if (pageNum == 1) {
      return WorkoutReportPage(
        rows: [for (var i = 1; i <= 20; i++) _report(i)],
        total: 25,
      );
    }
    return WorkoutReportPage(
      rows: [for (var i = 21; i <= 25; i++) _report(i)],
      total: 25,
    );
  }
}

WorkoutSessionReport _report(int index) {
  return WorkoutSessionReport(
    id: index,
    exerciseId: 1,
    sessionDate: DateTime(2026, 11, 3),
    totalSets: 3,
    targetReps: 10,
    completedReps: 30,
    validReps: 28,
    durationSeconds: 320,
    recordMode: index.isOdd ? 'ai_coaching' : 'manual',
    formScore: 86,
    feeling: '刚刚好',
    errorCount: 2,
    note: '核心收紧',
    exerciseName: '动作 $index',
  );
}

/// 设计稿是 390 × 844，按 3 倍屏换算成物理像素。
void _useDesignSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}
