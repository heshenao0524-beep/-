import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lina/coach/coach_runtime.dart';
import 'package:flutter_lina/coach/sdk_perception_adapter.dart';
import 'package:flutter_lina/coach/session_plan.dart';
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/memory/profile_loader.dart';
import 'package:flutter_lina/models/exercise.dart';
import 'package:flutter_lina/pages/counter/exercise_counter_screen.dart';
import 'package:flutter_lina/pages/session/session_page.dart';
import 'package:flutter_lina/voice/realtime/realtime_bridge.dart';
import 'package:flutter_lina/voice/training_speech.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class Obs {
  Obs(this.text, this.respond);
  final String text;
  final bool respond;
}

class FakeBridge implements RealtimeBridge {
  final controller = StreamController<BridgeEvent>.broadcast();
  final observations = <Obs>[];
  final toolResults = <String, Map<String, Object?>>{};
  final modes = <ListenMode>[];

  @override
  Stream<BridgeEvent> get events => controller.stream;
  @override
  Future<void> connect({
    required String systemPrompt,
    required List<ToolDef> tools,
  }) async {}
  @override
  Future<void> rollover(String systemPrompt) async {}
  @override
  void sendObservation(
    String text, {
    required bool respond,
    bool fromPage = false,
    ObservationPriority priority = ObservationPriority.normal,
    int? maxOutputTokens,
    DateTime? expiresAt,
    void Function(String responseId)? onPlaybackStart,
  }) {
    observations.add(Obs(text, respond));
    if (respond) onPlaybackStart?.call('fake-reply');
  }

  @override
  void cancelCurrentResponse() {}
  @override
  void setListenMode(ListenMode mode) => modes.add(mode);
  @override
  void sendToolResult(
    String callId,
    Map<String, Object?> result, {
    bool respond = true,
  }) {
    toolResults[callId] = result;
    toolReplies[callId] = respond;
  }

  final toolReplies = <String, bool>{};
  @override
  void pushMicAudio(Uint8List pcm16) {}
  @override
  Future<void> close() async {}
}

class FakeMic implements MicInput {
  @override
  Future<Stream<Uint8List>?> start() async =>
      StreamController<Uint8List>().stream;
  @override
  Future<void> dispose() async {}
}

/// 替身系统 TTS：立即完成，不碰平台通道。真实 FlutterTts 在测试里 stop()
/// 永远不返回，dispose 会留下 5 秒超时计时器，测试结束时被判挂起。
class NoTts implements TrainingSpeechEngine {
  @override
  Future<void> initialize() async {}
  @override
  Future<void> speak(String text) async {}
  @override
  Future<void> stop() async {}
}

const squat = PlannedExercise(
  name: '坐姿推胸',
  code: 'seated_chest_press',
  sets: 2,
  reps: 12,
  restSeconds: 45,
);

const oneSet = PlannedExercise(
  name: '坐姿推胸',
  code: 'seated_chest_press',
  sets: 1,
  reps: 12,
  restSeconds: 45,
);

/// 替身训练页：把回调挂到遥控器上，验证流程页点暂停时真的调用了它。
void ctrlHooks(
  EmbeddedSetController c, {
  required VoidCallback onPause,
  required VoidCallback onResume,
}) {
  c.attach(
    pause: onPause,
    resume: onResume,
    stop: (_) {},
    isPaused: () => false,
  );
}

/// 档案替身：不走后端。
class StubProfile implements ProfileLoader {
  StubProfile([this.profile = const UserProfile()]);
  final UserProfile profile;

  @override
  Future<UserProfile> load({String? fallbackNickname}) async => profile;
}

const _ex1 = PlannedExercise(
  name: '蝴蝶机夹胸',
  code: 'pec_fly_handle',
  sets: 2,
  reps: 12,
  restSeconds: 45,
);
const _ex2 = PlannedExercise(
  name: '哑铃侧平举',
  code: 'dumbbell_lateral_raise',
  sets: 2,
  reps: 10,
  restSeconds: 30,
);

