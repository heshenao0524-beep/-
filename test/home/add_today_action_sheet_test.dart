import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/api/business/schedule_api.dart';
import 'package:flutter_lina/models/exercise.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_lina/pages/home/add_today_action_sheet.dart';

void main() {
  testWidgets('加入今日动作只按次数，不再有按时间选项', (tester) async {
    _useDesignSize(tester);
    final api = _FakeScheduleApi();

    await _openSheet(tester, api);
    await tester.pumpAndSettle();

    expect(find.text('按时间'), findsNothing);
    expect(find.text('每组时长'), findsNothing);
    expect(find.text('每组次数'), findsOneWidget);
    expect(find.text('12 次'), findsOneWidget);

    await tester.tap(find.text('确认加入'));
    await tester.pumpAndSettle();

    expect(api.targetType, 'reps');
    expect(api.targetReps, 12);
    expect(api.targetSeconds, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('组数与次数可以加减，提交的是调整后的值', (tester) async {
    _useDesignSize(tester);
    final api = _FakeScheduleApi();

    await _openSheet(tester, api);
    await tester.pumpAndSettle();

    // 第二个加号属于「每组次数」
    await tester.tap(find.byIcon(Icons.add_rounded).last);
    await tester.pump();
    expect(find.text('13 次'), findsOneWidget);

    // 第一个加号属于「组数」
    await tester.tap(find.byIcon(Icons.add_rounded).first);
    await tester.pump();
    expect(find.text('4 组'), findsOneWidget);

    await tester.tap(find.text('确认加入'));
    await tester.pumpAndSettle();

    expect(api.targetType, 'reps');
    expect(api.targetReps, 13);
    expect(api.targetSets, 4);
    expect(api.targetSeconds, isNull);
  });
}

Future<void> _openSheet(WidgetTester tester, ScheduleApi api) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () => showAddTodayActionSheet(
                context,
                exercise: const Exercise(
                  id: 1,
                  code: 'pec_fly_handle',
                  name: '蝴蝶机夹胸',
                ),
                api: api,
              ),
              child: const Text('打开面板'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开面板'));
  await tester.pumpAndSettle();
}

class _FakeScheduleApi extends ScheduleApi {
  _FakeScheduleApi() : super(LiNaApiClient(baseUrl: 'http://localhost'));

  String? targetType;
  int? targetSets;
  int? targetReps;
  int? targetSeconds;

  @override
  Future<Map<String, dynamic>> addQuickAction({
    required int exerciseId,
    required int targetSets,
    required String targetType,
    int? targetReps,
    int? targetSeconds,
    required DateTime scheduledDate,
  }) async {
    this.targetType = targetType;
    this.targetSets = targetSets;
    this.targetReps = targetReps;
    this.targetSeconds = targetSeconds;
    return <String, dynamic>{};
  }
}

/// 设计稿是 390 × 844，按 3 倍屏换算成物理像素。
void _useDesignSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}
