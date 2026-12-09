import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ultralytics_yolo/ultralytics_yolo.dart';

import 'package:flutter_lina/api/business/exercise_api.dart';
import 'package:flutter_lina/app/app_session.dart';
import 'package:flutter_lina/fitness/fitness_action.dart';
import 'package:flutter_lina/models/dict_item.dart';
import 'package:flutter_lina/models/exercise.dart';
import 'package:flutter_lina/models/exercise_point.dart';
import 'package:flutter_lina/models/plan_template.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_lina/pages/counter/exercise_counter_screen.dart';
import 'package:flutter_lina/pages/home/exercise_detail_page.dart';
import 'package:flutter_lina/pages/session/session_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(rootBundle.clear);
  tearDown(rootBundle.clear);

  setUp(() {
    // 进入训练页会读本机设置 / 记忆（MemoryProvider → PrefsKeyValueStore），
    // 不补 mock 会抛 MissingPluginException(shared_preferences getAll)。
    SharedPreferences.setMockInitialValues({});
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    // 训练页演示完成后会尝试连接语音教练：测试环境没有原生录音 / PCM
    // 实现，补空实现让连接按“失败降级”路径走，不影响计数页断言。
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.llfbandit.record/messages'),
      (call) async {
        switch (call.method) {
          case 'hasPermission':
          case 'isRecording':
          case 'isPaused':
            return false;
          default:
            return null;
        }
      },
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('flutter_pcm_sound/methods'),
      (call) async => null,
    );
  });

  Future<void> startGuidance(WidgetTester tester, Finder outcome) async {
    await tester.tap(find.text('开始 AI 指导'));
    // Bundle IO can finish after the first pumpAndSettle.
    for (var i = 0; i < 150 && outcome.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(outcome, findsOneWidget);
    await tester.pumpAndSettle();
  }

  /// 点“开始 AI 指导”后先进入演示页，再点“看完了，摆放手机”，
  /// 依次经过机位引导、准备好确认和 3-2-1 倒计时，才进做组页。
  Future<void> startThroughDemo(WidgetTester tester) async {
    await startGuidance(tester, find.text('看完了，摆放手机'));
    await tester.tap(find.text('看完了，摆放手机'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始摆放机位'));
    await tester.pumpAndSettle();
    // 这里没有教练：训练界面没有「准备好了」按钮，两秒后自己进倒计时。
    await tester.pump(const Duration(seconds: 3));
    // 倒计时是每秒一次的定时器，pumpAndSettle 不会等它，显式推进 3 秒。
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    for (
      var i = 0;
      i < 150 && find.byType(ExerciseCounterScreen).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  test('业务动作编码映射到正确的 SDK 动作，未登记编码不回退', () async {
    const expected = {
      '001': 'pec_fly_handle',
      'pec_fly': 'pec_fly_handle',
      'pec_fly_handle': 'pec_fly_handle',
      'seated_chest_press': 'seated_chest_press',
      'flat_chest_press': 'flat_chest_press',
      'incline_chest_press': 'incline_chest_press',
      'dumbbell_lateral_raise': 'dumbbell_lateral_raise',
      'seated_shoulder_press': 'seated_shoulder_press',
      'rear_delt_fly': 'rear_delt_fly',
    };
    for (final entry in expected.entries) {
      expect(await FitnessAction.idForExerciseCode(entry.key), entry.value);
    }
    expect(await FitnessAction.idForExerciseCode('kneeling_pushup'), isNull);
    expect(await FitnessAction.idForExerciseCode(''), isNull);
  });
  test('ExercisePoints.fromJson 解析接口返回的要领与注意事项', () {
    final points = ExercisePoints.fromJson({
      'exerciseId': 1,
      'keyPoints': [
        {
          'id': 100,
          'exerciseId': 1,
          'pointType': 'K',
          'title': '起始姿势',
          'content': '双手撑地略宽于肩，收紧核心。',
          'sortNo': 1,
        },
      ],
      'attentions': [
        {
          'id': 101,
          'exerciseId': 1,
          'pointType': 'A',
          'title': '避免塌腰',
          'content': '全程保持骨盆中立。',
          'sortNo': 1,
        },
      ],
    });

    expect(points.exerciseId, 1);
    expect(points.keyPoints.single.title, '起始姿势');
    expect(points.keyPoints.single.isAttention, isFalse);
    expect(points.attentions.single.title, '避免塌腰');
    expect(points.attentions.single.isAttention, isTrue);
    expect(points.isEmpty, isFalse);
  });

  testWidgets(
    '今日动作进入详情，展示计划目标和接口返回的动作资料',
    (tester) async {
      tester.view.physicalSize = const Size(1170, 2532);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final api = _FakeExerciseApi(_exerciseJson);
      await tester.pumpWidget(
        MaterialApp(
          home: ExerciseDetailPage(
            item: _planItem,
            api: api,
            dictLoader: _fakeDict,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(api.calls, 1);
      expect(api.pointCalls, 1);
      expect(find.text('动作详情'), findsOneWidget);
      expect(find.text('跪姿俯卧撑'), findsOneWidget);
      expect(find.text('KNEELING PUSH-UP'), findsOneWidget);
      expect(find.text('AI 指导试点'), findsOneWidget);
      expect(find.text('今日目标 · 3 组 × 8 次'), findsOneWidget);
      expect(find.text('主要肌群'), findsOneWidget);
      expect(find.text('所需器械'), findsOneWidget);
      expect(find.text('动作难度'), findsOneWidget);
      expect(find.text('扩胸机'), findsOneWidget);
      expect(find.text('入门'), findsOneWidget);
      expect(find.text('开始 AI 指导'), findsOneWidget);
      expect(find.text('仅手动记录'), findsNothing);
      expect(find.text('加入今日动作'), findsOneWidget);
      expect(find.text('起始姿势'), findsOneWidget);
      expect(find.text('双手撑地略宽于肩，收紧核心。'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('注意事项'));
      await tester.pumpAndSettle();
      expect(find.text('不适立即停止'), findsOneWidget);
      expect(find.text('避免塌腰'), findsOneWidget);

      await tester.tap(find.text('动作要领'));
      await tester.pumpAndSettle();
      expect(find.text('完成动作'), findsOneWidget);
      expect(find.text('下放至胸部距地面约一拳，再控制推起。'), findsOneWidget);

      await startGuidance(tester, find.textContaining('暂不支持此动作的评价'));
      expect(find.byType(ExerciseCounterScreen), findsNothing);
      expect(find.byType(YOLOView), findsNothing);
      expect(find.textContaining('暂不支持此动作的评价'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  for (final code in [
    '001',
    'pec_fly',
    'pec_fly_handle',
    'seated_chest_press',
    'flat_chest_press',
    'incline_chest_press',
  ]) {
    for (final fromPlan in [false, true]) {
      testWidgets(
        '${fromPlan ? '今日动作' : '动作库'}详情可进入 $code 评价页',
        (tester) async {
          final exercise = Exercise.fromJson({
            ..._exerciseJson,
            'code': code,
            'name': '坐姿推胸',
          });
          await tester.pumpWidget(
            MaterialApp(
              home: ExerciseDetailPage(
                exercise: fromPlan ? null : exercise,
                item: fromPlan
                    ? PlanTemplateItem(
                        exerciseId: 1,
                        exerciseCode: code,
                        exerciseName: '坐姿推胸',
                        recordMode: 'ai_coaching',
                      )
                    : null,
                api: _FakeExerciseApi(exercise.toJson()),
                dictLoader: _fakeDict,
              ),
            ),
          );
          await tester.pumpAndSettle();
          await startThroughDemo(tester);
          expect(find.byType(ExerciseCounterScreen), findsOneWidget);
          final page = tester.widget<ExerciseCounterScreen>(
            find.byType(ExerciseCounterScreen),
          );
          expect(page.exercise.code, code);
          expect(page.exercise.id, 1);
          expect(find.textContaining('暂不支持此动作的评价'), findsNothing);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        },
        variant: TargetPlatformVariant.only(TargetPlatform.windows),
      );
    }
  }

  /// 点“开始 AI 指导”，等训练流程页出现，返回它收到的昵称。
  Future<String?> nicknamePassedToSession(
    WidgetTester tester, {
    String? sessionName,
  }) async {
    // 用已登记的动作编码，不然进不了训练页。
    final supported = {..._exerciseJson, 'code': 'pec_fly_handle'};
    Widget home = MaterialApp(
      home: ExerciseDetailPage(
        item: const PlanTemplateItem(
          exerciseId: 1,
          exerciseName: '跪姿俯卧撑',
          exerciseCode: 'pec_fly_handle',
          recordMode: 'ai_coaching',
        ),
        api: _FakeExerciseApi(supported),
        dictLoader: _fakeDict,
      ),
    );
    if (sessionName != null) {
      home = AppSessionScope(
        session: AppSession()..name = sessionName,
        child: home,
      );
    }
    await tester.pumpWidget(home);
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始 AI 指导'));
    for (
      var i = 0;
      i < 150 && find.byType(SessionPage).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.byType(SessionPage), findsOneWidget);
    final nickname = tester
        .widget<SessionPage>(find.byType(SessionPage))
        .nickname;
    await tester.pumpWidget(const SizedBox());
    return nickname;
  }

  testWidgets(
    '从动作详情开始训练时把登录用户的昵称交给训练页',
    (tester) async {
      tester.view.physicalSize = const Size(1170, 2532);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      expect(await nicknamePassedToSession(tester, sessionName: '林一'), '林一');
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    '没有登录会话时昵称为空，训练页自己兜底，不因此崩',
    (tester) async {
      tester.view.physicalSize = const Size(1170, 2532);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      expect(await nicknamePassedToSession(tester), isNull);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  for (final fromPlan in [false, true]) {
    testWidgets(
      '后台关闭 AI 时${fromPlan ? '今日动作' : '动作库'}不进入相机',
      (tester) async {
        final exercise = Exercise.fromJson({
          ..._exerciseJson,
          'code': 'pec_fly_handle',
          'aiCoaching': 0,
        });
        await tester.pumpWidget(
          MaterialApp(
            home: ExerciseDetailPage(
              exercise: fromPlan ? null : exercise,
              item: fromPlan
                  ? const PlanTemplateItem(
                      exerciseId: 1,
                      exerciseCode: 'pec_fly_handle',
                      recordMode: 'ai_coaching',
                    )
                  : null,
              api: _FakeExerciseApi(exercise.toJson()),
              dictLoader: _fakeDict,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('开始 AI 指导'), findsNothing);
        expect(find.text('加入今日动作'), findsOneWidget);
        expect(find.text('仅手动记录'), findsNothing);
        await tester.tap(find.text('开始训练'));
        await tester.pumpAndSettle();
        expect(find.text('训练准备页建设中~'), findsOneWidget);
        expect(find.byType(ExerciseCounterScreen), findsNothing);
        expect(find.byType(YOLOView), findsNothing);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );
  }

  testWidgets(
    '动作资料缺失时开始与加入今日都不进入相机',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ExerciseDetailPage(
            item: const PlanTemplateItem(
              exerciseId: 1,
              exerciseCode: 'pec_fly_handle',
              recordMode: 'ai_coaching',
            ),
            api: _FakeExerciseApi(const {}),
            dictLoader: _fakeDict,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('开始 AI 指导'));
      await tester.pumpAndSettle();
      expect(find.text('动作资料还未加载完成'), findsOneWidget);
      expect(find.byType(ExerciseCounterScreen), findsNothing);
      expect(find.byType(YOLOView), findsNothing);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.text('加入今日动作'));
      await tester.pumpAndSettle();
      expect(find.text('无法加入'), findsOneWidget);
      expect(find.byType(ExerciseCounterScreen), findsNothing);
      expect(find.byType(YOLOView), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    '单动作详情点击开始 AI 指导时等待在途动作要领并防连点重复入栈',
    (tester) async {
      tester.view.physicalSize = const Size(1170, 2532);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final exercise = Exercise.fromJson({
        ..._exerciseJson,
        'code': 'pec_fly_handle',
        'name': '蝴蝶机夹胸',
      });
      final slowPoints = Completer<ExercisePoints>();
      final api = _DelayedPointsExerciseApi(
        exercise.toJson(),
        slowPoints.future,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ExerciseDetailPage(
            exercise: exercise,
            api: api,
            dictLoader: _fakeDict,
          ),
        ),
      );
      await tester.pump();

      // 要领尚在网络请求途中，连续快速点击两次「开始 AI 指导」。
      await tester.tap(find.text('开始 AI 指导'));
      await tester.tap(find.text('开始 AI 指导'));
      await tester.pump(const Duration(milliseconds: 50));

      slowPoints.complete(
        const ExercisePoints(
          exerciseId: 1,
          keyPoints: [
            ExercisePoint(
              id: 1,
              exerciseId: 1,
              pointType: ExercisePoint.typeKeyPoint,
              title: '沉肩夹胸',
              content: '肘部微屈，感受胸肌发力。',
              sortNo: 1,
            ),
          ],
        ),
      );
      for (
        var i = 0;
        i < 80 && find.byType(SessionPage).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }

      expect(find.byType(SessionPage), findsOneWidget);
      final sessionPage = tester.widget<SessionPage>(
        find.byType(SessionPage),
      );
      expect(sessionPage.exercises.single.keyPoints, hasLength(1));
      expect(sessionPage.exercises.single.keyPoints.single.title, '沉肩夹胸');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}

class _DelayedPointsExerciseApi extends _FakeExerciseApi {
  _DelayedPointsExerciseApi(super.data, this._pointsFuture);

  final Future<ExercisePoints> _pointsFuture;

  @override
  Future<ExercisePoints> getExercisePoints(int exerciseId) {
    pointCalls++;
    return _pointsFuture;
  }
}

class _FakeExerciseApi extends ExerciseApi {
  _FakeExerciseApi(this.data)
    : super(LiNaApiClient(baseUrl: 'http://localhost'));

  final Map<String, dynamic> data;
  int calls = 0;
  int pointCalls = 0;

  @override
  Future<Map<String, dynamic>> listLibrary(Map<String, Object?> query) async {
    calls++;
    return {
      'code': 200,
      'total': 1,
      'rows': [data],
    };
  }

  @override
  Future<ExercisePoints> getExercisePoints(int exerciseId) async {
    pointCalls++;
    return ExercisePoints(
      exerciseId: exerciseId,
      keyPoints: const [
        ExercisePoint(
          id: 1,
          exerciseId: 1,
          pointType: ExercisePoint.typeKeyPoint,
          title: '起始姿势',
          content: '双手撑地略宽于肩，收紧核心。',
          sortNo: 1,
        ),
        ExercisePoint(
          id: 2,
          exerciseId: 1,
          pointType: ExercisePoint.typeKeyPoint,
          title: '完成动作',
          content: '下放至胸部距地面约一拳，再控制推起。',
          sortNo: 2,
        ),
      ],
      attentions: const [
        ExercisePoint(
          id: 3,
          exerciseId: 1,
          pointType: ExercisePoint.typeAttention,
          title: '不适立即停止',
          content: '训练中如出现疼痛、眩晕，请立即停止。',
          sortNo: 1,
        ),
        ExercisePoint(
          id: 4,
          exerciseId: 1,
          pointType: ExercisePoint.typeAttention,
          title: '避免塌腰',
          content: '全程保持骨盆中立，不要塌腰或撅臀。',
          sortNo: 2,
        ),
      ],
    );
  }
}

const _planItem = PlanTemplateItem(
  exerciseId: 1,
  exerciseName: '跪姿俯卧撑',
  exerciseCode: 'kneeling_pushup',
  targetSets: 3,
  targetType: 'reps',
  targetReps: 8,
  recordMode: 'ai_coaching',
);

Future<List<DictItem>> _fakeDict(
  String dictType, {
  bool refresh = false,
}) async {
  if (dictType == 'exercise_equipment') {
    return const [DictItem(label: '扩胸机', value: 'pec_deck')];
  }
  if (dictType == 'exercise_difficulty') {
    return const [DictItem(label: '入门', value: 'beginner')];
  }
  return const <DictItem>[];
}

const _exerciseJson = {
  'id': 1,
  'code': 'kneeling_pushup',
  'name': '跪姿俯卧撑',
  'nameEn': 'KNEELING PUSH-UP',
  'primaryMuscle': 'chest',
  'primaryMuscleName': '胸部',
  'equipment': 'pec_deck',
  'difficulty': 'beginner',
  'aiCoaching': 1,
  'note': '保持躯干稳定，不要塌腰。',
};
