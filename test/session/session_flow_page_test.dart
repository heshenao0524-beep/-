import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_lina/coach/coach_link.dart';
import 'package:flutter_lina/coach/coach_prompts.dart';
import 'package:flutter_lina/coach/coach_runtime.dart';
import 'package:flutter_lina/coach/session_plan.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/memory/memory_models.dart';
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/memory/profile_loader.dart';
import 'package:flutter_lina/models/exercise.dart';
import 'package:flutter_lina/pages/counter/exercise_counter_screen.dart';
import 'package:flutter_lina/pages/session/session_page.dart';
import 'package:flutter_lina/voice/realtime/realtime_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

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
    ObservationPriority priority = ObservationPriority.normal,
    int? maxOutputTokens,
    DateTime? expiresAt,
  }) => observations.add(Obs(text, respond));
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

class NoMic implements MicInput {
  @override
  Future<Stream<Uint8List>?> start() async => null;
  @override
  Future<void> dispose() async {}
}

const _action = {
  'features': {
    'phase_labels': ['PUSHING', 'RETURNING'],
  },
};

const squat = PlannedExercise(
  name: '徒手深蹲',
  code: 'seated_chest_press',
  sets: 2,
  reps: 12,
  restSeconds: 45,
);

const oneSet = PlannedExercise(
  name: '徒手深蹲',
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

void main() {
  late FakeBridge bridge;
  late EmbeddedSet? embedded;
  late List<String> started;
  TrainingPromptInput? capturedPrompt;
  late MemoryService memory;
  late MemoryKeyValueStore memKv;
  var profile = const UserProfile();
  var fixedNow = Duration.zero;

  /// 流程页用的教练：连到假通道，不碰网络和录音。
  int attempts = 0;

  CoachStarter coachStarter() {
    return ({
      required action,
      required prompt,
      required facts,
      required link,
      transportFactory,
      bridgeOverride,
      tone,
      mic,
    }) {
      started.add(facts.exerciseName);
      capturedPrompt = prompt;
      return CoachRuntime.start(
        action: _action,
        prompt: prompt,
        facts: facts,
        link: link,
        bridgeOverride: bridge,
        mic: NoMic(),
      );
    };
  }

  Future<void> open(
    WidgetTester t, {
    List<PlannedExercise>? exercises,
    String? videoUrl,
    Widget Function(String url)? demoVideoBuilder,
  }) async {
    t.view.physicalSize = const Size(900, 3200);
    t.view.devicePixelRatio = 2.0;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    final list = exercises ?? const [squat];
    await t.pumpWidget(
      MaterialApp(
        home: SessionPage(
          exercises: list,
          exerciseModels: [
            for (final e in list)
              Exercise(code: e.code, name: e.name, videoUrl: videoUrl),
          ],
          demoVideoBuilder: demoVideoBuilder,
          startCoach: coachStarter(),
          memory: memory,
          profileLoader: StubProfile(profile),
          clock: () => fixedNow,
          setBuilder: (context, hooks) {
            embedded = hooks.embedded;
            return const ColoredBox(
              key: ValueKey('fake-camera'),
              color: Colors.black,
            );
          },
        ),
      ),
    );
  }

  /// 等真实的异步（读资源文件、建立连接）完成。
  Future<void> pumpAsync(WidgetTester t) async {
    for (var i = 0; i < 20; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await t.pump();
    }
  }

  /// 模拟他说了准备好（教练调用 start_set），训练页开始一组，教练进入“组中”。
  void cameraStartsSet(int target) {
    embedded!.runtime()?.onSetStarted(target);
  }

  Future<void> toSet(WidgetTester t) async {
    await t.tap(find.text('看完了，摆放手机'));
    await pumpAsync(t);
    // 读动作配置走资源包，需要真实异步；多等几轮直到教练连上。
    // 开场观察发出，说明教练已经建好并挂上了回调。
    for (var i = 0; i < 60 && bridge.observations.isEmpty; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await t.pump();
    }
  }

  /// 这一组有几次动作出了问题（教练把错误记给页面），不再算“做得很好”。
  void flawedReps(List<int> reps, {String error = '塌腕'}) {
    final session = embedded!.runtime()!.session;
    for (final r in reps) {
      session.onErrorRecorded?.call(error, r);
    }
  }

  /// 结束一组并让教练把收尾话说完，页面才会进复盘页。
  Future<void> endSetAndWrapUp(WidgetTester t, int reps) async {
    embedded!.onCount(reps);
    embedded!.onSetStopped('user_stop', reps);
    await t.pump();
    bridge.controller.add(const CoachAudioStart('wrap'));
    bridge.controller.add(const CoachAudioEnd('wrap'));
    await pumpAsync(t);
  }

  setUp(() {
    rootBundle.clear();
    memKv = MemoryKeyValueStore();
    memory = MemoryService(store: LocalMemoryStore(memKv), userId: 'u1');
    profile = const UserProfile();
    bridge = FakeBridge();
    fixedNow = Duration.zero;
    embedded = null;
    started = [];
    capturedPrompt = null;
    attempts = 0;
  });

  tearDown(() {
    rootBundle.clear();
    unawaited(bridge.controller.close());
  });

  testWidgets('starts on the demo page and the coach stays silent there', (
    t,
  ) async {
    await open(t);
    expect(find.text('看完了，摆放手机'), findsOneWidget);
    expect(find.text('徒手深蹲'), findsWidgets);
    expect(started, isEmpty, reason: '演示页不建立教练连接');
    expect(bridge.observations, isEmpty);
  });

  group('demo video address', () {
    setUp(() {
      dotenv.loadFromString(
        envString: 'LINA_API_BASE_URL=http://api.example.com',
      );
    });

    Future<String?> shownUrl(WidgetTester t, String? videoUrl) async {
      String? got;
      await open(
        t,
        videoUrl: videoUrl,
        demoVideoBuilder: (url) {
          got = url;
          return const SizedBox(key: ValueKey('demo-video'));
        },
      );
      return got;
    }

    testWidgets('a relative path from the backend gets the server address', (
      t,
    ) async {
      final url = await shownUrl(t, 'profile/upload/2026/11/02/a.mp4');
      expect(url, 'http://api.example.com/profile/upload/2026/11/02/a.mp4');
    });

    testWidgets('a path with a leading slash is joined once', (t) async {
      final url = await shownUrl(t, '/profile/upload/a.mp4');
      expect(url, 'http://api.example.com/profile/upload/a.mp4');
    });

    testWidgets('a full address is left alone', (t) async {
      final url = await shownUrl(t, 'https://cdn.example.com/a.mp4');
      expect(url, 'https://cdn.example.com/a.mp4');
    });

    testWidgets('no video means nothing to play', (t) async {
      final url = await shownUrl(t, null);
      expect(url, isNull);
      expect(find.text('看完了，摆放手机'), findsOneWidget);
    });
  });

  testWidgets('"看完了" starts the set, connects the coach and opens', (t) async {
    await open(t);
    await toSet(t);
    expect(find.byKey(const ValueKey('fake-camera')), findsOneWidget);
    expect(find.byKey(const ValueKey('live-reps')), findsOneWidget);
    expect(started, ['徒手深蹲']);
    expect(bridge.observations.single.text, contains('当天第一个动作：徒手深蹲'));
  });

  testWidgets('the count the camera reports shows on the overlay', (t) async {
    await open(t);
    await toSet(t);
    embedded!.onCount(7);
    await t.pump();
    expect(find.text('07'), findsOneWidget);
    expect(find.text('/ 12'), findsOneWidget);
  });

  testWidgets('the coach transcript becomes the bubble', (t) async {
    await open(t);
    await toSet(t);
    bridge.controller.add(const CoachTranscript('r1', '七，手腕立住'));
    await pumpAsync(t);
    expect(find.text('“七，手腕立住”'), findsOneWidget);
  });

  testWidgets('ending the set goes to the review page with the real numbers', (
    t,
  ) async {
    await open(t);
    await toSet(t);
    cameraStartsSet(12);
    flawedReps([2, 5, 8]);
    await endSetAndWrapUp(t, 12);
    expect(find.text('第 1 组完成 · 休息一下'), findsOneWidget);
    expect(find.text('12 / 12'), findsOneWidget);
    expect(find.text('00:45'), findsOneWidget);
    expect(find.text('开始第 2 组'), findsOneWidget);
  });

  testWidgets(
    'the coach is told the set ended and stays quiet during the rest',
    (t) async {
      await open(t);
      await toSet(t);
      await endSetAndWrapUp(t, 12);
      final runtime = bridge.modes;
      expect(runtime.last, ListenMode.intentOnly, reason: '复盘页只听意图');
    },
  );

  testWidgets(
    'the review page waits for the coach to finish the wrap-up line',
    (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      flawedReps([2, 5, 8]);
      embedded!.onCount(12);
      embedded!.onSetStopped('user_stop', 12);
      await t.pump();
      // 教练收尾话已经触发，但还没说完：仍停在做组页，教练没被打断。
      expect(find.byKey(const ValueKey('live-reps')), findsOneWidget);
      expect(find.text('第 1 组完成 · 休息一下'), findsNothing);
      expect(
        bridge.observations.where((o) => o.text.contains('一句收尾')),
        hasLength(1),
      );
      // 教练说完，才进复盘页。
      bridge.controller.add(const CoachAudioStart('r1'));
      bridge.controller.add(const CoachAudioEnd('r1'));
      await pumpAsync(t);
      expect(find.text('第 1 组完成 · 休息一下'), findsOneWidget);
    },
  );

  testWidgets('if the coach never speaks, the review page still opens', (
    t,
  ) async {
    await open(t);
    await toSet(t);
    cameraStartsSet(12);
    flawedReps([2, 5, 8]);
    await endSetAndWrapUp(t, 12);
    // 教练不可用或没说话：超时后也要进复盘页，不能卡住。
    await t.pump(const Duration(seconds: 6));
    await pumpAsync(t);
    expect(find.text('第 1 组完成 · 休息一下'), findsOneWidget);
  });

  group('starting a set: ready, countdown 3-2-1, then go', () {
    int goCalls = 0;

    Future<void> ready(WidgetTester t) async {
      await open(t);
      await toSet(t);
      goCalls = 0;
      embedded!.controller!.attachGo(() => goCalls++);
    }

    testWidgets('before the set the middle button says start, not pause', (
      t,
    ) async {
      await ready(t);
      expect(find.byKey(const ValueKey('live-start')), findsOneWidget);
      expect(find.byKey(const ValueKey('live-pause')), findsNothing);
    });

    testWidgets('tapping start counts down 3, 2, 1 and only then goes', (
      t,
    ) async {
      await ready(t);
      await t.tap(find.byKey(const ValueKey('live-start')));
      await t.pump();
      expect(find.text('3'), findsOneWidget);
      expect(goCalls, 0);
      await t.pump(const Duration(seconds: 1));
      expect(find.text('2'), findsOneWidget);
      await t.pump(const Duration(seconds: 1));
      expect(find.text('1'), findsOneWidget);
      expect(goCalls, 0);
      await t.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('countdown')), findsNothing);
      expect(goCalls, 1);
    });

    testWidgets('the coach calling start_set starts the same countdown', (
      t,
    ) async {
      await ready(t);
      bridge.controller.add(
        const ToolCallEvent(
          ToolCall(callId: 'go', name: 'start_set', arguments: {}),
        ),
      );
      await t.pump();
      await t.pump();
      expect(find.byKey(const ValueKey('countdown')), findsOneWidget);
    });

    testWidgets('tapping start twice does not run two countdowns', (t) async {
      await ready(t);
      await t.tap(find.byKey(const ValueKey('live-start')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('live-start')));
      await t.pump(const Duration(seconds: 1));
      bridge.controller.add(
        const ToolCallEvent(
          ToolCall(callId: 'go2', name: 'start_set', arguments: {}),
        ),
      );
      await t.pump();
      await t.pump(const Duration(seconds: 4));
      expect(goCalls, 1);
    });

    testWidgets(
      'the button stays a start button until the counter really started',
      (t) async {
        await ready(t);
        await t.tap(find.byKey(const ValueKey('live-start')));
        await t.pump(const Duration(seconds: 3));
        // 训练页收到 go，但还没认出人、没真正开始：按钮还是“开始”，不能消失。
        expect(find.byKey(const ValueKey('live-start')), findsOneWidget);
        embedded!.onStarted!();
        await t.pump();
        expect(find.byKey(const ValueKey('live-start')), findsNothing);
        expect(find.byKey(const ValueKey('live-pause')), findsOneWidget);
      },
    );
  });

  group('a very good set rests in place', () {
    testWidgets('no review page: dark rest screen with the countdown', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      await endSetAndWrapUp(t, 12);
      expect(find.byKey(const ValueKey('rest-in-place')), findsOneWidget);
      expect(find.text('本组复盘'), findsNothing);
      expect(find.text('12 / 12'), findsOneWidget);
      expect(find.textContaining('全程很稳'), findsNothing, reason: '只写成绩，不写评语');
      expect(find.text('00:45'), findsOneWidget);
    });

    testWidgets(
      'the wrap-up line tells the coach he does not need the review',
      (t) async {
        await open(t);
        await toSet(t);
        cameraStartsSet(12);
        embedded!.onCount(12);
        embedded!.onSetStopped('user_stop', 12);
        await t.pump();
        final wrap = bridge.observations.firstWhere(
          (o) => o.text.contains('一句收尾'),
        );
        expect(wrap.text, contains('不进复盘页'));
        expect(wrap.text, isNot(contains('做得很好')));
        expect(wrap.text, isNot(contains('去看手机上的复盘')));
      },
    );

    testWidgets('many problems still go to the review page', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      flawedReps([1, 2, 3, 4]);
      await endSetAndWrapUp(t, 12);
      expect(find.byKey(const ValueKey('rest-in-place')), findsNothing);
      expect(find.text('本组复盘'), findsOneWidget);
    });

    testWidgets('the next-set button works from there', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      await endSetAndWrapUp(t, 12);
      await t.tap(find.text('开始第 2 组'));
      await t.pump();
      expect(find.text('第 2 / 2 组'), findsOneWidget);
    });

    testWidgets(
      'the last set always shows the review page, which has the summary',
      (t) async {
        await open(t, exercises: const [oneSet]);
        await toSet(t);
        cameraStartsSet(12);
        await endSetAndWrapUp(t, 12);
        expect(find.byKey(const ValueKey('rest-in-place')), findsNothing);
        expect(find.text('完成训练'), findsOneWidget);
        // 告诉教练的页面去向也要和页面一致，不能说“留在训练画面”。
        final wrap = bridge.observations.firstWhere(
          (o) => o.text.contains('一句收尾'),
        );
        expect(wrap.text, contains('接下来：进复盘页'));
        expect(wrap.text, isNot(contains('不进复盘页')));
      },
    );
  });

  group('rest reminder', () {
    int reminders() =>
        bridge.observations.where((o) => o.text.contains('休息还剩')).length;

    Future<void> restFor(WidgetTester t, {bool flawed = false}) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      if (flawed) flawedReps([1, 2, 3, 4]);
      await endSetAndWrapUp(t, 12);
    }

    testWidgets(
      'the coach is quiet until 10 seconds remain, then says it once',
      (t) async {
        await restFor(t);
        fixedNow = const Duration(seconds: 20);
        await t.pump(const Duration(seconds: 1));
        expect(reminders(), 0, reason: '还剩 25 秒，教练安静');
        fixedNow = const Duration(seconds: 36);
        await t.pump(const Duration(seconds: 1));
        expect(reminders(), 1);
        fixedNow = const Duration(seconds: 40);
        await t.pump(const Duration(seconds: 1));
        expect(reminders(), 1, reason: '一次休息只提醒一次');
      },
    );

    testWidgets('the same reminder works on the review page', (t) async {
      await restFor(t, flawed: true);
      fixedNow = const Duration(seconds: 36);
      await t.pump(const Duration(seconds: 1));
      expect(reminders(), 1);
    });

    testWidgets('extending the rest waits for the new 10 seconds', (t) async {
      await restFor(t);
      fixedNow = const Duration(seconds: 36);
      await t.pump(const Duration(seconds: 1));
      expect(reminders(), 1);
      await t.tap(find.text('+ 再休息 30 秒'));
      await t.pump();
      fixedNow = const Duration(seconds: 40);
      await t.pump(const Duration(seconds: 1));
      expect(reminders(), 1, reason: '加了 30 秒，还早');
      fixedNow = const Duration(seconds: 66);
      await t.pump(const Duration(seconds: 1));
      expect(reminders(), 2, reason: '又到剩 10 秒，再提醒一次');
    });

    testWidgets('a rest that is already over does not get a reminder', (
      t,
    ) async {
      await restFor(t);
      fixedNow = const Duration(seconds: 50);
      await t.pump(const Duration(seconds: 1));
      expect(reminders(), 0);
    });
  });

  testWidgets('next set returns to the camera and the next-set button works', (
    t,
  ) async {
    await open(t);
    await toSet(t);
    await endSetAndWrapUp(t, 12);
    await t.tap(find.text('开始第 2 组'));
    await t.pump();
    expect(find.text('第 2 / 2 组'), findsOneWidget);
    expect(find.byKey(const ValueKey('fake-camera')), findsOneWidget);
  });

  group('entering the next set', () {
    /// 做完第 1 组，点“开始第 2 组”回到训练页。
    Future<void> intoSecondSet(WidgetTester t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      await endSetAndWrapUp(t, 12);
      await t.tap(find.text('开始第 2 组'));
      await t.pump();
    }

    testWidgets('the rest leaves the state machine in review', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      await endSetAndWrapUp(t, 12);
      expect(embedded!.runtime()!.machine.state, TrainingState.review);
    });

    testWidgets('going to the next set takes it back from review to ready', (
      t,
    ) async {
      await intoSecondSet(t);
      expect(embedded!.runtime()!.machine.state, TrainingState.ready);
    });

    testWidgets('seeing him in the second set gets a turn, as in the first', (
      t,
    ) async {
      await intoSecondSet(t);
      final before = bridge.observations.length;
      embedded!.onSeen?.call();
      final told = bridge.observations
          .skip(before)
          .where((o) => o.text.contains('看到他了'));
      expect(told, hasLength(1));
      expect(told.single.respond, isTrue);
    });

    testWidgets('the set number follows the page into the second set', (
      t,
    ) async {
      await intoSecondSet(t);
      final o = embedded!.runtime()!.session.orchestrator;
      expect(o.setIndex, 1, reason: '训练页还没开始数，组号等它确认');
      embedded!.onStarted?.call();
      expect(o.setIndex, 2);
      cameraStartsSet(12);
      await endSetAndWrapUp(t, 12);
      final wrap = bridge.observations.lastWhere(
        (o) => o.text.contains('一句收尾'),
      );
      expect(wrap.text, contains('第2组结束'));
      expect(wrap.text, isNot(contains('第1组结束')));
    });
  });

  testWidgets('finishing the last set gives a finish button and a summary', (
    t,
  ) async {
    await open(t);
    await toSet(t);
    await endSetAndWrapUp(t, 12);
    await t.tap(find.text('开始第 2 组'));
    await t.pump();
    await endSetAndWrapUp(t, 10);
    expect(find.text('完成训练'), findsOneWidget);
    await t.tap(find.text('完成训练'));
    await t.pump();
    expect(find.text('今天的训练完成了'), findsOneWidget);
    expect(find.text('共 2 组，累计 22 次'), findsOneWidget);
    // 道别的等待计时器：让它走完，避免测试结束时还有挂起的计时器。
    await t.pump(const Duration(seconds: 9));
  });

  testWidgets('moving to the next exercise returns to the demo page', (
    t,
  ) async {
    const second = PlannedExercise(
      name: '箭步蹲',
      code: 'flat_chest_press',
      sets: 1,
    );
    await open(
      t,
      exercises: const [
        PlannedExercise(name: '徒手深蹲', code: 'seated_chest_press', sets: 1),
        second,
      ],
    );
    await toSet(t);
    await endSetAndWrapUp(t, 12);
    expect(find.text('下一个动作'), findsOneWidget);
    await t.tap(find.text('下一个动作'));
    await t.pump();
    expect(find.text('看完了，摆放手机'), findsOneWidget);
    expect(find.text('第 2 / 2 个动作'), findsOneWidget);
  });

  group('memory reaches the coach', () {
    SetHistory last({String? error, double? kg = 17.5}) => SetHistory(
      date: DateTime.now().subtract(const Duration(days: 2)),
      exerciseCode: 'seated_chest_press',
      exerciseName: '徒手深蹲',
      setIndex: 1,
      reps: 10,
      targetReps: 12,
      weightKg: kg,
      mainError: error,
      errorCount: error == null ? 0 : 1,
    );

    testWidgets('the opening mentions last time, body status and the name', (
      t,
    ) async {
      profile = const UserProfile(nickname: '小雨', goal: '减脂', injuries: ['膝盖']);
      await memory.recordSet(last(error: '塌腕'));
      await memory.addBodyStatus('最近膝盖不舒服');
      await open(t);
      await toSet(t);
      final opening = bridge.observations.first.text;
      expect(opening, contains('他叫小雨'));
      expect(opening, contains('上次的情况：'));
      expect(opening, contains('重量17.5公斤'));
      expect(opening, contains('塌腕出现在1组'));
      expect(opening, contains('他最近说过：最近膝盖不舒服'));
    });

    testWidgets('the prompt carries preferences, injuries and goal', (t) async {
      profile = const UserProfile(nickname: '小雨', goal: '减脂', injuries: ['膝盖']);
      await memory.addPreference('组中少说点');
      await memory.addBodyStatus('最近膝盖不舒服');
      await open(t);
      await toSet(t);
      final text = buildTrainingPrompt(capturedPrompt!);
      expect(text, contains('小雨'));
      expect(text, contains('减脂'));
      expect(text, contains('伤病史：膝盖'));
      expect(text, contains('组中少说点'));
      expect(text, contains('最近膝盖不舒服'));
    });

    testWidgets('with memory off the coach hears nothing about the past', (
      t,
    ) async {
      profile = const UserProfile(nickname: '小雨');
      await memory.recordSet(last(error: '塌腕'));
      await memory.addBodyStatus('最近膝盖不舒服');
      await memory.setEnabled(false);
      await open(t);
      await toSet(t);
      final opening = bridge.observations.first.text;
      expect(opening, isNot(contains('上次')));
      expect(opening, isNot(contains('膝盖')));
      expect(opening, isNot(contains('第一次使用')), reason: '关着记忆也不做首次引导');
      expect(opening, contains('他叫小雨'), reason: '档案不是记忆');
    });

    testWidgets('a brand new user gets the first-time hint', (t) async {
      await open(t);
      await toSet(t);
      expect(bridge.observations.first.text, contains('第一次使用'));
    });

    testWidgets('a returning user does not', (t) async {
      await memory.recordSet(last());
      await open(t);
      await toSet(t);
      expect(bridge.observations.first.text, isNot(contains('第一次使用')));
    });

    testWidgets('what the coach is asked to remember is saved', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      bridge.controller.add(
        ToolCallEvent(
          const ToolCall(
            callId: 'p1',
            name: 'save_preference',
            arguments: {'text': '组中少说点'},
          ),
        ),
      );
      bridge.controller.add(
        ToolCallEvent(
          const ToolCall(
            callId: 'b1',
            name: 'save_body_status',
            arguments: {'text': '最近肩膀有点酸'},
          ),
        ),
      );
      await pumpAsync(t);
      final snap = await memory.snapshot();
      expect(snap.preferences, ['组中少说点']);
      expect(snap.bodyStatus.single, startsWith('最近肩膀有点酸'));
      expect(bridge.toolReplies['p1'], isFalse, reason: '保存不打断训练');
    });

    testWidgets('with no user the coach is told nothing was saved', (t) async {
      memory = MemoryService(store: LocalMemoryStore(memKv), userId: '');
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      bridge.controller.add(
        ToolCallEvent(
          const ToolCall(
            callId: 'p1',
            name: 'save_preference',
            arguments: {'text': '组中少说点'},
          ),
        ),
      );
      await pumpAsync(t);
      expect(bridge.toolResults['p1'], containsPair('ok', false));
    });

    testWidgets('with memory off the coach is told it could not save', (
      t,
    ) async {
      await memory.setEnabled(false);
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      bridge.controller.add(
        ToolCallEvent(
          const ToolCall(
            callId: 'p1',
            name: 'save_preference',
            arguments: {'text': '组中少说点'},
          ),
        ),
      );
      await pumpAsync(t);
      await memory.setEnabled(true);
      expect((await memory.snapshot()).preferences, isEmpty);
    });
  });

  group('writing memory back', () {
    Future<List<SetHistory>> history() async =>
        (await LocalMemoryStore(memKv).load('u1')).history;
    Future<List<SessionSummary>> summaries() async =>
        (await LocalMemoryStore(memKv).load('u1')).summaries;

    testWidgets('each finished set is recorded with its real numbers', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      await endSetAndWrapUp(t, 10);
      await pumpAsync(t);
      final h = await history();
      expect(h, hasLength(1));
      expect(h.single.exerciseCode, 'seated_chest_press');
      expect(h.single.reps, 10);
      expect(h.single.targetReps, 12);
      expect(h.single.setIndex, 1);
    });

    testWidgets('a set with no reps is not recorded', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      await endSetAndWrapUp(t, 0);
      await pumpAsync(t);
      expect(await history(), isEmpty);
    });

    testWidgets(
      'finishing the training saves one summary and the first-time flag',
      (t) async {
        await open(t);
        await toSet(t);
        cameraStartsSet(12);
        await endSetAndWrapUp(t, 12);
        await t.tap(find.text('开始第 2 组'));
        await t.pump();
        cameraStartsSet(12);
        await endSetAndWrapUp(t, 12);
        await t.tap(find.text('完成训练'));
        await pumpAsync(t);
        final sums = await summaries();
        expect(sums, hasLength(1));
        expect(sums.single.text, '徒手深蹲做了2组');
        expect(sums.single.source, MemorySource.training);
        expect((await memory.snapshot()).firstTimeUser, isFalse);
        // 道别的等待计时器：让它走完。
        await t.pump(const Duration(seconds: 9));
      },
    );

    testWidgets('leaving half way still records what was done', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      await endSetAndWrapUp(t, 12); // 只做完第 1 组（共 2 组）
      await t.pumpWidget(const SizedBox()); // 退出页面
      await pumpAsync(t);
      final sums = await summaries();
      expect(sums, hasLength(1));
      expect(sums.single.text, contains('没有做完'));
    });

    testWidgets('leaving without doing anything writes no summary', (t) async {
      await open(t);
      await t.pumpWidget(const SizedBox());
      await pumpAsync(t);
      expect(await summaries(), isEmpty);
      expect(
        (await memory.snapshot()).firstTimeUser,
        isTrue,
        reason: '什么都没练，下次仍算第一次',
      );
    });

    testWidgets(
      'having trained once is remembered even if only the flag survives',
      (t) async {
        await open(t);
        await toSet(t);
        cameraStartsSet(12);
        await endSetAndWrapUp(t, 12);
        await t.pumpWidget(const SizedBox());
        await pumpAsync(t);
        // 把历史和摘要抹掉，只看“已经带他过过首次引导”这一个标记。
        final m = await LocalMemoryStore(memKv).load('u1');
        await LocalMemoryStore(
          memKv,
        ).save('u1', UserMemory(firstTimeDone: m.firstTimeDone));
        expect(m.firstTimeDone, isTrue);
        expect(
          (await MemoryService(
            store: LocalMemoryStore(memKv),
            userId: 'u1',
          ).snapshot()).firstTimeUser,
          isFalse,
        );
      },
    );

    testWidgets('the summary is written only once', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      await endSetAndWrapUp(t, 12);
      await t.tap(find.text('开始第 2 组'));
      await t.pump();
      cameraStartsSet(12);
      await endSetAndWrapUp(t, 12);
      await t.tap(find.text('完成训练'));
      await pumpAsync(t);
      await t.pumpWidget(const SizedBox()); // 完成后再退出
      await pumpAsync(t);
      expect(await summaries(), hasLength(1));
    });

    testWidgets('with memory off nothing is written', (t) async {
      await memory.setEnabled(false);
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      await endSetAndWrapUp(t, 12);
      await t.pumpWidget(const SizedBox());
      await pumpAsync(t);
      await memory.setEnabled(true);
      expect(await history(), isEmpty);
      expect(await summaries(), isEmpty);
    });

    testWidgets('the next session opens with what this one wrote', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      await endSetAndWrapUp(t, 12);
      await t.pumpWidget(const SizedBox());
      await pumpAsync(t);

      // 第二次训练：同一个人、同一个存储。
      bridge = FakeBridge();
      await open(t);
      await toSet(t);
      final opening = bridge.observations.first.text;
      expect(opening, contains('上次的情况：'));
      expect(opening, contains('做了1组，每组12次'));
      expect(opening, isNot(contains('第一次使用')));
    });
  });

  group('pause and continue', () {
    testWidgets('the pause button pauses recognition, not just the coach', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      await t.pump();
      final ctrl = embedded!.controller!;
      var paused = 0, resumed = 0;
      // 替身训练页把遥控器挂上，页面点暂停时应该调用它。
      ctrlHooks(ctrl, onPause: () => paused++, onResume: () => resumed++);
      await t.tap(find.byKey(const ValueKey('live-pause')));
      await t.pump();
      expect(paused, 1);
      await t.tap(find.byKey(const ValueKey('live-pause')));
      await t.pump();
      expect(resumed, 1);
    });

    testWidgets(
      'continuing from the forced review starts counting at the stopped rep',
      (t) async {
        await open(t);
        await toSet(t);
        cameraStartsSet(12);
        bridge.controller.add(
          ToolCallEvent(
            const ToolCall(callId: 'c-r', name: 'start_review', arguments: {}),
          ),
        );
        await pumpAsync(t);
        embedded!.onCount(9);
        embedded!.onSetStopped('review', 9);
        await t.pump();
        expect(find.text('训练已暂停'), findsOneWidget);
        await t.tap(find.text('继续训练'));
        await t.pump();
        // 新的训练页从第 9 次起数，不是从 0。
        expect(embedded!.startFromRep, 9);
        expect(find.text('09'), findsOneWidget);
      },
    );

    testWidgets('restarting the set counts from zero again', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      bridge.controller.add(
        ToolCallEvent(
          const ToolCall(callId: 'c-r', name: 'start_review', arguments: {}),
        ),
      );
      await pumpAsync(t);
      embedded!.onSetStopped('review', 9);
      await t.pump();
      await t.tap(find.text('重新训练'));
      await t.pump();
      expect(embedded!.startFromRep, 0);
      expect(find.text('00'), findsOneWidget);
    });

    testWidgets('a forced-review set is marked in its result', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      bridge.controller.add(
        ToolCallEvent(
          const ToolCall(callId: 'c-r', name: 'start_review', arguments: {}),
        ),
      );
      await pumpAsync(t);
      embedded!.onSetStopped('review', 9);
      await t.pump();
      await t.tap(find.text('继续训练'));
      await t.pump();
      await endSetAndWrapUp(t, 12);
      expect(find.text('第 1 组完成 · 休息一下'), findsOneWidget);
    });
  });

  group('forced review waits for the coach to finish speaking', () {
    void startReview() => bridge.controller.add(
      const ToolCallEvent(
        ToolCall(callId: 'c-r', name: 'start_review', arguments: {}),
      ),
    );

    /// 用替身接住“停止识别”的遥控，返回收到的停止原因。
    Future<List<String>> watchStops(WidgetTester t) async {
      final stops = <String>[];
      embedded!.controller!.attach(
        pause: () {},
        resume: () {},
        stop: stops.add,
        isPaused: () => false,
      );
      return stops;
    }

    testWidgets('recognition keeps running while the coach is still talking', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      final stops = await watchStops(t);
      startReview();
      await pumpAsync(t);
      bridge.controller.add(const CoachAudioStart('r1'));
      await t.pump(const Duration(seconds: 6));
      expect(stops, isEmpty, reason: '教练还在说，不能停');
    });

    testWidgets('it stops as soon as the coach finishes', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      final stops = await watchStops(t);
      startReview();
      await pumpAsync(t);
      bridge.controller.add(const CoachAudioStart('r1'));
      await t.pump(const Duration(seconds: 2));
      expect(stops, isEmpty);
      bridge.controller.add(const CoachAudioEnd('r1'));
      await t.pump();
      expect(stops, ['review']);
    });

    testWidgets('a longer line is not cut off at three seconds', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      final stops = await watchStops(t);
      startReview();
      await pumpAsync(t);
      bridge.controller.add(const CoachAudioStart('r1'));
      await t.pump(const Duration(seconds: 5));
      expect(stops, isEmpty);
      bridge.controller.add(const CoachAudioEnd('r1'));
      await t.pump();
      expect(stops, ['review']);
    });

    testWidgets('if the coach never speaks it still stops after a short wait', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      final stops = await watchStops(t);
      startReview();
      await pumpAsync(t);
      await t.pump(const Duration(seconds: 2));
      expect(stops, isEmpty);
      await t.pump(const Duration(seconds: 2));
      expect(stops, ['review']);
    });

    testWidgets('a line that never ends is capped', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      final stops = await watchStops(t);
      startReview();
      await pumpAsync(t);
      bridge.controller.add(const CoachAudioStart('r1'));
      await t.pump(const Duration(seconds: 9));
      expect(stops, ['review']);
    });

    testWidgets('the end of an earlier count does not stop it early', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      final stops = await watchStops(t);
      startReview();
      await pumpAsync(t);
      // 这时到达的是上一次报数的结束，教练还没开始说“停下”。
      bridge.controller.add(const CoachAudioEnd('count'));
      await t.pump();
      expect(stops, isEmpty);
    });

    testWidgets('a pending stop never reaches the next set', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      startReview();
      await pumpAsync(t);
      // 教练还没说完，用户已经停下并进了动作暂停页，选择“重新训练”开始新的一组。
      embedded!.onSetStopped('user_stop', 9);
      await t.pump();
      await t.tap(find.text('重新训练'));
      await t.pump();
      final stops = await watchStops(t);
      // 这时旧的“教练说完”到达：不应该去停新的一组。
      bridge.controller.add(const CoachAudioStart('old'));
      bridge.controller.add(const CoachAudioEnd('old'));
      await t.pump(const Duration(seconds: 10));
      expect(stops, isEmpty, reason: '新的一组不能被上一组的等待停掉');
    });
  });

  group('target reached', () {
    testWidgets(
      'reaching the target reports a stop with reason target_reached',
      (t) async {
        await open(t);
        await toSet(t);
        cameraStartsSet(12);
        flawedReps([2, 5, 8]);
        embedded!.onCount(12);
        embedded!.onSetStopped('target_reached', 12);
        await t.pump();
        bridge.controller.add(const CoachAudioStart('w'));
        bridge.controller.add(const CoachAudioEnd('w'));
        await pumpAsync(t);
        expect(find.text('第 1 组完成 · 休息一下'), findsOneWidget);
        expect(find.text('12 / 12'), findsOneWidget);
      },
    );

    testWidgets(
      'a set that reached its target is not marked as stopped early',
      (t) async {
        await open(t);
        await toSet(t);
        cameraStartsSet(12);
        embedded!.onSetStopped('target_reached', 12);
        await t.pump();
        bridge.controller.add(const CoachAudioStart('w'));
        bridge.controller.add(const CoachAudioEnd('w'));
        await pumpAsync(t);
        expect(find.text('这一组提前结束了'), findsNothing);
      },
    );

    testWidgets('stopping short of the target is marked as stopped early', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      await endSetAndWrapUp(t, 8);
      expect(find.text('这一组提前结束了'), findsOneWidget);
    });
  });

  group('coach tools drive the pages', () {
    void call(String name, [Map<String, Object?> args = const {}]) =>
        bridge.controller.add(
          ToolCallEvent(
            ToolCall(callId: 'c-$name', name: name, arguments: args),
          ),
        );

    testWidgets(
      'start_review makes the next stop open the forced review page',
      (t) async {
        await open(t);
        await toSet(t);
        cameraStartsSet(12);
        embedded!.onCount(9);
        call('start_review');
        await pumpAsync(t);
        expect(bridge.toolResults['c-start_review'], {'ok': true});
        embedded!.onSetStopped('review', 9);
        await t.pump();
        expect(find.text('训练已暂停'), findsOneWidget);
        expect(find.text('从第 9 次继续，还有 3 次'), findsOneWidget);
      },
    );

    testWidgets('a second start_review in the same set is refused', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      call('start_review');
      await pumpAsync(t);
      expect(bridge.toolResults['c-start_review'], {'ok': true});
      bridge.toolResults.clear();
      call('start_review');
      await pumpAsync(t);
      expect(bridge.toolResults['c-start_review']!['ok'], false);
    });

    testWidgets('continuing from the forced review returns to the camera', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      call('start_review');
      await pumpAsync(t);
      embedded!.onCount(9);
      embedded!.onSetStopped('review', 9);
      await t.pump();
      await t.tap(find.text('继续训练'));
      await t.pump();
      expect(find.byKey(const ValueKey('fake-camera')), findsOneWidget);
    });

    testWidgets('restarting from the forced review does not record the set', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      call('start_review');
      await pumpAsync(t);
      embedded!.onSetStopped('review', 9);
      await t.pump();
      await t.tap(find.text('重新训练'));
      await t.pump();
      expect(find.byKey(const ValueKey('fake-camera')), findsOneWidget);
      expect(find.text('第 1 / 2 组'), findsOneWidget);
    });

    testWidgets('set_rest_time lengthens the rest', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      flawedReps([2, 5, 8]);
      call('set_rest_time', {'seconds': 90});
      await pumpAsync(t);
      expect(bridge.toolResults['c-set_rest_time'], {'ok': true, 'total': 90});
      await endSetAndWrapUp(t, 12);
      expect(find.text('/ 90s'), findsOneWidget);
    });

    testWidgets('a shorter rest is refused, and the coach is told why', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      flawedReps([2, 5, 8]);
      call('set_rest_time', {'seconds': 30});
      await pumpAsync(t);
      final r = bridge.toolResults['c-set_rest_time']!;
      expect(r['ok'], false);
      expect(r['reason'], contains('只能调长'));
      await endSetAndWrapUp(t, 12);
      expect(find.text('/ 45s'), findsOneWidget, reason: '没有改');
    });

    testWidgets('"give me another half minute" adds to the rest', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      flawedReps([2, 5, 8]);
      await endSetAndWrapUp(t, 12);
      expect(find.text('/ 45s'), findsOneWidget);
      call('set_rest_time', {'extra_seconds': 30});
      await pumpAsync(t);
      expect(bridge.toolResults['c-set_rest_time'], {'ok': true, 'total': 75});
      expect(find.text('/ 75s'), findsOneWidget);
      call('set_rest_time', {'extra_seconds': 30});
      await pumpAsync(t);
      expect(find.text('/ 105s'), findsOneWidget, reason: '再加一次就再加');
    });

    testWidgets('extra rest asked for during the set is there when it ends', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      flawedReps([2, 5, 8]);
      call('set_rest_time', {'extra_seconds': 30});
      await pumpAsync(t);
      expect(bridge.toolResults['c-set_rest_time']!['ok'], true);
      await endSetAndWrapUp(t, 12);
      expect(find.text('/ 75s'), findsOneWidget);
    });

    testWidgets('finish_training waits for him to say yes', (t) async {
      await open(t);
      await toSet(t);
      call('finish_training', {'early': true});
      await pumpAsync(t);
      final first = bridge.toolResults['c-finish_training']!;
      expect(first['ok'], false);
      expect(first['reason'], contains('确认'));
      expect(find.text('今天的训练完成了'), findsNothing);

      // 他回答之后再调用，才执行。
      bridge.controller.add(const UserTranscript('嗯，结束吧'));
      await pumpAsync(t);
      call('finish_training', {'early': true});
      await pumpAsync(t);
      expect(bridge.toolResults['c-finish_training'], {'ok': true});
      expect(find.text('今天的训练完成了'), findsOneWidget);
      // 道别的等待计时器：让它走完，避免测试结束时还有挂起的计时器。
      await t.pump(const Duration(seconds: 9));
    });

    testWidgets('asking twice in a row without an answer is still not a yes', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      call('finish_training');
      await pumpAsync(t);
      call('finish_training');
      await pumpAsync(t);
      expect(bridge.toolResults['c-finish_training']!['ok'], false);
      expect(find.text('今天的训练完成了'), findsNothing);
    });

    testWidgets(
      'end_set stops the camera, and the page then wraps the set up',
      (t) async {
        await open(t);
        await toSet(t);
        cameraStartsSet(12);
        final stops = <String>[];
        embedded!.controller!.attach(
          pause: () {},
          resume: () {},
          stop: stops.add,
          isPaused: () => false,
        );
        embedded!.onCount(9);
        embedded!.runtime()!.session.orchestrator.repCount = 9;
        call('end_set');
        await pumpAsync(t);
        expect(stops, ['coach_end']);
        expect(bridge.toolResults['c-end_set']!['ok'], true);
        expect(
          bridge.toolReplies['c-end_set'],
          false,
          reason: '收尾由“一组结束”的观察触发，不另说一句',
        );
        // 训练页停下后回报原因，页面照常走一组结束。
        embedded!.onSetStopped('coach_end', 9);
        await t.pump();
        final wrap = bridge.observations.firstWhere(
          (o) => o.text.contains('一句收尾'),
        );
        expect(wrap.text, contains('完成9次'));
        expect(
          embedded!.runtime()!.machine.state,
          TrainingState.setEnd,
          reason: '页面和教练这边一起到了“一组结束”',
        );
      },
    );

    testWidgets(
      '"you counted wrong" changes the count on screen and for the coach',
      (t) async {
        await open(t);
        await toSet(t);
        cameraStartsSet(12);
        final counts = <int>[];
        embedded!.controller!.attachSetCount((n) {
          counts.add(n);
          return true;
        });
        embedded!.runtime()!.session.orchestrator.repCount = 8;
        call('correct_rep_count', {'count': 7});
        await pumpAsync(t);
        expect(bridge.toolResults['c-correct_rep_count'], {
          'ok': true,
          'count': 7,
        });
        expect(counts, [7], reason: '训练页的屏幕和记录要跟着改');
        expect(embedded!.runtime()!.session.orchestrator.repCount, 7);
      },
    );

    testWidgets('"pause" then "you counted wrong" is the natural order', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      await t.pump();
      final counts = <int>[];
      embedded!.controller!.attach(
        pause: () {},
        resume: () {},
        stop: (_) {},
        isPaused: () => false,
      );
      embedded!.controller!.attachSetCount((n) {
        counts.add(n);
        return true;
      });
      await t.tap(find.byKey(const ValueKey('live-pause')));
      await t.pump();
      expect(embedded!.runtime()!.machine.state, TrainingState.paused);
      call('correct_rep_count', {'count': 3});
      await pumpAsync(t);
      expect(bridge.toolResults['c-correct_rep_count'], {
        'ok': true,
        'count': 3,
      });
      expect(counts, [3]);
    });

    testWidgets(
      'a set that already ended cannot be corrected, and he is told',
      (t) async {
        await open(t);
        await toSet(t);
        cameraStartsSet(12);
        embedded!.onCount(12);
        embedded!.onSetStopped('user_stop', 12);
        await t.pump();
        call('correct_rep_count', {'count': 11});
        await pumpAsync(t);
        final r = bridge.toolResults['c-correct_rep_count']!;
        expect(r['ok'], false);
        expect(r['reason'], contains('已经结束'));
      },
    );

    testWidgets('the same-error run is shown while it lasts, then it goes', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      embedded!.onCount(5);
      flawedReps([3, 4, 5]);
      await t.pump();
      expect(find.text('同类错误连续 3 次'), findsOneWidget);
      embedded!.onCount(9); // 后面几次都做对了：他改过来了
      await t.pump();
      expect(find.byKey(const ValueKey('live-consecutive')), findsNothing);
    });

    testWidgets('the review page after a flawed set has no advice block', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      flawedReps([2, 5, 8]);
      await endSetAndWrapUp(t, 12);
      expect(find.text('塌腕出现 3 次'), findsOneWidget);
      // 本地拼的“下一组只关注…”不再出现：怎么练下一组由教练说。
      expect(find.text('下一组，只关注这一点'), findsNothing);
      expect(find.textContaining('做稳'), findsNothing);
    });

    testWidgets('pausing is refused where nothing is running, not faked', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      flawedReps([2, 5, 8]);
      await endSetAndWrapUp(t, 12); // 现在在复盘页休息
      call('pause_training');
      await pumpAsync(t);
      final r = bridge.toolResults['c-pause_training']!;
      expect(r['ok'], false);
      expect(
        bridge.toolReplies['c-pause_training'],
        true,
        reason: '没做成的，休息里也要让教练告诉他',
      );
      expect(
        embedded!.runtime()!.machine.state,
        isNot(TrainingState.paused),
        reason: '状态机不能停在暂停，不然之后开始下一组也开不了',
      );
    });

    testWidgets('pausing before the set has started is refused', (t) async {
      await open(t);
      await toSet(t);
      call('pause_training');
      await pumpAsync(t);
      expect(bridge.toolResults['c-pause_training']!['ok'], false);
      expect(embedded!.runtime()!.machine.state, isNot(TrainingState.paused));
    });

    testWidgets('"continue" works when the system stopped recognition', (
      t,
    ) async {
      // 切到后台再回来：识别被停了，状态机还是组中。
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      var resumed = 0;
      var stalled = true;
      embedded!.controller!.attach(
        pause: () {},
        resume: () {
          resumed++;
          stalled = false;
        },
        stop: (_) {},
        isPaused: () => stalled,
      );
      call('start_set');
      await pumpAsync(t);
      expect(bridge.toolResults['c-start_set'], {'ok': true});
      expect(resumed, 1);
      expect(embedded!.runtime()!.machine.state, TrainingState.inSet);
    });

    testWidgets('ending the set while paused still wraps the set up', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      await t.pump();
      ctrlHooks(embedded!.controller!, onPause: () {}, onResume: () {});
      await t.tap(find.byKey(const ValueKey('live-pause')));
      await t.pump();
      expect(embedded!.runtime()!.machine.state, TrainingState.paused);
      embedded!.onCount(9);
      await t.tap(find.byKey(const ValueKey('live-endset')));
      await t.pump();
      final wrap = bridge.observations.where((o) => o.text.contains('一句收尾'));
      expect(wrap, isNotEmpty, reason: '暂停着点结束，教练也要收到一组结束');
      expect(embedded!.runtime()!.machine.state, TrainingState.setEnd);
    });

    testWidgets('end_set while paused says to continue first', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      ctrlHooks(embedded!.controller!, onPause: () {}, onResume: () {});
      call('pause_training');
      await pumpAsync(t);
      call('end_set');
      await pumpAsync(t);
      final r = bridge.toolResults['c-end_set']!;
      expect(r['ok'], false);
      expect(r['reason'], contains('先继续'));
    });

    testWidgets('a refusal in the rest page is spoken, not swallowed', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      flawedReps([2, 5, 8]);
      await endSetAndWrapUp(t, 12);
      call('resume_training');
      await pumpAsync(t);
      expect(bridge.toolResults['c-resume_training']!['ok'], false);
      expect(bridge.toolReplies['c-resume_training'], true);
    });

    testWidgets('finish_training: a safety word is not his yes', (t) async {
      await open(t);
      await toSet(t);
      call('finish_training');
      await pumpAsync(t);
      bridge.controller.add(const UserTranscript('我膝盖好疼'));
      await pumpAsync(t);
      call('finish_training');
      await pumpAsync(t);
      expect(bridge.toolResults['c-finish_training']!['ok'], false);
      expect(find.text('今天的训练完成了'), findsNothing);
    });

    testWidgets('finish_training: a change of stage cancels the question', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      call('finish_training');
      await pumpAsync(t);
      bridge.controller.add(const UserTranscript('等一下'));
      await pumpAsync(t);
      // 这一组结束了：之前的提问不再算数，要重新问。
      embedded!.onCount(12);
      embedded!.onSetStopped('user_stop', 12);
      await t.pump();
      call('finish_training');
      await pumpAsync(t);
      expect(bridge.toolResults['c-finish_training']!['ok'], false);
    });

    testWidgets('finishing mid-set keeps the reps done so far', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      embedded!.onCount(9);
      call('finish_training');
      await pumpAsync(t);
      bridge.controller.add(const UserTranscript('结束吧'));
      await pumpAsync(t);
      call('finish_training');
      await pumpAsync(t);
      expect(find.text('今天的训练完成了'), findsOneWidget);
      expect(
        find.text('共 1 组，累计 9 次'),
        findsOneWidget,
        reason: '做到一半的 9 次要算进去',
      );
      // 道别的等待计时器：让它走完，避免测试结束时还有挂起的计时器。
      await t.pump(const Duration(seconds: 9));
    });

    testWidgets('a corrected count also drops the page\'s own later errors', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      embedded!.controller!.attachSetCount((_) => true);
      embedded!.onCount(8);
      flawedReps([2, 8]);
      call('correct_rep_count', {'count': 7});
      await pumpAsync(t);
      expect(bridge.toolResults['c-correct_rep_count']!['ok'], true);
      embedded!.onCount(7);
      embedded!.onSetStopped('user_stop', 7);
      await t.pump();
      await t.pump(const Duration(seconds: 6)); // 收尾话的兜底超时
      expect(find.textContaining('第 2 次'), findsWidgets);
      expect(find.textContaining('第 2、8 次'), findsNothing);
    });

    testWidgets('a count the screen refuses is not changed on the coach side', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      embedded!.controller!.attachSetCount((_) => false); // 训练页已经在停止中
      embedded!.runtime()!.session.orchestrator.repCount = 8;
      call('correct_rep_count', {'count': 7});
      await pumpAsync(t);
      final r = bridge.toolResults['c-correct_rep_count']!;
      expect(r['ok'], false);
      expect(r['reason'], contains('改不了'));
      expect(
        embedded!.runtime()!.session.orchestrator.repCount,
        8,
        reason: '屏幕没改成，教练这边也不能改',
      );
    });

    testWidgets('a voice pause really pauses recognition, and so does resume', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      var paused = 0, resumed = 0;
      ctrlHooks(
        embedded!.controller!,
        onPause: () => paused++,
        onResume: () => resumed++,
      );
      call('pause_training');
      await pumpAsync(t);
      expect(bridge.toolResults['c-pause_training'], {'ok': true});
      expect(paused, 1);
      expect(embedded!.runtime()!.machine.state, TrainingState.paused);

      call('resume_training');
      await pumpAsync(t);
      expect(bridge.toolResults['c-resume_training'], {'ok': true});
      expect(resumed, 1);
      expect(embedded!.runtime()!.machine.state, TrainingState.inSet);
    });

    testWidgets(
      'saying "continue" while paused resumes, whichever tool he picks',
      (t) async {
        await open(t);
        await toSet(t);
        cameraStartsSet(12);
        var paused = 0, resumed = 0;
        ctrlHooks(
          embedded!.controller!,
          onPause: () => paused++,
          onResume: () => resumed++,
        );
        call('pause_training');
        await pumpAsync(t);
        call('start_set');
        await pumpAsync(t);
        expect(bridge.toolResults['c-start_set'], {'ok': true});
        expect(resumed, 1);
        expect(embedded!.runtime()!.machine.state, TrainingState.inSet);
      },
    );

    testWidgets('resuming when not paused is refused', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      call('resume_training');
      await pumpAsync(t);
      expect(bridge.toolResults['c-resume_training']!['ok'], false);
    });

    testWidgets('an absurd rest time is refused and nothing changes', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      call('set_rest_time', {'seconds': 5});
      await pumpAsync(t);
      expect(bridge.toolResults['c-set_rest_time']!['ok'], false);
    });
  });

  testWidgets('a coach that cannot start does not stop the training', (
    t,
  ) async {
    t.view.physicalSize = const Size(900, 3200);
    t.view.devicePixelRatio = 2.0;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    await t.pumpWidget(
      MaterialApp(
        home: SessionPage(
          exercises: const [squat],
          exerciseModels: [Exercise(code: 'seated_chest_press', name: '徒手深蹲')],
          memory: memory,
          profileLoader: StubProfile(),
          connectRetryDelays: const [],
          startCoach:
              ({
                required action,
                required prompt,
                required facts,
                required link,
                transportFactory,
                bridgeOverride,
                tone,
                mic,
              }) async {
                link.value = CoachLink.unavailable;
                return null;
              },
          setBuilder: (context, hooks) {
            embedded = hooks.embedded;
            return const ColoredBox(
              key: ValueKey('fake-camera'),
              color: Colors.black,
            );
          },
        ),
      ),
    );
    await t.tap(find.text('看完了，摆放手机'));
    await pumpAsync(t);
    expect(find.byKey(const ValueKey('fake-camera')), findsOneWidget);
    embedded!.onCount(5);
    await t.pump();
    expect(find.text('05'), findsOneWidget);
    await endSetAndWrapUp(t, 5);
    expect(find.text('第 1 组完成 · 休息一下'), findsOneWidget);
  });

  group('coach connection trouble', () {
    /// 前 [failures] 次连接失败，之后成功（接到测试里的替身桥接）。
    Future<void> openWithFlakyCoach(
      WidgetTester t, {
      required int failures,
      List<Duration> retryDelays = const [Duration(milliseconds: 1)],
    }) async {
      t.view.physicalSize = const Size(900, 3200);
      t.view.devicePixelRatio = 2.0;
      addTearDown(() {
        t.view.resetPhysicalSize();
        t.view.resetDevicePixelRatio();
      });
      var calls = 0;
      await t.pumpWidget(
        MaterialApp(
          home: SessionPage(
            exercises: const [squat],
            exerciseModels: [
              Exercise(code: 'seated_chest_press', name: '徒手深蹲'),
            ],
            memory: memory,
            profileLoader: StubProfile(),
            connectRetryDelays: retryDelays,
            startCoach:
                ({
                  required action,
                  required prompt,
                  required facts,
                  required link,
                  transportFactory,
                  bridgeOverride,
                  tone,
                  mic,
                }) {
                  calls++;
                  attempts = calls;
                  if (calls <= failures) {
                    link.value = CoachLink.unavailable;
                    return Future.value(null);
                  }
                  return CoachRuntime.start(
                    action: _action,
                    prompt: prompt,
                    facts: facts,
                    link: link,
                    bridgeOverride: bridge,
                    mic: NoMic(),
                  );
                },
            setBuilder: (context, hooks) {
              embedded = hooks.embedded;
              return const ColoredBox(
                key: ValueKey('fake-camera'),
                color: Colors.black,
              );
            },
          ),
        ),
      );
      await t.tap(find.text('看完了，摆放手机'));
      await pumpAsync(t);
      // 自动重试在假时钟的定时器上等待：往前推进，让它们依次触发。
      for (var i = 0; i < 4; i++) {
        await t.pump(const Duration(milliseconds: 5));
        await pumpAsync(t);
      }
    }

    testWidgets('a first failure is retried automatically', (t) async {
      await openWithFlakyCoach(t, failures: 1);
      expect(attempts, 2);
      expect(find.byKey(const ValueKey('live-reconnect')), findsNothing);
      expect(find.text('Lina 正在看'), findsOneWidget);
    });

    testWidgets('it gives up after the retries and shows a reconnect button', (
      t,
    ) async {
      await openWithFlakyCoach(t, failures: 99);
      expect(attempts, 2, reason: '1 次加 1 次自动重试');
      expect(find.text('Lina 不在线'), findsOneWidget);
      expect(find.byKey(const ValueKey('live-reconnect')), findsOneWidget);
    });

    testWidgets('tapping reconnect brings the coach back', (t) async {
      await openWithFlakyCoach(t, failures: 2);
      expect(find.byKey(const ValueKey('live-reconnect')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('live-reconnect')));
      await pumpAsync(t);
      expect(attempts, 3);
      expect(find.byKey(const ValueKey('live-reconnect')), findsNothing);
      expect(find.text('Lina 正在看'), findsOneWidget);
    });

    testWidgets('no button while the coach is online', (t) async {
      await openWithFlakyCoach(t, failures: 0);
      expect(find.byKey(const ValueKey('live-reconnect')), findsNothing);
    });
  });

  test('training prompt types are importable from the page layer', () {
    expect(const TrainingPromptInput().exerciseName, '');
    expect(TrainingState.values, isNotEmpty);
  });
}
