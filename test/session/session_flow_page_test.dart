import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_lina/coach/coach_link.dart';
import 'package:flutter_lina/coach/coach_prompts.dart';
import 'package:flutter_lina/coach/coach_runtime.dart';
import 'package:flutter_lina/coach/perception_event.dart';
import 'package:flutter_lina/coach/session_plan.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/memory/memory_models.dart';
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/memory/profile_loader.dart';
import 'package:flutter_lina/models/exercise.dart';
import 'package:flutter_lina/pages/counter/exercise_counter_screen.dart';
import 'package:flutter_lina/pages/session/session_page.dart';
import 'package:flutter_lina/voice/live/live_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

/// 「准备好了吗」那条观察。示范页、摆放手机页的开场观察排在它前面。
Obs readyObservation(List<Obs> all) =>
    all.firstWhere((o) => o.text.contains('准备好了吗'));

class Obs {
  Obs(this.text, this.respond, this.fromPage);
  final bool fromPage;
  final String text;
  final bool respond;
}

class FakeBridge implements LiveBridge, TransientCueControl, InstructionPageBoundary, WorkoutTransitionFeedback {
  final controller = StreamController<BridgeEvent>.broadcast();
  final observations = <Obs>[];
  bool acknowledgePage = true;
  bool autoCountdown = true;
  void Function(String rid)? countdownPlayback;
  final toolResults = <String, Map<String, Object?>>{};
  final modes = <ListenMode>[];
  String? voicedCall;
  @override
  bool hasPlayableCall(String callId) => voicedCall == callId;
  int stageDiscards = 0;
  Completer<bool>? handoff;
  @override
  Future<bool>? leaveInstructionPage() {
    discardStageSpeech();
    return handoff?.future;
  }
  int trainingCueDiscards = 0;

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
    observations.add(Obs(text, respond, fromPage));
    if (text.contains('3、2、1，开始')) {
      countdownPlayback = onPlaybackStart;
      if (autoCountdown) {
        scheduleMicrotask(() {
          onPlaybackStart?.call('auto-cd');
          controller.add(const CoachReplyComplete('auto-cd', '好，三、二、一，开始', 2000));
        });
      }
      return;
    }
    if (respond && (!fromPage || acknowledgePage)) onPlaybackStart?.call('fake-reply');
  }

  @override
  void cancelCurrentResponse() {}
  @override
  void discardTrainingCues() => trainingCueDiscards++;
  @override
  void discardStageSpeech() => stageDiscards++;
  @override
  void setListenMode(ListenMode mode) => modes.add(mode);
  @override
  void sendToolResult(
    String callId,
    Map<String, Object?> result, {
    bool respond = true,
    bool continueTransition = false,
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

class FakeLiveReadyBridge extends FakeBridge implements LiveReadyContinuation {
  final Set<String> ownedReadyCalls = {'ready', 'ready-2'};
  void Function(String)? readyAudioStart;
  bool listeningForReady = false;

  @override
  void listenForReadyAnswer() {
    listeningForReady = true;
  }

  @override
  bool get recentlySentReadyAudio => true;

  @override
  bool ownsReadyCall(String callId) => ownedReadyCalls.contains(callId);

  @override
  void expectReadyAudio(
    String callId,
    void Function(String)? onStart,
    DateTime? expiresAt,
  ) {
    readyAudioStart = onStart;
  }
}

class FakeMic implements MicInput {
  @override
  Future<Stream<Uint8List>?> start() async =>
      StreamController<Uint8List>().stream;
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

/// 替身训练页：把回调挂到遥控器上，验证页面恢复识别时真的调用了它。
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

  /// 流程页用的教练：连到假通道，不碰网络和录音。状态机由页面注入。
  int attempts = 0;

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
      capturedPrompt = prompt;
      return CoachRuntime.start(
        action: _action,
        prompt: prompt,
        facts: facts,
        link: link,
        bridgeOverride: bridge,
        mic: FakeMic(),
        machine: machine,

      );
    };
  }

  Future<void> open(
    WidgetTester t, {
    List<PlannedExercise>? exercises,
    Map<String, dynamic>? restored,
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
          restored: restored,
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

  /// 倒计时页走 3、2、1：计时器是每秒一跳的周期计时器。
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

  /// 用户说「准备好了」：训练界面里没有按钮，确认只走教练的 confirm_ready 工具。
  Future<void> sayReady(WidgetTester t) async {
    bridge.controller.add(const UserSpeechStart());
    bridge.controller.add(
      const ToolCallEvent(
        ToolCall(callId: 'ready', name: 'confirm_ready', arguments: {}),
      ),
    );
    await pumpAsync(t);
  }

  /// 走完准备阶段：演示 → 机位 → 准备好了吗 → 倒计时 → 组中。
  Future<void> toSet(WidgetTester t) async {
    await t.tap(find.text('看完了，摆放手机'));
    await pumpAsync(t); // 教练在机位引导页建立连接
    await t.tap(find.text('开始摆放机位'));
    await pumpAsync(t); // 教练问“准备好了吗”
    await sayReady(t);
    await throughCountdown(t);
  }

  /// 走到“准备好了吗”页（教练已连上、开场观察已发出）。
  Future<void> toReadyCheck(WidgetTester t) async {
    await t.tap(find.text('看完了，摆放手机'));
    await pumpAsync(t);
    await t.tap(find.text('开始摆放机位'));
    await pumpAsync(t);
  }

  /// 模拟识别真的开始数这一组。
  void cameraStartsSet(int target) {
    embedded!.runtime()?.onSetStarted(target);
  }

  /// 这一组有几次动作出了问题（教练把错误记给页面），不再算“做得很好”。
  void flawedReps(List<int> reps, {String error = '塌腕'}) {
    final session = embedded!.runtime()!.session;
    for (final r in reps) {
      session.onErrorRecorded?.call(error, r);
    }
  }

  /// 连续 n 次都出错：走真实的感知通道，连续错误阈值（4 预警 / 6 强制暂停）
  /// 由代码触发。页面次数同步跟上。
  void errorRun(WidgetTester t, int n, {String error = '塌腕'}) {
    final s = embedded!.runtime()!.session;
    for (var r = 1; r <= n; r++) {
      s.onPerception(
        RepPhaseEvent(r * 1000, phase: RepPhase.peak, repIndex: r),
      );
      s.onPerception(
        FormErrorEvent(r * 1000 + 500, errorType: error, repIndex: r),
      );
      embedded!.onCount(r);
    }
  }

  /// 结束一组并让教练把收尾话说完，页面才会进休息页。
  Future<void> endSetAndWrapUp(WidgetTester t, int reps) async {
    // 模拟本组每一次均有来自 SDK 的有效评估（缺失样本另测）。
    for (var r = 1; r <= reps; r++) {
      embedded!.runtime()?.session.onPerception(
        RulePassEvent(0, ruleLabel: '双手同步', repIndex: r),
      );
    }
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

  for (final n in [4, 0, null]) {
    testWidgets(
      'restored paused page shows measured count $n before speaking',
      (t) async {
        await open(
          t,
          restored: {
            'attempt': 1,
            'events': <Map<String, dynamic>>[],
            'snapshot': <String, dynamic>{
              'status': 'forcedpause',
              'current_set': 2,
              'current_rep': ?n,
            },
          },
        );
        await pumpAsync(t);
        expect(
          find.textContaining(
            '第 2 组 · ${n == null ? '已完成次数未记录' : '已完成 $n / 12 次'}',
          ),
          findsOneWidget,
        );
        if (n == null) {
          expect(find.textContaining('从第 0 次继续'), findsNothing);
          return;
        }
        await t.tap(find.text('再试'));
        await t.pump();
        expect(embedded!.startFromRep, n);
        final rt = embedded!.runtime()!;
        expect(rt.session.orchestrator.setIndex, 2);
        expect(rt.session.orchestrator.repCount, n);
        rt.onSetStarted(12, startFrom: embedded!.startFromRep);
        rt.session.onPerception(
          RepPhaseEvent(0, phase: RepPhase.peak, repIndex: n + 1),
        );
        embedded!.onCount(n + 1);
        await t.pump();
        expect(rt.session.orchestrator.repCount, n + 1);
        expect(find.text((n + 1).toString().padLeft(2, '0')), findsOneWidget);
        await t.tap(find.byKey(const ValueKey('live-pause')));
        await t.pump();
        expect(find.textContaining('已完成 ${n + 1} / 12 次'), findsOneWidget);
      },
    );
  }

  testWidgets('starts on the demo page and the coach opens with the demo intro', (
    t,
  ) async {
    await open(t, exercises: const [
      PlannedExercise(name: '徒手深蹲', code: 'seated_chest_press',
        keyPoints: [(title: '双脚', detail: '留意站距')]),
    ]);
    await pumpAsync(t);
    expect(find.text('看完了，摆放手机'), findsOneWidget);
    expect(find.text('徒手深蹲'), findsWidgets);
    expect(started, ['徒手深蹲'], reason: '进页面就连教练，示范页她才能开口');
    expect(bridge.observations, hasLength(1));
    final intro = bridge.observations.single;
    expect(intro.text, contains('示范视频'));
    expect(intro.fromPage, isTrue);
    expect(intro.text, contains('双脚：留意站距'));
    expect(intro.text, contains('没有以往的训练记录'));
    expect(intro.text, isNot(contains('还没开始热身')));
    expect(bridge.observations.single.respond, isTrue);
  });

  testWidgets('未确认的开场只补一次，不自动进入准备或开组', (t) async {
    bridge.acknowledgePage = false;
    await open(t);
    await pumpAsync(t);
    int openings() => bridge.observations.where((o) => o.fromPage && o.respond).length;
    expect(openings(), 1);
    await t.pump(const Duration(seconds: 8));
    expect(openings(), 2);
    await t.pump(const Duration(seconds: 8));
    expect(openings(), 2);
    expect(find.text('看完了，摆放手机'), findsOneWidget);
  });

  testWidgets('演示页用户发问后不再用原开场打断问答', (t) async {
    bridge.acknowledgePage = false;
    await open(t);
    await pumpAsync(t);
    bridge.controller.add(const UserTranscript('手腕要怎么放？'));
    await t.pump();
    await t.pump(const Duration(seconds: 9));
    expect(bridge.observations.where((o) => o.fromPage && o.respond), hasLength(1));
    expect(bridge.observations.last.text, contains('手腕要怎么放'));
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

  testWidgets('prepare stages lead to the set, coach asks ready on the way', (
    t,
  ) async {
    await open(t);
    await toSet(t);
    expect(find.byKey(const ValueKey('fake-camera')), findsOneWidget);
    expect(find.byKey(const ValueKey('live-reps')), findsOneWidget);
    expect(started, ['徒手深蹲']);
    expect(readyObservation(bridge.observations).text, contains('当天第一个动作：徒手深蹲'));
    expect(readyObservation(bridge.observations).text, contains('准备好了吗'));
    expect(embedded!.runtime()!.machine.state, TrainingState.guiding);
    expect(bridge.modes.last, ListenMode.full, reason: '组中全量收音');
  });

  group('prepare: camera guide, ready check, countdown', () {
    testWidgets('camera confirm leads to the ready check page', (t) async {
      await open(t);
      await t.tap(find.text('看完了，摆放手机'));
      await pumpAsync(t);
      expect(find.text('开始摆放机位'), findsOneWidget);
      expect(
        bridge.observations.where((o) => o.text.contains('准备好了吗')),
        isEmpty,
        reason: '机位页还不问准备好了吗',
      );
      await t.tap(find.text('开始摆放机位'));
      await pumpAsync(t);
      expect(find.text('准备好了'), findsNothing, reason: '训练界面里没有准备好了按钮');
      expect(find.byKey(const ValueKey('fake-camera')), findsOneWidget);
      expect(readyObservation(bridge.observations).text, contains('准备好了吗'));
    });

    testWidgets('ready check shows the camera and does not count yet', (
      t,
    ) async {
      await open(t);
      await toReadyCheck(t);
      expect(find.byKey(const ValueKey('fake-camera')), findsOneWidget);
      expect(find.text('准备好了'), findsNothing, reason: '没有准备好了按钮');
      expect(find.byKey(const ValueKey('countdown-number')), findsNothing);
    });

    testWidgets('教练倒数却没有准备确认：不开组，可手动重问而不代替用户同意', (t) async {
      await open(t);
      await toReadyCheck(t);
      bridge.controller.add(const CoachReplyComplete('chat', '没关系，你慢慢来。', 1600));
      await t.pump();
      await t.pump();
      expect(find.text('重听准备提示'), findsNothing);
      bridge.controller.add(const UserSpeechStart());
      bridge.controller.add(const UserTranscript('我准备好了，可以开始'));
      bridge.controller.add(const CoachReplyComplete('without-tool', '好，三、二、一，开始。', 4160));
      await t.pump();
      await t.pump();
      expect(embedded!.runtime()!.machine.state, TrainingState.prepareReadyCheck);
      expect(find.byKey(const ValueKey('countdown-number')), findsNothing);
      expect(find.text('重听准备提示'), findsOneWidget);
      final beforeTap = bridge.observations.length;
      await t.pump(const Duration(seconds: 8));
      expect(bridge.observations.length, beforeTap, reason: '不自动重说或重发同意');
      await t.tap(find.text('重听准备提示'));
      await t.pump();
      expect(bridge.observations.length, beforeTap + 1);
      expect(bridge.observations.last.text, contains('准备好了吗'));
      expect(embedded!.runtime()!.machine.state, TrainingState.prepareReadyCheck);
      expect(find.text('重听准备提示'), findsNothing);
    });

    testWidgets('the numbers follow the coach voice, not a fixed clock', (
      t,
    ) async {
      bridge.autoCountdown = false;
      await open(t);
      await toReadyCheck(t);
      await sayReady(t);
      await t.pump();
      expect(find.text('已确认，跟 Lumi 倒数'), findsOneWidget);
      expect(find.byKey(const ValueKey('countdown-number')), findsNothing);
      expect(find.byKey(const ValueKey('fake-camera')), findsOneWidget);
      // 上一问句和任意其他回复都不是倒数的声音。
      bridge.controller.add(const CoachAudioStart('question'));
      bridge.controller.add(const CoachReplyComplete('question', '3、2、1，开始', 2000));
      await t.pump(const Duration(milliseconds: 1500));
      expect(find.text('3'), findsNothing);
      bridge.countdownPlayback!('cd1');
      bridge.controller.add(const CoachReplyComplete('cd1', '收到，3、2、1，开始', 2200));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('3'), findsNothing, reason: '教练正在接话，还没数到三');
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('3'), findsOneWidget);
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('2'), findsOneWidget);
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('1'), findsOneWidget);
      expect(
        embedded!.runtime()!.machine.state,
        TrainingState.prepareCountdown,
        reason: '还没说到「开始」，不能开始数',
      );
      await t.pump(const Duration(milliseconds: 600));
      await t.pump();
      expect(find.byKey(const ValueKey('countdown-number')), findsNothing);
      expect(embedded!.runtime()!.machine.state, TrainingState.guiding);
    });

    testWidgets('有字幕音频时间戳就逐拍带练，不等整段生成完成', (t) async {
      bridge.autoCountdown = false;
      await open(t);
      await toReadyCheck(t);
      await sayReady(t);
      bridge.countdownPlayback!('my-cd');
      bridge.controller.add(const CoachCountdownProgress('old', '好，三', 100));
      bridge.controller.add(const CoachCountdownProgress('my-cd', '好，咱们开始', 200));
      await t.pump(const Duration(milliseconds: 1000));
      expect(find.byKey(const ValueKey('countdown-number')), findsNothing);
      for (final (text, ms, number) in [('好，三', 300, '3'), ('好，三、二', 650, '2'), ('好，三、二、一', 980, '1')]) {
        bridge.controller.add(CoachCountdownProgress('my-cd', text, ms));
        await t.pump();
        await t.pump(Duration(milliseconds: ms + 150));
        expect(find.text(number), findsOneWidget);
      }
      expect(embedded!.runtime()!.machine.state, TrainingState.prepareCountdown);
      bridge.controller.add(const CoachCountdownProgress('my-cd', '好，三、二、一、开始！', 1400));
      await t.pump();
      await t.pump(const Duration(milliseconds: 1600));
      await t.pump();
      expect(embedded!.runtime()!.machine.state, TrainingState.guiding);
    });

    testWidgets('无 Live 音频不静默启动，过期回执也不能开组', (t) async {
      bridge.autoCountdown = false;
      await open(t);
      await toReadyCheck(t);
      await sayReady(t);
      final stale = bridge.countdownPlayback!;
      await t.pump(const Duration(seconds: 6));
      stale('late');
      bridge.controller.add(const CoachReplyComplete('late', '好，三、二、一，开始', 2000));
      await t.pump(const Duration(seconds: 4));
      expect(embedded!.runtime()!.machine.state, TrainingState.prepareReadyCheck);
      expect(find.text('重听准备提示'), findsOneWidget);
    });

    testWidgets('倒数节拍已排队时连接丢失，重连后旧节拍不能开组', (t) async {
      bridge.autoCountdown = false;
      await open(t);
      await toReadyCheck(t);
      await sayReady(t);
      bridge.countdownPlayback!('old-link');
      bridge.controller.add(const CoachReplyComplete('old-link', '好，三、二、一，开始', 2500));
      await t.pump();
      bridge.controller.add(const ReconnectStarted());
      await t.pump();
      bridge.controller.add(const Reconnected());
      await t.pump();
      await t.pump(const Duration(seconds: 4));
      expect(embedded!.runtime()!.machine.state, TrainingState.prepareReadyCheck);
    });

    testWidgets('a reply without a countdown cannot start the set', (
      t,
    ) async {
      bridge.autoCountdown = false;
      await open(t);
      await toReadyCheck(t);
      await sayReady(t);
      await t.pump();
      bridge.countdownPlayback!('cd2');
      await t.pump();
      bridge.controller.add(const CoachReplyComplete('cd2', '好嘞，准备开始', 2000));
      await t.pump();
      await t.pump(const Duration(seconds: 4));
      await t.pump();
      expect(embedded!.runtime()!.machine.state, TrainingState.prepareReadyCheck);
    });

    testWidgets('the coach calling confirm_ready starts the same countdown', (
      t,
    ) async {
      await open(t);
      await toReadyCheck(t);
      bridge.controller.add(const UserSpeechStart());
      bridge.controller.add(
        const ToolCallEvent(
          ToolCall(callId: 'go', name: 'confirm_ready', arguments: {}),
        ),
      );
      await pumpAsync(t);
      expect(bridge.toolResults['go'], {'ok': true});
      await throughCountdown(t);
      expect(find.byKey(const ValueKey('live-reps')), findsOneWidget);
    });

    testWidgets('confirm_ready outside the ready check is refused', (t) async {
      await open(t);
      await toSet(t);
      bridge.controller.add(const UserSpeechStart());
      bridge.controller.add(
        const ToolCallEvent(
          ToolCall(callId: 'go', name: 'confirm_ready', arguments: {}),
        ),
      );
      await pumpAsync(t);
      expect(bridge.toolResults['go']!['ok'], false);
    });

    testWidgets('the countdown only enters the set once', (t) async {
      await open(t);
      await toReadyCheck(t);
      await sayReady(t);
      await t.pump();
      await t.pump(const Duration(seconds: 7));
      await t.pump();
      expect(find.byKey(const ValueKey('live-reps')), findsOneWidget);
      expect(embedded!.runtime()!.machine.state, TrainingState.guiding);
    });
  });

  testWidgets('the rest page comes as soon as the wrap-up reply is in', (
    t,
  ) async {
    await open(t);
    await toSet(t);
    embedded!.onCount(9);
    embedded!.onSetStopped('user_stop', 9);
    await t.pump();
    expect(find.text('第 1 组完成 · 休息一下'), findsNothing, reason: '还在等收尾');
    // 收尾回复生成完了，音频还在播：不用等它播完（可能十秒）、也不用等超时。
    bridge.controller.add(const CoachAudioStart('wrap'));
    bridge.controller.add(
      const CoachReplyComplete('wrap', '这一组做得不错，休息一下。', 10240),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(find.text('第 1 组完成 · 休息一下'), findsOneWidget);
  });

  testWidgets('without a reply the rest page still comes within 2.5 seconds', (
    t,
  ) async {
    await open(t);
    await toSet(t);
    embedded!.onCount(9);
    embedded!.onSetStopped('user_stop', 9);
    await t.pump();
    await t.pump(const Duration(milliseconds: 2600));
    await t.pump();
    expect(find.text('第 1 组完成 · 休息一下'), findsOneWidget);
  });

  testWidgets('pausing yourself does not keep the coach line from before', (
    t,
  ) async {
    await open(t);
    await toSet(t);
    bridge.controller.add(const CoachTranscript('r1', '我这边看不到你了'));
    await pumpAsync(t);
    await t.tap(find.byKey(const ValueKey('live-pause')));
    await t.pump();
    expect(find.text('训练已暂停'), findsOneWidget);
    expect(find.textContaining('我这边看不到你了'), findsNothing);
  });

  testWidgets('tapping end set answers at once, before the coach finishes', (
    t,
  ) async {
    await open(t);
    await toSet(t);
    embedded!.onCount(5);
    await t.pump();
    await t.tap(find.byKey(const ValueKey('live-endset')));
    await t.pump();
    // 收尾语音要说几秒才会切页，这几秒里界面不能没反应。
    expect(find.text('这一组结束了，Lumi 在帮你总结…'), findsOneWidget);
    // 再点没有用：三个按钮都锁住了，不会重复收组。
    final before = bridge.observations.length;
    await t.tap(find.byKey(const ValueKey('live-endset')));
    await t.pump();
    expect(bridge.observations.length, before);
  });

  testWidgets('the count the camera reports shows on the overlay', (t) async {
    await open(t);
    await toSet(t);
    embedded!.onCount(7);
    await t.pump();
    expect(find.text('07'), findsOneWidget);
    expect(find.text('/ 12'), findsOneWidget);
  });

  testWidgets('the coach transcript is not shown as a caption', (t) async {
    await open(t);
    await toSet(t);
    bridge.controller.add(const CoachTranscript('r1', '七，手腕立住'));
    await pumpAsync(t);
    expect(find.text('“七，手腕立住”'), findsNothing, reason: '训练界面不显示教练字幕');
    expect(find.text('Lumi 在线'), findsOneWidget);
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
      expect(bridge.modes.last, ListenMode.intentOnly, reason: '休息页只听意图');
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
      // 教练说完，才进休息页。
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
    // 教练不可用或没说话：超时后也要进休息页，不能卡住。
    await t.pump(const Duration(seconds: 6));
    await pumpAsync(t);
    expect(find.text('第 1 组完成 · 休息一下'), findsOneWidget);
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
      'the wrap-up line tells the coach he stays on the training screen',
      (t) async {
        await open(t);
        await toSet(t);
        cameraStartsSet(12);
        for (var r = 1; r <= 12; r++) {
          embedded!.runtime()!.session.onPerception(
            RulePassEvent(0, ruleLabel: '双手同步', repIndex: r),
          );
        }
        embedded!.onCount(12);
        embedded!.onSetStopped('user_stop', 12);
        await t.pump();
        final wrap = bridge.observations.firstWhere(
          (o) => o.text.contains('一句收尾'),
        );
        expect(wrap.text, contains('留在训练画面休息'));
        expect(wrap.text, isNot(contains('进入组间休息')));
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

    testWidgets('one flawed rep still opens review and lists both errors', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      flawedReps([8], error: '塌腕');
      flawedReps([8], error: '耸肩');
      flawedReps([13], error: '未完成的动作');
      await endSetAndWrapUp(t, 12);

      final wrap = bridge.observations.firstWhere(
        (o) => o.text.contains('一句收尾'),
      );
      expect(wrap.text, contains('进入组间休息'));
      expect(find.byKey(const ValueKey('rest-in-place')), findsNothing);
      expect(find.text('本组复盘'), findsOneWidget);
      expect(find.text('塌腕出现 1 次'), findsOneWidget);
      expect(find.text('耸肩出现 1 次'), findsOneWidget);
      expect(find.text('在第 8 次。'), findsNWidgets(2));
      expect(find.textContaining('未完成的动作'), findsNothing);
    });

    testWidgets('the next-set button works from there', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      await endSetAndWrapUp(t, 12);
      await t.tap(find.text('开始第 2 组'));
      await throughCountdown(t);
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
        expect(wrap.text, contains('进入组间休息'));
        expect(wrap.text, isNot(contains('留在训练画面')));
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
    await throughCountdown(t);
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
      await throughCountdown(t);
    }

    testWidgets('the rest leaves the state machine in resting', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      await endSetAndWrapUp(t, 12);
      expect(embedded!.runtime()!.machine.state, TrainingState.resting);
    });

    testWidgets('the next set goes through the countdown back to guiding', (
      t,
    ) async {
      await intoSecondSet(t);
      expect(embedded!.runtime()!.machine.state, TrainingState.guiding);
    });

    testWidgets('leaving and returning to the camera is told to the coach', (
      t,
    ) async {
      await intoSecondSet(t);
      final before = bridge.observations.length;
      embedded!.onAway?.call(true);
      // 跨过跟踪器的离开确认；这不是要求教练在某个时间点说话。
      await t.pump(const Duration(seconds: 2));
      embedded!.onAway?.call(false);
      final told = bridge.observations
          .skip(before)
          .where((o) => o.text.contains('他回到镜头前了'));
      expect(told, hasLength(1), reason: '回来的事实照样告诉教练');
      expect(told.single.respond, isTrue, reason: '回来不被旧冷却挡掉');
      expect(told.single.text, isNot(contains('[需要回应]')));
      final left = bridge.observations
          .skip(before)
          .where((o) => o.text.contains('看不到他了'));
      expect(left.single.respond, isTrue, reason: '离开也是一次可选机会');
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
    await throughCountdown(t);
    await endSetAndWrapUp(t, 10);
    expect(find.text('完成训练'), findsOneWidget);
    await t.tap(find.text('完成训练'));
    await t.pump();
    expect(find.text('本次训练已结束'), findsOneWidget);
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
    await pumpAsync(t);
    final intro = bridge.observations.lastWhere((o) => o.fromPage).text;
    expect(intro, contains('本场换动作'));
    expect(intro, contains('箭步蹲'));
    expect(intro, isNot(contains('简短介绍自己')));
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

    testWidgets('the ready check mentions last time, body status and the name', (
      t,
    ) async {
      profile = const UserProfile(nickname: '小雨', goal: '减脂', injuries: ['膝盖']);
      await memory.recordSet(last(error: '塌腕'));
      await memory.addBodyStatus('最近膝盖不舒服');
      await open(t);
      await pumpAsync(t);
      await toSet(t);
      final demo = bridge.observations.firstWhere((o) => o.fromPage && o.text.contains('示范视频页')).text;
      expect(demo, contains('既往记录'));
      expect(demo, contains('塌腕'));
      expect(demo, contains('不代表现在做错'));
      final opening = readyObservation(bridge.observations).text;
      expect(opening, contains('他叫小雨'));
      expect(opening, contains('上次的情况：'));
      expect(opening, contains('重量17.5公斤'));
      expect(opening, contains('塌腕出现在1组'));
      expect(opening, contains('他最近说过：最近膝盖不舒服'));
    });

    testWidgets('the prompt carries goal and injuries from the profile', (
      t,
    ) async {
      profile = const UserProfile(nickname: '小雨', goal: '减脂', injuries: ['膝盖']);
      await memory.addPreference('组中少说点');
      await memory.addBodyStatus('最近膝盖不舒服');
      await open(t);
      await toSet(t);
      final text = buildTrainingPrompt(capturedPrompt!);
      expect(text, contains('训练目标：减脂'));
      expect(text, contains('伤病注意：膝盖'));
      // 昵称和记忆走开场事实（askReady 观察），不占提示词。
      final opening = readyObservation(bridge.observations).text;
      expect(opening, contains('他叫小雨'));
      expect(opening, contains('最近膝盖不舒服'));
    });

    testWidgets('with memory off the coach hears nothing about the past', (
      t,
    ) async {
      profile = const UserProfile(nickname: '小雨');
      await memory.recordSet(last(error: '塌腕'));
      await memory.addBodyStatus('最近膝盖不舒服');
      await memory.setEnabled(false);
      await open(t);
      await pumpAsync(t);
      await toSet(t);
      final demo = bridge.observations.firstWhere((o) => o.fromPage && o.text.contains('示范视频页')).text;
      expect(demo, isNot(contains('既往记录')));
      expect(demo, isNot(contains('没有以往的训练记录')));
      final opening = readyObservation(bridge.observations).text;
      expect(opening, isNot(contains('上次')));
      expect(opening, isNot(contains('膝盖')));
      expect(opening, isNot(contains('第一次使用')), reason: '关着记忆也不做首次引导');
      expect(opening, contains('他叫小雨'), reason: '档案不是记忆');
    });

    testWidgets('a brand new user gets the first-time hint', (t) async {
      await open(t);
      await toSet(t);
      expect(readyObservation(bridge.observations).text, contains('第一次使用'));
    });

    testWidgets('a returning user does not', (t) async {
      await memory.recordSet(last());
      await open(t);
      await toSet(t);
      expect(readyObservation(bridge.observations).text, isNot(contains('第一次使用')));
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

    testWidgets('asking for the history of an exercise reads the archive', (
      t,
    ) async {
      await memory.recordSet(last());
      await open(t);
      await toSet(t);
      bridge.controller.add(
        ToolCallEvent(
          const ToolCall(
            callId: 'h1',
            name: 'recall_exercise_history',
            arguments: {'exercise': '深蹲'},
          ),
        ),
      );
      await pumpAsync(t);
      final r = bridge.toolResults['h1']!;
      expect(r['ok'], true);
      expect('${r['history']}', contains('徒手深蹲'));
      expect(bridge.toolReplies['h1'], isTrue, reason: '查到的要让教练说出来');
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
        await throughCountdown(t);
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
      await throughCountdown(t);
      cameraStartsSet(12);
      await endSetAndWrapUp(t, 12);
      await t.tap(find.text('完成训练'));
      await pumpAsync(t);
      await t.pumpWidget(const SizedBox()); // 完成后再退出
      await pumpAsync(t);
      expect(await summaries(), hasLength(1));
      // 道别的等待计时器：让它走完。
      await t.pump(const Duration(seconds: 9));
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
      final opening = readyObservation(bridge.observations).text;
      expect(opening, contains('上次的情况：'));
      expect(opening, contains('做了1组，每组12次'));
      expect(opening, isNot(contains('第一次使用')));
    });
  });

  group('user pause and continue', () {
    testWidgets('the pause button opens the forced pause page', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      embedded!.onCount(9);
      await t.pump();
      await t.tap(find.byKey(const ValueKey('live-pause')));
      await t.pump();
      expect(find.text('训练已暂停'), findsOneWidget);
      expect(find.textContaining('你让我先停一下'), findsOneWidget);
      expect(find.text('从第 9 次继续，还有 3 次'), findsOneWidget);
      expect(embedded!.runtime()!.machine.state, TrainingState.forcedPause);
    });

    testWidgets('continuing starts counting at the stopped rep', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      embedded!.onCount(9);
      await t.pump();
      await t.tap(find.byKey(const ValueKey('live-pause')));
      await t.pump();
      await t.tap(find.text('再试'));
      await t.pump();
      // 新的训练页从第 9 次起数，不是从 0。
      expect(embedded!.startFromRep, 9);
      expect(find.text('09'), findsOneWidget);
      expect(embedded!.runtime()!.machine.state, TrainingState.guiding);
    });

    testWidgets('a set that was paused is marked in its result', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      embedded!.onCount(9);
      await t.pump();
      await t.tap(find.byKey(const ValueKey('live-pause')));
      await t.pump();
      await t.tap(find.text('再试'));
      await t.pump();
      await endSetAndWrapUp(t, 12);
      expect(find.text('第 1 组完成 · 休息一下'), findsOneWidget);
      expect(find.text('这一组中途暂停过一次'), findsOneWidget);
    });

    testWidgets('the pause page can end the training, keeping the reps', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      embedded!.onCount(9);
      await t.pump();
      await t.tap(find.byKey(const ValueKey('live-pause')));
      await t.pump();
      await t.tap(find.text('结束训练'));
      await t.pump();
      // 先问一句，防止误触：点「继续训练」不会结束。
      expect(find.text('要结束今天的训练吗？'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('finish-cancel')));
      await t.pumpAndSettle();
      expect(find.text('今天的训练完成了'), findsNothing);
      await t.tap(find.text('结束训练'));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('finish-confirm')));
      await t.pumpAndSettle();
      expect(find.text('本次训练已结束'), findsOneWidget);
      expect(find.text('共 1 组，累计 9 次'), findsOneWidget);
      await t.pump(const Duration(seconds: 9));
    });

    testWidgets('a worker timeout voids the set and counts down again', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      embedded!.onCount(5);
      embedded!.onSetStopped('worker_timeout', 5);
      await t.pump();
      expect(
        find.byKey(const ValueKey('worker-timeout-notice')),
        findsOneWidget,
      );
      expect(
        embedded!.runtime()!.machine.state,
        TrainingState.prepareReadyCheck,
      );
      expect(
        bridge.observations.where((o) => o.text.contains('不算一组')),
        hasLength(1),
      );
      await throughCountdown(t);
      expect(embedded!.startFromRep, 0);
      expect(find.text('00'), findsOneWidget);
    });

    testWidgets('a set that stopped below the minimum restarts, not records', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      embedded!.onSetStopped('lost_person', 1);
      await t.pump();
      expect(
        embedded!.runtime()!.machine.state,
        TrainingState.prepareReadyCheck,
      );
      await throughCountdown(t);
      expect(find.byKey(const ValueKey('live-reps')), findsOneWidget);
      expect((await LocalMemoryStore(memKv).load('u1')).history, isEmpty);
    });

    testWidgets('leaving the frame too long pauses the set', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      embedded!.onCount(4);
      await t.pump();
      embedded!.onAwayTooLong?.call();
      await t.pump();
      expect(find.text('训练已暂停'), findsOneWidget);
      expect(find.text('从第 4 次继续，还有 8 次'), findsOneWidget);
    });
  });

  group('forced pause waits for the coach to finish speaking', () {
    testWidgets('the page stays until the coach finishes the stop line', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      errorRun(t, 6); // 连续 6 次错误：代码触发强制暂停
      await t.pump();
      expect(
        bridge.observations.where((o) => o.text.contains('系统已强制暂停')),
        hasLength(1),
      );
      // 教练开口了但还没说完：仍停在做组页。
      bridge.controller.add(const CoachAudioStart('r1'));
      await t.pump(const Duration(seconds: 6));
      expect(find.byKey(const ValueKey('live-reps')), findsOneWidget);
      bridge.controller.add(const CoachAudioEnd('r1'));
      // 音频结束经微任务送达闸门后才 setState 排帧，需再泵一帧才渲染暂停页。
      await t.pump();
      await t.pump();
      expect(find.text('训练已暂停'), findsOneWidget);
      expect(find.text('塌腕'), findsOneWidget);
      expect(find.text('第 1、2、3、4、5、6 次'), findsOneWidget);
    });

    testWidgets('if the coach never speaks it still pauses after a short wait', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      errorRun(t, 6);
      await t.pump(const Duration(seconds: 2));
      expect(find.byKey(const ValueKey('live-reps')), findsOneWidget);
      await t.pump(const Duration(seconds: 1));
      expect(find.text('训练已暂停'), findsOneWidget);
    });

    testWidgets('a line that never ends is capped', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      errorRun(t, 6);
      bridge.controller.add(const CoachAudioStart('r1'));
      await t.pump(const Duration(seconds: 8));
      expect(find.text('训练已暂停'), findsOneWidget);
    });

    testWidgets('the end of an earlier count does not pause it early', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      errorRun(t, 6);
      // 这时到达的是上一次报数的结束，教练还没开始说“停下”。
      bridge.controller.add(const CoachAudioEnd('count'));
      await t.pump();
      expect(find.byKey(const ValueKey('live-reps')), findsOneWidget);
    });

    testWidgets('a pending pause never reaches the next set', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      errorRun(t, 6);
      // 教练还没说完，用户已经停下并结束了这一组，进了休息。
      await endSetAndWrapUp(t, 9);
      expect(find.text('第 1 组完成 · 休息一下'), findsOneWidget);
      // 这时旧的“教练说完”到达：不应该把休息切成暂停。
      bridge.controller.add(const CoachAudioStart('old'));
      bridge.controller.add(const CoachAudioEnd('old'));
      await t.pump(const Duration(seconds: 10));
      expect(find.text('训练已暂停'), findsNothing);
      expect(embedded!.runtime()!.machine.state, TrainingState.resting);
    });

    testWidgets('four in a row warns once, without pausing', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      errorRun(t, 4);
      await t.pump();
      expect(
        bridge.observations.where((o) => o.text.contains('达到预警线')),
        hasLength(1),
      );
      expect(find.text('训练已暂停'), findsNothing);
      expect(find.text('连续 4 次有动作偏差'), findsOneWidget);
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

    testWidgets('start_set in the rest starts the next set countdown', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      await endSetAndWrapUp(t, 12);
      call('start_set');
      await pumpAsync(t);
      expect(bridge.toolResults['c-start_set'], {'ok': true});
      expect(
        embedded!.runtime()!.machine.state,
        TrainingState.prepareReadyCheck,
      );
      await throughCountdown(t);
      expect(find.text('第 2 / 2 组'), findsOneWidget);
    });

    testWidgets('start_set while guiding is refused', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      call('start_set');
      await pumpAsync(t);
      expect(bridge.toolResults['c-start_set']!['ok'], false);
    });

    testWidgets('extend_rest lengthens the rest', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      flawedReps([2, 5, 8]);
      await endSetAndWrapUp(t, 12);
      call('extend_rest', {'seconds': 30});
      await pumpAsync(t);
      expect(bridge.toolResults['c-extend_rest'], {'ok': true, 'total': 75});
      expect(find.text('/ 75s'), findsOneWidget);
      call('extend_rest', {'seconds': 30});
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
      call('extend_rest', {'seconds': 30});
      await pumpAsync(t);
      expect(bridge.toolResults['c-extend_rest'], {'ok': true, 'total': 75});
      await endSetAndWrapUp(t, 12);
      expect(find.text('/ 75s'), findsOneWidget);
    });

    testWidgets('an absurd rest time is refused and nothing changes', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      call('extend_rest', {'seconds': 2});
      await pumpAsync(t);
      final r = bridge.toolResults['c-extend_rest']!;
      expect(r['ok'], false);
      expect(r['reason'], contains('不合理'));
    });

    testWidgets('end_session waits for him to say yes', (t) async {
      await open(t);
      await toSet(t);
      call('end_session');
      await pumpAsync(t);
      final first = bridge.toolResults['c-end_session']!;
      expect(first['ok'], false);
      expect(first['reason'], contains('确认'));
      expect(find.text('今天的训练完成了'), findsNothing);

      // 他回答之后再调用，才执行。
      bridge.controller.add(const UserTranscript('嗯，结束吧'));
      await pumpAsync(t);
      call('end_session');
      await pumpAsync(t);
      expect(bridge.toolResults['c-end_session'], {'ok': true});
      expect(
        bridge.toolReplies['c-end_session'],
        isFalse,
        reason: '道别由 sayFarewell 说，不再另回一句',
      );
      expect(find.text('本次训练已结束'), findsOneWidget);
      // 道别的等待计时器：让它走完，避免测试结束时还有挂起的计时器。
      await t.pump(const Duration(seconds: 9));
    });

    testWidgets('asking twice in a row without an answer is still not a yes', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      call('end_session');
      await pumpAsync(t);
      call('end_session');
      await pumpAsync(t);
      expect(bridge.toolResults['c-end_session']!['ok'], false);
      expect(find.text('今天的训练完成了'), findsNothing);
    });

    testWidgets('end_session: a safety word is not his yes', (t) async {
      await open(t);
      await toSet(t);
      call('end_session');
      await pumpAsync(t);
      bridge.controller.add(const UserTranscript('我膝盖好疼'));
      await pumpAsync(t);
      call('end_session');
      await pumpAsync(t);
      expect(bridge.toolResults['c-end_session']!['ok'], false);
      expect(find.text('今天的训练完成了'), findsNothing);
    });

    testWidgets('end_session: a change of state cancels the question', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      call('end_session');
      await pumpAsync(t);
      bridge.controller.add(const UserTranscript('等一下'));
      await pumpAsync(t);
      // 这一组真正结束并进休息（收尾话说完）：状态变了，之前的提问不再算数，要重新问。
      await endSetAndWrapUp(t, 12);
      call('end_session');
      await pumpAsync(t);
      expect(bridge.toolResults['c-end_session']!['ok'], false);
    });

    testWidgets('finishing mid-set keeps the reps done so far', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      embedded!.onCount(9);
      call('end_session');
      await pumpAsync(t);
      bridge.controller.add(const UserTranscript('结束吧'));
      await pumpAsync(t);
      call('end_session');
      await pumpAsync(t);
      expect(find.text('本次训练已结束'), findsOneWidget);
      expect(
        find.text('共 1 组，累计 9 次'),
        findsOneWidget,
        reason: '做到一半的 9 次要算进去',
      );
      // 道别的等待计时器：让它走完，避免测试结束时还有挂起的计时器。
      await t.pump(const Duration(seconds: 9));
    });

    testWidgets('adjust_weight records the weight silently', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      call('adjust_weight', {'kg': 20});
      await pumpAsync(t);
      expect(bridge.toolResults['c-adjust_weight'], {'ok': true});
      expect(bridge.toolReplies['c-adjust_weight'], isFalse);
      expect(embedded!.runtime()!.session.orchestrator.weightKg, 20);
      await endSetAndWrapUp(t, 12);
      final wrap = bridge.observations.lastWhere(
        (o) => o.text.contains('一句收尾'),
      );
      expect(wrap.text, contains('重量20公斤'));
    });

    testWidgets('an absurd weight is refused', (t) async {
      await open(t);
      await toSet(t);
      call('adjust_weight', {'kg': 0});
      await pumpAsync(t);
      final r = bridge.toolResults['c-adjust_weight']!;
      expect(r['ok'], false);
      expect(r['reason'], contains('不合理'));
    });

    testWidgets('skip_action moves to the next exercise demo', (t) async {
      await open(
        t,
        exercises: const [
          PlannedExercise(name: '徒手深蹲', code: 'seated_chest_press', sets: 1),
          PlannedExercise(name: '箭步蹲', code: 'flat_chest_press', sets: 1),
        ],
      );
      await toSet(t);
      call('skip_action');
      await pumpAsync(t);
      expect(bridge.toolResults['c-skip_action'], {'ok': true});
      expect(find.text('看完了，摆放手机'), findsOneWidget);
      expect(find.text('第 2 / 2 个动作'), findsOneWidget);
    });

    testWidgets('skip_action before anything started is refused', (t) async {
      await open(t);
      // 教练在机位引导页才建立；走到“准备好了吗”（组还没开始）才有会话处理工具。
      await toReadyCheck(t);
      call('skip_action');
      await pumpAsync(t);
      expect(bridge.toolResults['c-skip_action']!['ok'], false);
    });

    testWidgets('wrist then elbow are not presented as the same mistake', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      errorRun(t, 1);
      final session = embedded!.runtime()!.session;
      session.onPerception(const RepPhaseEvent(2000, phase: RepPhase.peak, repIndex: 2));
      session.onPerception(const FormErrorEvent(2500, errorType: '肘位偏低', repIndex: 2));
      embedded!.onCount(2);
      await t.pump();
      expect(find.text('连续 2 次有动作偏差'), findsOneWidget);
      expect(find.textContaining('同类错误'), findsNothing);
    });

    testWidgets('a run of form errors is shown while it lasts, then it goes', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      errorRun(t, 3);
      await t.pump();
      expect(find.text('连续 3 次有动作偏差'), findsOneWidget);
      // 后面一次做对了：连续段断了。
      embedded!.runtime()!.session.onPerception(
        const RepPhaseEvent(4000, phase: RepPhase.peak, repIndex: 4),
      );
      embedded!.onCount(4);
      // 最新一次的纠错可能还在路上，再来一次干净的，连续段才算断。
      embedded!.runtime()!.session.onPerception(
        const RepPhaseEvent(5000, phase: RepPhase.peak, repIndex: 5),
      );
      embedded!.onCount(5);
      await t.pump(const Duration(seconds: 3));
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
      await endSetAndWrapUp(t, 12); // 现在在休息页
      call('pause');
      await pumpAsync(t);
      final r = bridge.toolResults['c-pause']!;
      expect(r['ok'], false);
      expect(
        bridge.toolReplies['c-pause'],
        true,
        reason: '没做成的，休息里也要让教练告诉他',
      );
      expect(
        embedded!.runtime()!.machine.state,
        isNot(TrainingState.forcedPause),
        reason: '状态机不能停在暂停，不然之后开始下一组也开不了',
      );
    });

    testWidgets('pausing before the set has started is refused', (t) async {
      await open(t);
      await toReadyCheck(t);
      call('pause');
      await pumpAsync(t);
      expect(bridge.toolResults['c-pause']!['ok'], false);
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
      call('resume');
      await pumpAsync(t);
      expect(bridge.toolResults['c-resume'], {'ok': true});
      expect(resumed, 1);
      expect(embedded!.runtime()!.machine.state, TrainingState.guiding);
    });

    testWidgets('a voice pause really pauses, and resume continues the set', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      embedded!.onCount(5);
      await t.pump();
      call('pause');
      await pumpAsync(t);
      expect(bridge.toolResults['c-pause'], {'ok': true});
      expect(find.text('训练已暂停'), findsOneWidget);
      expect(embedded!.runtime()!.machine.state, TrainingState.forcedPause);

      final discards = bridge.stageDiscards;
      bridge.voicedCall = 'c-resume';
      call('resume');
      await pumpAsync(t);
      expect(bridge.toolResults['c-resume'], {'ok': true});
      expect(embedded!.runtime()!.machine.state, TrainingState.guiding);
      expect(embedded!.startFromRep, 5);
      expect(bridge.stageDiscards, discards, reason: 'the open voice answer owns this page transition');
    });

    testWidgets(
      'saying "continue" while paused resumes, whichever tool he picks',
      (t) async {
        await open(t);
        await toSet(t);
        cameraStartsSet(12);
        call('pause');
        await pumpAsync(t);
        final discards = bridge.stageDiscards;
        bridge.voicedCall = 'unrelated-call';
        call('start_set');
        await pumpAsync(t);
        expect(bridge.toolResults['c-start_set'], {'ok': true});
        expect(embedded!.runtime()!.machine.state, TrainingState.guiding);
        expect(bridge.stageDiscards, discards + 1, reason: 'an unrelated voice turn still expires on resume');
      },
    );

    testWidgets('resuming when not paused is refused', (t) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      call('resume');
      await pumpAsync(t);
      expect(bridge.toolResults['c-resume']!['ok'], false);
    });

    testWidgets('a refusal in the rest page is spoken, not swallowed', (
      t,
    ) async {
      await open(t);
      await toSet(t);
      cameraStartsSet(12);
      flawedReps([2, 5, 8]);
      await endSetAndWrapUp(t, 12);
      call('resume');
      await pumpAsync(t);
      expect(bridge.toolResults['c-resume']!['ok'], false);
      expect(bridge.toolReplies['c-resume'], true);
    });
  });

  testWidgets('a coach that cannot hear a confirmation does not auto-start', (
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
                bridgeOverride,
                tone,
                mic,
                machine,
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
    await t.tap(find.text('开始摆放机位'));
    await t.pump();
    await t.pump(const Duration(seconds: 15));
    expect(embedded!.autoStart, isFalse);
    expect(find.byKey(const ValueKey('countdown-number')), findsNothing);
    expect(find.text('重新连接'), findsOneWidget);
    expect(find.byIcon(Icons.close), findsOneWidget);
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
                  bridgeOverride,
                  tone,
                  mic,
                  machine,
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
                    mic: FakeMic(),
                    machine: machine,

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
      // 走到组中，连接状态才显示在覆盖层上。
      await t.tap(find.text('开始摆放机位'));
      await pumpAsync(t);
      await sayReady(t);
      await throughCountdown(t);
    }

    testWidgets('a first failure is retried automatically', (t) async {
      await openWithFlakyCoach(t, failures: 1);
      expect(attempts, 2);
      expect(find.byKey(const ValueKey('live-reconnect')), findsNothing);
      expect(find.text('Lumi 在线'), findsOneWidget);
    });

    testWidgets('it gives up after the retries and shows a reconnect button', (
      t,
    ) async {
      await openWithFlakyCoach(t, failures: 99);
      expect(attempts, 2, reason: '1 次加 1 次自动重试');
      expect(find.text('Lumi 不在线'), findsOneWidget);
      expect(find.byKey(const ValueKey('live-reconnect')), findsOneWidget);
    });

    testWidgets('tapping reconnect brings the coach back', (t) async {
      await openWithFlakyCoach(t, failures: 2);
      expect(find.byKey(const ValueKey('live-reconnect')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('live-reconnect')));
      await pumpAsync(t);
      expect(attempts, 3);
      expect(find.byKey(const ValueKey('live-reconnect')), findsNothing);
      expect(find.text('Lumi 在线'), findsOneWidget);
    });

    testWidgets('no button while the coach is online', (t) async {
      await openWithFlakyCoach(t, failures: 0);
      expect(find.byKey(const ValueKey('live-reconnect')), findsNothing);
    });
  });

  test('training prompt types are importable from the page layer', () {
    expect(const TrainingPromptInput().currentAction, '无');
    expect(TrainingState.values, isNotEmpty);
  });

  testWidgets('快速跳过机位：交接期间不发或重试旧页，只补当前准备问句', (t) async {
    await open(t);
    await pumpAsync(t);
    bridge.handoff = Completer<bool>();
    final before = bridge.observations.where((o) => o.respond).length;
    await t.tap(find.text('看完了，摆放手机'));
    await t.pumpAndSettle();
    await t.tap(find.text('开始摆放机位'));
    await t.pumpAndSettle();
    bridge.controller.add(const CoachTranscript('demo-old', '迟到的演示字幕'));
    await t.pump(const Duration(seconds: 9));
    expect(bridge.observations.where((o) => o.respond), hasLength(before));
    bridge.handoff!.complete(true);
    await t.pump();
    final added = bridge.observations.where((o) => o.respond).skip(before);
    expect(added.single.text, contains('准备好'));
    expect(find.textContaining('迟到的演示字幕'), findsNothing);
    await t.pump(const Duration(seconds: 9));
    expect(bridge.observations.where((o) => o.respond), hasLength(before + 1));
  });

  testWidgets('演示页切入训练后清空旧阶段语音与演示字幕，绝不在做组页残留演示文案', (t) async {
    await open(t);
    await pumpAsync(t);
    // 演示页收到长段介绍字幕。
    bridge.controller.add(
      const CoachTranscript('demo-r1', '这是演示页专属的动作轨迹讲解'),
    );
    await t.pump();

    final discardsBeforeLeaveDemo = bridge.stageDiscards;
    await t.tap(find.text('看完了，摆放手机'));
    await t.pumpAndSettle();
    expect(
      bridge.stageDiscards,
      greaterThan(discardsBeforeLeaveDemo),
      reason: '离开演示页必须立刻清场上一页语音',
    );

    final discardsBeforeLeaveCamera = bridge.stageDiscards;
    await t.tap(find.text('开始摆放机位'));
    await t.pumpAndSettle();
    expect(
      bridge.stageDiscards,
      greaterThan(discardsBeforeLeaveCamera),
      reason: '离开机位引导页进入训练准备时必须清场机位语音',
    );
    expect(
      find.textContaining('演示页专属的动作轨迹讲解'),
      findsNothing,
      reason: '演示页字幕不得带入实时指导覆盖层',
    );
  });

  testWidgets('双工 confirm_ready 衔接段若只播出垫话未含 3-2-1，自动补发一次显式倒数顺利开组', (t) async {
    final liveBridge = FakeLiveReadyBridge()..autoCountdown = false;
    bridge = liveBridge;
    await open(t);
    await toReadyCheck(t);
    await sayReady(t);
    await t.pump();
    expect(embedded!.runtime()!.machine.state, TrainingState.prepareCountdown);

    // 模拟真机上 confirm_ready 前后垫话“那我们就开始。”先独立落定、未含 3-2-1：
    liveBridge.readyAudioStart!('preamble-only');
    liveBridge.controller.add(
      const CoachReplyComplete('preamble-only', '那我们就开始。', 2560),
    );
    await t.pump();

    // 不应误退回准备页报“语音未完成”，而应立即补发一次显式倒数观察并完成开组：
    expect(embedded!.runtime()!.machine.state, TrainingState.prepareCountdown);
    expect(find.text('重听准备提示'), findsNothing);
    expect(liveBridge.observations.last.text, contains('3、2、1，开始'));

    liveBridge.countdownPlayback!('explicit-cd');
    liveBridge.controller.add(
      const CoachReplyComplete('explicit-cd', '好，三、二、一，开始。', 2400),
    );
    await t.pump();
    await t.pump(const Duration(seconds: 4));
    await t.pump();
    expect(embedded!.runtime()!.machine.state, TrainingState.guiding);
  });

  testWidgets('倒数超时退回准备页后，除点重听按钮外也允许用户远处直接再次开口确认开组', (t) async {
    bridge.autoCountdown = false;
    await open(t);
    await toReadyCheck(t);
    await sayReady(t);
    // 第一次倒数超时未出声，退回准备页并展示重听提示：
    await t.pump(const Duration(seconds: 6));
    expect(embedded!.runtime()!.machine.state, TrainingState.prepareReadyCheck);
    expect(find.text('重听准备提示'), findsOneWidget);

    // 用户站在 2-3 米外直接再次开口说“准备好了”，无需走近点按钮即可再次触发 confirm_ready 开组：
    bridge.autoCountdown = true;
    bridge.controller.add(const UserSpeechStart());
    bridge.controller.add(
      const ToolCallEvent(
        ToolCall(callId: 'ready-retry', name: 'confirm_ready', arguments: {}),
      ),
    );
    await pumpAsync(t);
    expect(find.text('重听准备提示'), findsNothing);
    await t.pump(const Duration(seconds: 6));
    await t.pump();
    expect(embedded!.runtime()!.machine.state, TrainingState.guiding);
  });

  testWidgets('慢节奏倒数流式提前生成完毕时，CoachReplyComplete 保留服务端逐拍时间戳不抢跑', (t) async {
    bridge.autoCountdown = false;
    await open(t);
    await toReadyCheck(t);
    await sayReady(t);

    bridge.countdownPlayback!('slow-cd');
    // 应答句“好，那我们开始。”后停顿约 1.5s，再按约 1.1s 一拍慢数：
    for (final (text, ms) in [
      ('好，那我们开始。', 800),
      ('好，那我们开始。三', 2300),
      ('好，那我们开始。三、二', 3400),
      ('好，那我们开始。三、二、一', 4500),
      ('好，那我们开始。三、二、一，开始。', 5600),
    ]) {
      bridge.controller.add(CoachCountdownProgress('slow-cd', text, ms));
    }
    await t.pump();

    // 播到 2.5s 时屏幕刚亮“3”，此时网络下行已流式收完并触发 CoachReplyComplete：
    await t.pump(const Duration(milliseconds: 2500));
    expect(find.text('3'), findsOneWidget);
    bridge.controller.add(
      const CoachReplyComplete('slow-cd', '好，那我们开始。三、二、一，开始。', 6000),
    );
    await t.pump();

    // 若误用字符位置线性插值（14/17*6000=4941ms），5.2s 时就会提前抢跑进 guiding；
    // 保留服务端逐拍时间戳后，5.2s 仍停留在“1”，直到 5.6s+sinkLatency 才进入 guiding：
    await t.pump(const Duration(milliseconds: 2700));
    expect(embedded!.runtime()!.machine.state, TrainingState.prepareCountdown);
    expect(find.text('1'), findsOneWidget);

    await t.pump(const Duration(milliseconds: 650));
    await t.pump();
    expect(embedded!.runtime()!.machine.state, TrainingState.guiding);
  });
}