void main() {
  late FakeBridge bridge;
  late EmbeddedSet? embedded;
  late List<String> started;
  late List<String> visited; // setBuilder 每次建组页时的动作 code
  late MemoryService memory;

  CoachStarter coachStarter() {
    return ({
      required action,
      required prompt,
      required facts,
      required link,
      bridgeOverride,
      tone,
      mic,
      machine,
    }) {
      started.add(facts.exerciseName);
      return CoachRuntime.start(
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
    };
  }

  Future<void> pumpAsync(WidgetTester t) async {
    for (var i = 0; i < 20; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await t.pump();
    }
  }

  Future<void> waitFor(WidgetTester t, bool Function() cond) async {
    for (var i = 0; i < 80 && !cond(); i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await t.pump();
    }
  }

  Future<void> endSet(WidgetTester t, int reps) async {
    embedded!.onCount(reps);
    embedded!.onSetStopped('user_stop', reps);
    await t.pump();
    bridge.controller.add(const CoachAudioStart('wrap'));
    bridge.controller.add(const CoachAudioEnd('wrap'));
    await pumpAsync(t);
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

  /// 下一组的 3-2-1 倒计时走完，进入 guiding。
  Future<void> throughCountdown(WidgetTester t) async {
    await t.pump();
    if (embedded?.runtime()?.machine.state.name == 'prepareReadyCheck') {
      bridge.controller.add(const UserSpeechStart());
      bridge.controller.add(
        const ToolCallEvent(
          ToolCall(callId: 'next-ready', name: 'confirm_ready', arguments: {}),
        ),
      );
      await pumpAsync(t);
    }
    await t.pump(const Duration(seconds: 6));
    await t.pump();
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
    started = [];
    visited = [];
  });

  tearDown(() {
    rootBundle.clear();
    unawaited(bridge.controller.close());
  });

  testWidgets('2 exercises x 2 sets run through to done with one coach', (
    t,
  ) async {
    t.view.physicalSize = const Size(900, 3200);
    t.view.devicePixelRatio = 2.0;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    const list = [_ex1, _ex2];
    await t.pumpWidget(
      MaterialApp(
        home: SessionPage(
          exercises: list,
          exerciseModels: [
            for (final e in list) Exercise(code: e.code, name: e.name),
          ],
          startCoach: coachStarter(),
          memory: memory,
          profileLoader: StubProfile(),
          setBuilder: (context, hooks) {
            embedded = hooks.embedded;
            if (visited.isEmpty || visited.last != hooks.exercise.code) {
              visited.add(hooks.exercise.code);
            }
            return const ColoredBox(color: Colors.black);
          },
        ),
      ),
    );

    CoachRuntime coach() => embedded!.runtime()!;
    final adapters = <Object>[];
    final phases = <String>[];

    for (var e = 0; e < list.length; e++) {
      expect(find.text('看完了，摆放手机'), findsOneWidget, reason: 'demo $e');
      expect(find.text('第 ${e + 1} / 2 个动作'), findsOneWidget);
      final obsBefore = bridge.observations.length;
      await t.tap(find.text('看完了，摆放手机'));
      await pumpAsync(t);
      await throughPrepare(t);
      await waitFor(t, () => bridge.observations.length > obsBefore);
      expect(
        bridge.observations.length,
        greaterThan(obsBefore),
        reason: 'coach asks ready when exercise $e starts',
      );
      expect(
        bridge.observations
            .skip(obsBefore)
            .any((o) => o.text.contains(list[e].name)),
        isTrue,
        reason: 'ready check names ${list[e].name}',
      );
      adapters.add(coach().adapter);

      for (var s = 0; s < list[e].sets; s++) {
        embedded!.runtime()!.onSetStarted(list[e].reps);
        phases.add('${e}_${s}_${coach().machine.state.name}');
        final last = e == list.length - 1 && s == list[e].sets - 1;
        await endSet(t, list[e].reps);
        if (last) {
          expect(find.text('完成训练'), findsOneWidget);
          await t.tap(find.text('完成训练'));
          await t.pump();
        } else if (s == list[e].sets - 1) {
          expect(find.text('下一个动作'), findsOneWidget);
          await t.tap(find.text('下一个动作'));
          await t.pump();
        } else {
          await t.tap(find.text('开始第 ${s + 2} 组'));
          await throughCountdown(t);
        }
      }
    }

    expect(find.text('今天的训练完成了'), findsOneWidget);
    expect(find.text('共 4 组，累计 44 次'), findsOneWidget);
    expect(visited, ['pec_fly_handle', 'dumbbell_lateral_raise']);
    expect(started, ['蝴蝶机夹胸'], reason: 'one coach connection for the day');
    expect(
      identical(adapters[0], adapters[1]),
      isFalse,
      reason: 'switchAction replaced the adapter for exercise 2',
    );
    // 两个真实动作的相位名不一样：夹胸是 CLOSING/OPENING，侧平举是 RAISING/LOWERING。
    // 换动作后教练用的必须是第二个动作自己的相位名，否则一次也报不出数。
    final first = adapters[0] as SdkPerceptionAdapter;
    final second = adapters[1] as SdkPerceptionAdapter;
    expect([first.effortPhase, first.returnPhase], ['CLOSING', 'OPENING']);
    expect([second.effortPhase, second.returnPhase], ['RAISING', 'LOWERING']);
    expect(phases.every((p) => p.endsWith('guiding')), isTrue, reason: '$phases');
    // 道别的等待计时器：让它走完，避免测试结束时还有挂起的计时器。
    await t.pump(const Duration(seconds: 9));
  });
}
