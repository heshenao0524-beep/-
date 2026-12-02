import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lina/app/training_activity.dart';
import 'package:flutter_lina/coach/coach_link.dart';
import 'package:flutter_lina/coach/coach_runtime.dart';
import 'package:flutter_lina/coach/session_plan.dart';
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/models/exercise.dart';
import 'package:flutter_lina/pages/counter/exercise_counter_screen.dart';
import 'package:flutter_lina/pages/session/session_page.dart';
import 'package:flutter_lina/voice/realtime/realtime_bridge.dart';
import 'package:flutter_lina/voice/training_speech.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'multi_exercise_day_test.dart'
    show FakeBridge, FakeMic, NoTts, Obs, StubProfile;

const _ex1 = PlannedExercise(
  name: '蝴蝶机夹胸',
  code: 'pec_fly_handle',
  sets: 1,
  reps: 10,
  restSeconds: 30,
);
const _ex2 = PlannedExercise(
  name: '哑铃侧平举',
  code: 'dumbbell_lateral_raise',
  sets: 1,
  reps: 10,
  restSeconds: 30,
);
const _ex3 = PlannedExercise(
  name: '坐姿推胸',
  code: 'seated_chest_press',
  sets: 1,
  reps: 10,
  restSeconds: 30,
);

void main() {
  late FakeBridge bridge;
  late EmbeddedSet? embedded;
  late MemoryService memory;

  CoachStarter starter() =>
      ({
        required action,
        required prompt,
        required facts,
        required link,
        bridgeOverride,
        tone,
        mic,
        machine,
      }) => CoachRuntime.start(
        action: action,
        prompt: prompt,
        facts: facts,
        link: link,
        bridgeOverride: bridge,
        mic: FakeMic(),
        machine: machine,
        localSpeech: TrainingSpeech(
          engine: NoTts(),
          cooldown: const Duration(milliseconds: 1500),
        ),
      );

  Future<void> pumpAsync(WidgetTester t) async {
    for (var i = 0; i < 20; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await t.pump();
    }
  }

  /// 走完准备阶段：机位引导 → 准备好了吗 → 3-2-1 倒计时 → guiding。
  Future<void> throughPrepare(WidgetTester t) async {
    await t.tap(find.text('开始摆放机位'));
    await pumpAsync(t);
    bridge.controller.add(const UserSpeechStart());
    bridge.controller.add(
      const ToolCallEvent(
        ToolCall(callId: 'go', name: 'confirm_ready', arguments: {}),
      ),
    );
    await pumpAsync(t);
    await t.pump(const Duration(seconds: 6));
    await t.pump();
  }

  /// 首页 -> 训练页（push），这样能验证真的退回首页。
  Future<void> open(
    WidgetTester t,
    List<PlannedExercise> list, {
    List<String>? modelCodes,
    CoachStarter? coach,
  }) async {
    t.view.physicalSize = const Size(900, 3200);
    t.view.devicePixelRatio = 2.0;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => SessionPage(
                    exercises: list,
                    exerciseModels: [
                      for (var i = 0; i < list.length; i++)
                        Exercise(
                          code: modelCodes?[i] ?? list[i].code,
                          name: list[i].name,
                        ),
                    ],
                    startCoach: coach ?? starter(),
                    memory: memory,
                    profileLoader: StubProfile(),
                    setBuilder: (context, hooks) {
                      embedded = hooks.embedded;
                      return const ColoredBox(color: Colors.black);
                    },
                  ),
                ),
              ),
              child: const Text('首页'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('首页'));
    await t.pumpAndSettle();
  }

  Future<void> endSet(WidgetTester t, int reps) async {
    embedded!.onCount(reps);
    embedded!.onSetStopped('user_stop', reps);
    await t.pump();
    bridge.controller.add(const CoachAudioStart('wrap'));
    bridge.controller.add(const CoachAudioEnd('wrap'));
    await pumpAsync(t);
  }

  setUp(() {
    // 快照同步会摸 SharedPreferences，提供内存替身，避免插件缺失异常。
    SharedPreferences.setMockInitialValues({});
    rootBundle.clear();
    memory = MemoryService(
      store: LocalMemoryStore(MemoryKeyValueStore()),
      userId: 'u1',
    );
    bridge = FakeBridge();
    embedded = null;
  });

  tearDown(() {
    TrainingActivity.inProgress.value = false;
    rootBundle.clear();
    unawaited(bridge.controller.close());
  });

  testWidgets('exit: close asks, 继续训练 stays, 退出 leaves', (t) async {
    await open(t, [_ex1]);
    await t.tap(find.text('看完了，摆放手机'));
    await pumpAsync(t);
    await throughPrepare(t);
    await t.tap(find.byIcon(Icons.close));
    await t.pumpAndSettle();
    expect(find.text('要退出今天的训练吗？'), findsOneWidget);

    await t.tap(find.text('继续训练'));
    await t.pumpAndSettle();
    expect(find.text('要退出今天的训练吗？'), findsNothing);
    expect(find.byType(SessionPage), findsOneWidget);
    expect(embedded, isNotNull, reason: 'still in the set');

    await t.tap(find.byIcon(Icons.close));
    await t.pumpAndSettle();
    await t.tap(find.text('退出'));
    await t.pumpAndSettle();
    expect(find.byType(SessionPage), findsNothing);
    expect(find.text('首页'), findsOneWidget);
  });

  testWidgets('exit: system back is intercepted and dialog does not stack', (
    t,
  ) async {
    await open(t, [_ex1]);
    await t.tap(find.text('看完了，摆放手机'));
    await pumpAsync(t);

    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byType(SessionPage), findsOneWidget);
    expect(find.text('要退出今天的训练吗？'), findsOneWidget);

    // 对话框开着时再按返回只是关掉对话框，不会退出，也不会叠第二个。
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('要退出今天的训练吗？'), findsNothing);
    expect(find.byType(SessionPage), findsOneWidget);

    // 关掉后可以再次弹出。
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('要退出今天的训练吗？'), findsOneWidget);
    await t.tap(find.text('继续训练'));
    await t.pumpAndSettle();
    expect(find.byType(SessionPage), findsOneWidget);
  });

  testWidgets('exit: done stage leaves without a dialog', (t) async {
    await open(t, [_ex1]);
    await t.tap(find.text('看完了，摆放手机'));
    await pumpAsync(t);
    await throughPrepare(t);
    embedded!.runtime()!.onSetStarted(_ex1.reps);
    await endSet(t, _ex1.reps);
    await t.tap(find.text('完成训练'));
    await t.pump();
    expect(find.text('今天的训练完成了'), findsOneWidget);

    await t.binding.handlePopRoute();
    await t.pump();
    expect(find.text('要退出今天的训练吗？'), findsNothing);
    // 她还在道别：返回等她说完再离开。
    bridge.controller.add(const CoachAudioStart('fw'));
    bridge.controller.add(const CoachAudioEnd('fw'));
    await pumpAsync(t);
    await t.pumpAndSettle();
    expect(find.byType(SessionPage), findsNothing);
  });

  testWidgets('switch failure: warns, no fake reconnect, recovers next', (
    t,
  ) async {
    // 页面没有注入识别配置的钩子；用模型 code 对不上任何识别动作来模拟
    // 第 2 个动作解析不出，第 1、3 个动作用真实 code。
    await open(
      t,
      [_ex1, _ex2, _ex3],
      modelCodes: [
        'pec_fly_handle',
        'no_such_action_code',
        'seated_chest_press',
      ],
    );
    await t.tap(find.text('看完了，摆放手机'));
    await pumpAsync(t);
    await throughPrepare(t);
    expect(find.text(kExerciseUnsupportedLabel), findsNothing);
    embedded!.runtime()!.onSetStarted(_ex1.reps);
    await endSet(t, _ex1.reps);
    await t.tap(find.text('下一个动作'));
    await t.pump();

    await t.tap(find.text('看完了，摆放手机'));
    await pumpAsync(t);
    await throughPrepare(t);
    expect(find.text(kExerciseUnsupportedLabel), findsOneWidget);
    expect(
      t.widget<Text>(find.byKey(const ValueKey('live-link'))).data,
      kExerciseUnsupportedLabel,
    );
    expect(find.text('Lumi 在线'), findsNothing);
    // 不支持的动作不显示“重新连接”。
    expect(find.text('重新连接'), findsNothing);

    expect(embedded!.autoStart, isFalse);
    await t.tap(find.text('跳过这个动作'));
    await t.pump();
    await t.tap(find.text('看完了，摆放手机'));
    await pumpAsync(t);
    await throughPrepare(t);
    expect(find.text(kExerciseUnsupportedLabel), findsNothing);
    final link = embedded!.runtime()!.link.value;
    expect(link, CoachLink.ready);
  });

  // ── 道别 ─────────────────────────────────────────────

  Iterable<Obs> farewells() =>
      bridge.observations.where((o) => o.text.contains('今天的训练全部结束了'));

  void call(String name, [Map<String, Object?> args = const {}]) =>
      bridge.controller.add(
        ToolCallEvent(ToolCall(callId: 'c-$name', name: name, arguments: args)),
      );

  Future<void> finishAllOneExercise(WidgetTester t) async {
    await open(t, [_ex1]);
    await t.tap(find.text('看完了，摆放手机'));
    await pumpAsync(t);
    await throughPrepare(t);
    embedded!.runtime()!.onSetStarted(_ex1.reps);
    await endSet(t, _ex1.reps);
    await t.tap(find.text('完成训练'));
    await pumpAsync(t);
  }

  testWidgets('training flag: on while the page lives, off when done', (
    t,
  ) async {
    expect(TrainingActivity.inProgress.value, isFalse);
    await open(t, [_ex1]);
    expect(TrainingActivity.inProgress.value, isTrue);
    await t.tap(find.text('看完了，摆放手机'));
    await pumpAsync(t);
    await throughPrepare(t);
    embedded!.runtime()!.onSetStarted(_ex1.reps);
    await endSet(t, _ex1.reps);
    expect(TrainingActivity.inProgress.value, isTrue);
    await t.tap(find.text('完成训练'));
    await pumpAsync(t);
    expect(find.text('今天的训练完成了'), findsOneWidget);
    expect(TrainingActivity.inProgress.value, isFalse, reason: '练完即清除');
    bridge.controller.add(const CoachAudioStart('fw'));
    bridge.controller.add(const CoachAudioEnd('fw'));
    await pumpAsync(t);
    await t.tap(find.text('完成'));
    await t.pumpAndSettle();
  });

  testWidgets('training flag: leaving mid-training clears it', (t) async {
    await open(t, [_ex1]);
    expect(TrainingActivity.inProgress.value, isTrue);
    await t.tap(find.byIcon(Icons.close));
    await t.pumpAndSettle();
    await t.tap(find.text('退出'));
    await t.pumpAndSettle();
    expect(find.byType(SessionPage), findsNothing);
    expect(TrainingActivity.inProgress.value, isFalse);
  });

  testWidgets('exit dialog confirmed while farewell plays waits for her', (
    t,
  ) async {
    await open(t, [_ex1, _ex2]);
    await t.tap(find.text('看完了，摆放手机'));
    await pumpAsync(t);
    // 对话框开着时，教练结束了今天的训练，开始道别。
    await t.tap(find.byIcon(Icons.close));
    await t.pumpAndSettle();
    expect(find.text('要退出今天的训练吗？'), findsOneWidget);
    call('end_session');
    await pumpAsync(t);
    bridge.controller.add(const UserTranscript('嗯，结束吧'));
    await pumpAsync(t);
    call('end_session');
    await pumpAsync(t);
    expect(farewells(), hasLength(1));
    bridge.controller.add(const CoachAudioStart('fw'));
    await pumpAsync(t);

    await t.tap(find.text('退出'));
    await t.pump();
    expect(find.byType(SessionPage), findsOneWidget, reason: '她还在说，不截断');
    bridge.controller.add(const CoachAudioEnd('fw'));
    await pumpAsync(t);
    await t.pumpAndSettle();
    expect(find.byType(SessionPage), findsNothing);
  });

  testWidgets('worker_timeout: set is voided, notice shown, no commit', (
    t,
  ) async {
    await open(t, [_ex1]);
    await t.tap(find.text('看完了，摆放手机'));
    await pumpAsync(t);
    await throughPrepare(t);
    embedded!.runtime()!.onSetStarted(_ex1.reps);
    embedded!.onCount(7);
    embedded!.onSetStopped('worker_timeout', 7);
    await pumpAsync(t);
    expect(find.byKey(const ValueKey('worker-timeout-notice')), findsOneWidget);
    expect(find.text('今天的训练完成了'), findsNothing);
    expect(find.text('下一个动作'), findsNothing);
    // 没有收尾夸奖。
    expect(
      bridge.observations.where((o) => o.text.contains('这一组结束')),
      isEmpty,
    );
    expect(find.byType(SessionPage), findsOneWidget);
  });

  testWidgets('farewell: sent once on normal finish, 完成 waits for her', (
    t,
  ) async {
    await finishAllOneExercise(t);
    expect(find.text('今天的训练完成了'), findsOneWidget);
    expect(farewells(), hasLength(1));
    expect(farewells().single.respond, isTrue);
    expect(farewells().single.text, contains('计划的组都做完了'));
    expect(farewells().single.text, contains('1个动作'));

    // 她开口说话：点完成不会打断，页面还在。
    bridge.controller.add(const CoachAudioStart('fw'));
    await pumpAsync(t);
    await t.tap(find.text('完成'));
    await t.tap(find.text('完成'));
    await pumpAsync(t);
    expect(find.byType(SessionPage), findsOneWidget);

    // 说完后离开，且没有再发第二条道别。
    bridge.controller.add(const CoachAudioEnd('fw'));
    await pumpAsync(t);
    await t.pumpAndSettle();
    expect(find.byType(SessionPage), findsNothing);
    expect(farewells(), hasLength(1));
  });

  testWidgets('farewell: never blocks forever, times out then leaves', (
    t,
  ) async {
    await finishAllOneExercise(t);
    expect(farewells(), hasLength(1));
    bridge.controller.add(const CoachAudioStart('fw'));
    await pumpAsync(t);
    await t.tap(find.text('完成'));
    await t.pump();
    expect(find.byType(SessionPage), findsOneWidget);
    await t.pump(const Duration(seconds: 9));
    await t.pumpAndSettle();
    expect(find.byType(SessionPage), findsNothing);
  });

  testWidgets('farewell: end_session sends it once with early flag', (
    t,
  ) async {
    await open(t, [_ex1, _ex2]);
    await t.tap(find.text('看完了，摆放手机'));
    await pumpAsync(t);
    call('end_session');
    await pumpAsync(t);
    bridge.controller.add(const UserTranscript('嗯，结束吧'));
    await pumpAsync(t);
    call('end_session');
    await pumpAsync(t);
    expect(find.text('今天的训练完成了'), findsOneWidget);
    expect(farewells(), hasLength(1));
    expect(farewells().single.text, contains('提前结束'));

    bridge.controller.add(const CoachAudioStart('fw'));
    bridge.controller.add(const CoachAudioEnd('fw'));
    await pumpAsync(t);
    await t.tap(find.text('完成'));
    await t.pumpAndSettle();
    expect(find.byType(SessionPage), findsNothing);
    expect(farewells(), hasLength(1));
  });

  testWidgets(
    'unavailable coach: does not auto-start and user can reconnect or leave',
    (t) async {
      await open(
        t,
        [_ex1],
        coach:
            ({
              required action,
              required prompt,
              required facts,
              required link,
              bridgeOverride,
              tone,
              mic,
              machine,
            }) async {
              link.value = CoachLink.unavailable;
              return null;
            },
      );
      await t.tap(find.text('看完了，摆放手机'));
      await pumpAsync(t);
      await throughPrepare(t);
      await t.pump(const Duration(seconds: 15));
      expect(embedded!.autoStart, isFalse);
      expect(find.byKey(const ValueKey('countdown-number')), findsNothing);
      expect(find.text('重新连接'), findsOneWidget);
      expect(farewells(), isEmpty);
      await t.tap(find.byIcon(Icons.close));
      await t.pumpAndSettle();
      await t.tap(find.text('退出'));
      await t.pumpAndSettle();
      expect(find.byType(SessionPage), findsNothing);
    },
  );

  testWidgets('weight: second exercise does not inherit the first weight', (
    t,
  ) async {
    await open(t, [_ex1, _ex2]);
    await t.tap(find.text('看完了，摆放手机'));
    await pumpAsync(t);
    await throughPrepare(t);
    // 重量在做组时报（askReady 会清掉上一个动作的重量）。
    call('adjust_weight', {'kg': 20});
    await pumpAsync(t);
    embedded!.runtime()!.onSetStarted(_ex1.reps);
    await endSet(t, _ex1.reps);
    await t.tap(find.text('下一个动作'));
    await t.pump();
    await t.tap(find.text('看完了，摆放手机'));
    await pumpAsync(t);
    await throughPrepare(t);
    embedded!.runtime()!.onSetStarted(_ex2.reps);
    await endSet(t, _ex2.reps);
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );

    final hist = (await t.runAsync(() => memory.raw()))!.history;
    final w1 = hist.where((h) => h.exerciseCode == 'pec_fly_handle');
    final w2 = hist.where((h) => h.exerciseCode == 'dumbbell_lateral_raise');
    expect(w1.single.weightKg, 20);
    expect(w2.single.weightKg, isNull);
  });
}
