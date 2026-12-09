import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_lina/coach/coach_config.dart';
import 'package:flutter_lina/coach/coach_link.dart';
import 'package:flutter_lina/coach/coach_prompts.dart';
import 'package:flutter_lina/coach/coach_runtime.dart';
import 'package:flutter_lina/coach/rep_counter_offset.dart';
import 'package:flutter_lina/coach/perception_event.dart';
import 'package:flutter_lina/coach/session_flow.dart';
import 'package:flutter_lina/coach/session_plan.dart';
import 'package:flutter_lina/coach/session_sync.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/voice/live/live_delegation.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/voice/live/audio_sink.dart';
import 'package:flutter_lina/voice/live/qwen_live_bridge.dart';
import 'package:flutter_lina/voice/live/live_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

import '../voice/fake_transport.dart';

class Obs {
  Obs(this.text, this.respond, this.priority);
  final String text;
  final bool respond;
  final ObservationPriority priority;
}

class FakeBridge implements LiveBridge {
  final controller = StreamController<BridgeEvent>.broadcast();
  final observations = <Obs>[];
  String? prompt;
  int rollovers = 0;
  bool failRollover = false;
  bool failConnect = false;

  @override
  Stream<BridgeEvent> get events => controller.stream;

  @override
  Future<void> connect({
    required String systemPrompt,
    required List<ToolDef> tools,
  }) async {
    if (failConnect) throw StateError('no network');
    prompt = systemPrompt;
  }

  @override
  Future<void> rollover(String systemPrompt) async {
    rollovers++;
    if (failRollover) throw StateError('still down');
    prompt = systemPrompt;
  }

  @override
  void sendObservation(
    String text, {
    required bool respond,
    bool fromPage = false,
    ObservationPriority priority = ObservationPriority.normal,
    int? maxOutputTokens,
    DateTime? expiresAt,
    void Function(String responseId)? onPlaybackStart,
  }) => observations.add(Obs(text, respond, priority));

  @override
  void cancelCurrentResponse() {}
  @override
  void setListenMode(ListenMode mode) {}
  @override
  void sendToolResult(
    String callId,
    Map<String, Object?> result, {
    bool respond = true,
  }) {}
  @override
  void pushMicAudio(Uint8List pcm16) {}
  @override
  Future<void> close() async => closed = true;
  bool closed = false;
}

class FakeMic implements MicInput {
  bool disposed = false;
  bool failDispose = false;
  @override
  Future<Stream<Uint8List>?> start() async =>
      StreamController<Uint8List>().stream;
  @override
  Future<void> dispose() async {
    disposed = true;
    if (failDispose) throw StateError('mic');
  }
}

class _CountingSink implements AudioSink {
  int written = 0;
  int flushed = 0;
  @override
  void write(Uint8List pcm16) => written++;
  @override
  Future<void> flush() async => flushed++;
}

/// 走完准备四步到组中：报数只在 guiding 被接受。
void toGuiding(CoachRuntime rt) {
  rt.machine
    ..go(TrainingState.prepareCameraGuide)
    ..go(TrainingState.prepareReadyCheck)
    ..go(TrainingState.prepareCountdown)
    ..go(TrainingState.guiding);
}

const _action = {
  'features': {
    'phase_labels': ['PUSHING', 'RETURNING'],
  },
};

const _facts = OpeningFacts(
  exerciseName: '蝴蝶机夹胸',
  firstExerciseOfDay: true,
  targetReps: 12,
  totalSets: 3,
  partOfDay: '晚上',
);

Future<void> pump() => Future<void>.delayed(Duration.zero);

void main() {
  test('只响应明确的逐下报数要求，最近的报数偏好覆盖旧偏好', () {
    expect(CoachRuntime.wantsEveryRepCount('每做一下就数一次'), isTrue);
    expect(CoachRuntime.wantsEveryRepCount('温柔些；请逐个报数'), isTrue);
    expect(CoachRuntime.wantsEveryRepCount('不用每一下都报数'), isFalse);
    expect(CoachRuntime.wantsEveryRepCount('逐个报数；少报数'), isFalse);
    expect(CoachRuntime.wantsEveryRepCount('帮我数数；多纠正动作'), isFalse);
  });
  // 录音插件需要测试绑定。
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (set, n) in [(1, 2), (2, 4), (2, 0), (2, null)]) {
    test(
      'restored progress: first Live query sees set $set and count $n',
      () async {
        final m = TrainingStateMachine(initial: TrainingState.forcedPause);
        final flow = SessionFlow(
          machine: m,
          exercises: const [PlannedExercise(name: '蝴蝶机夹胸', code: 'pec_fly')],
          sync: SessionSync(
            userId: () => '',
            restored: {
              'snapshot': <String, dynamic>{
                'current_set': set,
                'current_rep': ?n,
                'status': 'forcedpause',
              },
              'events': <Map<String, dynamic>>[],
              'attempt': 1,
            },
          ),
        );
        addTearDown(flow.dispose);
        late QwenLiveBridge bridge;
        late String atConnect;
        const task = LiveDelegation('q', '训练进度', []);
        final transports = <FakeTransport>[];
        bridge = QwenLiveBridge(
          audioSink: _CountingSink(),
          credentialFetch: stubCredential,
          transportFactory: ({required credential, required model}) async {
            atConnect = await bridge.onLiveTask!(task);
            final t = FakeTransport();
            transports.add(t);
            return t;
          },
        );
        final rt = (await CoachRuntime.start(
          action: _action,
          prompt: const TrainingPromptInput(),
          facts: _facts,
          link: ValueNotifier(CoachLink.idle),
          bridgeOverride: bridge,
          mic: FakeMic(),
          machine: m,
        ))!;
        addTearDown(rt.dispose);
        expect(atConnect, contains('第$set组'));
        if (n == null) {
          expect(atConnect, isNot(contains('计数0次')));
          expect(atConnect, contains('次数未记录'));
          return;
        }
        expect(atConnect, contains('计数$n次'));
        expect(flow.resumeFromRep, n);
        expect(rt.machine.state, TrainingState.forcedPause);
        expect(
          transports.single.sent.where(
            (v) => v['type'] == 'session.commentary.append',
          ),
          isEmpty,
        );
        flow.continueAfterForcedPause();
        rt.onSetStarted(12, startFrom: flow.resumeFromRep);
        rt.session.onPerception(
          RepPhaseEvent(0, phase: RepPhase.peak, repIndex: n + 1),
        );
        rt.session.onPerception(
          RepPhaseEvent(0, phase: RepPhase.end, repIndex: n + 1),
        );
        expect(flow.sync.snapshot.currentRep, n + 1);
        transports.single.sessionError = {
          'code': 'invalid_value',
          'message': 'reopen for test',
        };
        await bridge.rollover(bridge.currentInstructions!());
        expect(transports, hasLength(2));
        expect(atConnect, contains('第$set组，本组计数${n + 1}次'));
        flow.forcePause(atRep: n + 1);
        expect(await bridge.onLiveTask!(task), contains('计数${n + 1}次'));
        flow.restartSet();
        expect(flow.resumeFromRep, 0);
        expect(flow.sync.snapshot.currentRep, 0);
        flow.confirmReady();
        flow.countdownFinished();
        rt.onSetStarted(12);
        expect(await bridge.onLiveTask!(task), contains('第$set组，本组计数0次'));
        flow.finishSet(SetResult(setIndex: set, reps: 12, targetReps: 12));
        flow.next();
        flow.confirmReady();
        flow.countdownFinished();
        rt.onSetStarted(12);
        expect(await bridge.onLiveTask!(task), contains('第${set + 1}组，本组计数0次'));
      },
    );
  }

  test(
    'start connects and marks ready; the opening is asked at the ready check',
    () async {
      final bridge = FakeBridge();
      final link = ValueNotifier(CoachLink.idle);
      final seen = <CoachLink>[];
      link.addListener(() => seen.add(link.value));

      final rt = await CoachRuntime.start(
        config: const CoachConfig(),
        action: _action,
        prompt: const TrainingPromptInput(),
        facts: _facts,
        link: link,
        bridgeOverride: bridge,
        mic: FakeMic(),
      );

      expect(rt, isNotNull);
      expect(seen, [CoachLink.connecting, CoachLink.ready]);
      expect(rt!.machine.state, TrainingState.prepareDemo);
      expect(bridge.prompt, contains('蝴蝶机夹胸'));
      // 开场观察不在 start 发：页面走到 prepareReadyCheck 时才问。
      expect(bridge.observations, isEmpty);
      rt.machine
        ..go(TrainingState.prepareCameraGuide)
        ..go(TrainingState.prepareReadyCheck);
      rt.session.askReady(
        exerciseName: _facts.exerciseName,
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 3,
        partOfDay: '晚上',
      );
      final obs = bridge.observations.single;
      expect(obs.respond, isTrue);
      expect(obs.text, contains('当天第一个动作：蝴蝶机夹胸'));
      expect(obs.text, contains('现在是晚上'));
      await rt.dispose();
    },
  );

  test(
    'an action with no phase labels disables the coach and says so',
    () async {
      final link = ValueNotifier(CoachLink.idle);
      final rt = await CoachRuntime.start(
        action: const {'x': 1},
        prompt: const TrainingPromptInput(),
        facts: _facts,
        link: link,
        bridgeOverride: FakeBridge(),
        mic: FakeMic(),
      );
      expect(rt, isNull);
      expect(link.value, CoachLink.unavailable);
    },
  );

  test(
    'a failed connection leaves the coach unavailable, no exception',
    () async {
      final link = ValueNotifier(CoachLink.idle);
      final rt = await CoachRuntime.start(
        config: const CoachConfig(),
        action: _action,
        prompt: const TrainingPromptInput(),
        facts: _facts,
        link: link,
        bridgeOverride: FakeBridge()..failConnect = true,
        mic: FakeMic(),
      );
      expect(rt, isNull);
      expect(link.value, CoachLink.unavailable);
    },
  );

  test('a failed start releases what was already created', () async {
    final link = ValueNotifier(CoachLink.idle);
    final bridge = FakeBridge()..failConnect = true;
    final mic = FakeMic();
    final rt = await CoachRuntime.start(
      config: const CoachConfig(),
      action: _action,
      prompt: const TrainingPromptInput(),
      facts: _facts,
      link: link,
      bridgeOverride: bridge,
      mic: mic,
    );
    expect(rt, isNull);
    expect(bridge.closed, isTrue);
    expect(mic.disposed, isTrue);
  });

  test('dispose keeps cleaning up when one step throws', () async {
    final bridge = FakeBridge();
    final mic = FakeMic()..failDispose = true;
    final rt = (await CoachRuntime.start(
      config: const CoachConfig(),
      action: _action,
      prompt: const TrainingPromptInput(),
      facts: _facts,
      link: ValueNotifier(CoachLink.idle),
      bridgeOverride: bridge,
      mic: mic,
    ))!;
    await rt.dispose();
    expect(bridge.closed, isTrue);
  });

  test('a reconnect uses the prompt input updated mid-session', () async {
    final bridge = FakeBridge();
    final rt = (await CoachRuntime.start(
      config: const CoachConfig(),
      action: _action,
      prompt: const TrainingPromptInput(),
      facts: _facts,
      link: ValueNotifier(CoachLink.idle),
      bridgeOverride: bridge,
      mic: FakeMic(),
      tone: () {},

    ))!;
    rt.prompt = const TrainingPromptInput(
      goal: '增肌',
      injuryNotes: '膝盖旧伤',
      coachingPreferences: '每一下都报数',
    );
    expect(rt.session.orchestrator.prefersEveryRepCount, isTrue);
    rt.prompt = rt.prompt.copyWith(userReportedState: '今天不用每一下都报数');
    expect(rt.session.orchestrator.prefersEveryRepCount, isFalse);
    bridge.controller.add(const Disconnected('closed'));
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(bridge.rollovers, 1);
    expect(bridge.prompt, contains('增肌'));
    expect(bridge.prompt, contains('膝盖旧伤'));
    await rt.dispose();
  });

  test(
    'a drop rebuilds the session, plays the tone and restores progress without a new speech turn',
    () async {
      final bridge = FakeBridge();
      final link = ValueNotifier(CoachLink.idle);
      var tones = 0;
      final rt = (await CoachRuntime.start(
        config: const CoachConfig(),
        action: _action,
        prompt: const TrainingPromptInput(),
        facts: _facts,
        link: link,
        bridgeOverride: bridge,
        mic: FakeMic(),
        tone: () => tones++,

      ))!;
      toGuiding(rt);
      bridge.observations.clear();

      bridge.controller.add(const Disconnected('closed'));
      await Future<void>.delayed(const Duration(milliseconds: 1200));

      expect(tones, 1);
      expect(bridge.rollovers, 1);
      expect(link.value, CoachLink.ready);
      final obs = bridge.observations.single;
      expect(obs.text, contains('网络断了一下'));
      expect(obs.text, contains('已经做了0次'));
      expect(obs.respond, isFalse);
      await rt.dispose();
    },
  );

  test(
    'after a reconnect during rest the coach is not asked to speak',
    () async {
      final bridge = FakeBridge();
      final link = ValueNotifier(CoachLink.idle);
      final rt = (await CoachRuntime.start(
        config: const CoachConfig(),
        action: _action,
        prompt: const TrainingPromptInput(),
        facts: _facts,
        link: link,
        bridgeOverride: bridge,
        mic: FakeMic(),
        tone: () {},

      ))!;
      toGuiding(rt);
      rt.machine.go(TrainingState.resting);
      bridge.observations.clear();

      bridge.controller.add(const Disconnected('closed'));
      await Future<void>.delayed(const Duration(milliseconds: 1200));

      expect(bridge.observations.single.respond, isFalse);
      await rt.dispose();
    },
  );

  test('the screen counts confirmed reps, the coach counts peaks', () async {
    final bridge = FakeBridge();
    final rt = (await CoachRuntime.start(
      config: const CoachConfig(),
      action: _action,
      prompt: const TrainingPromptInput(),
      facts: _facts,
      link: ValueNotifier(CoachLink.idle),
      bridgeOverride: bridge,
      mic: FakeMic(),
    ))!;
    toGuiding(rt);
    rt.onSetStarted(12);
    bridge.observations.clear();

      // 屏幕数的是 SDK 确认的次数（completed_reps）；教练数顶点。
      final screen = RepCounterOffset();
      Map<String, dynamic> frame(String phase, int completed) => {
        'row': {'valid': true, 'phase': phase},
        'completed_reps': completed,
        'events': <Map<String, dynamic>>[],
      };
      var completed = 0;
      int lastSpoken() {
        final text = bridge.observations.last.text;
        return int.parse(RegExp(r'第(\d+)/12次').firstMatch(text)!.group(1)!);
      }

      void toPeak() {
        rt.onFrame(frame('PUSHING', completed));
        rt.onFrame(frame('RETURNING', completed));
      }

      void confirm() {
        completed++;
        rt.onFrame(frame('RETURNING', completed));
        screen.onSdkReps(completed);
      }

      for (var i = 0; i < 3; i++) {
        toPeak();
        confirm();
      }
      toPeak(); // 第 4 次到顶点，还没确认
      expect(lastSpoken(), 4);
      expect(screen.shown, 3);

      confirm(); // 第 4 次确认，屏幕数到 4
      expect(screen.shown, 4);
      toPeak();
      expect(lastSpoken(), 5, reason: '教练报的是屏幕的下一个数');
      confirm();
      expect(screen.shown, 5);
      await rt.dispose();
    },
  );

  test('link labels shown on the page match the states', () {
    expect(CoachLink.connecting.label, 'Lumi 连接中…');
    expect(CoachLink.ready.label, 'Lumi 在线');
    expect(CoachLink.unavailable.label, contains('计数和纠错照常'));
  });

  group('several exercises in one session', () {
    test(
      'switching to an exercise with other phase names keeps counting',
      () async {
        final bridge = FakeBridge();
        final rt = (await CoachRuntime.start(
          config: const CoachConfig(),
          action: _action,
          prompt: const TrainingPromptInput(),
          facts: _facts,
          link: ValueNotifier(CoachLink.idle),
          bridgeOverride: bridge,
          mic: FakeMic(),
        ))!;
        // 换到侧平举：相位是 RAISING / LOWERING。
        expect(
          rt.switchAction({
            'features': {
              'phase_labels': ['RAISING', 'LOWERING'],
            },
          }),
          isTrue,
        );
        toGuiding(rt);
        rt.onSetStarted(12);
        rt.onFrame({
          'row': {'valid': true, 'phase': 'RAISING'},
          'completed_reps': 0,
          'events': <Object>[],
        });
        rt.onFrame({
          'row': {'valid': true, 'phase': 'LOWERING'},
          'completed_reps': 0,
          'events': <Object>[],
        });
        expect(bridge.observations.last.text, contains('第1/12次'));
        await rt.dispose();
      },
    );

    test(
      'an exercise it cannot read is refused, the old one is kept',
      () async {
        final rt = (await CoachRuntime.start(
          config: const CoachConfig(),
          action: _action,
          prompt: const TrainingPromptInput(),
          facts: _facts,
          link: ValueNotifier(CoachLink.idle),
          bridgeOverride: FakeBridge(),
          mic: FakeMic(),
        ))!;
        final before = rt.adapter;
        expect(rt.switchAction({'x': 1}), isFalse);
        expect(identical(rt.adapter, before), isTrue);
        await rt.dispose();
      },
    );
  });

  group('a failed switch suspends perception', () {
    Future<CoachRuntime> start(FakeBridge bridge) async =>
        (await CoachRuntime.start(
          config: const CoachConfig(),
          action: _action,
          prompt: const TrainingPromptInput(),
          facts: _facts,
          link: ValueNotifier(CoachLink.idle),
          bridgeOverride: bridge,
          mic: FakeMic(),
        ))!;

    test('frames are ignored until a later switch succeeds', () async {
      final bridge = FakeBridge();
      final rt = await start(bridge);
      toGuiding(rt);
      rt.onSetStarted(12);
      expect(rt.switchAction({'x': 1}), isFalse);
      rt.suspendPerception();
      expect(rt.perceptionSuspended, isTrue);
      final before = bridge.observations.length;
      for (final p in ['RAISING', 'LOWERING']) {
        rt.onFrame({
          'row': {'valid': true, 'phase': p},
          'completed_reps': 0,
          'events': <Object>[],
        });
      }
      rt.onWristAlert(repId: 1, left: true);
      expect(bridge.observations.length, before);
      expect(
        rt.switchAction({
          'features': {
            'phase_labels': ['RAISING', 'LOWERING'],
          },
        }),
        isTrue,
      );
      expect(rt.perceptionSuspended, isFalse);
      rt.onSetStarted(12);
      for (final p in ['RAISING', 'LOWERING']) {
        rt.onFrame({
          'row': {'valid': true, 'phase': p},
          'completed_reps': 0,
          'events': <Object>[],
        });
      }
      expect(bridge.observations.last.text, contains('第1/12次'));
      await rt.dispose();
    });
  });

  group('corrections reach the coach through the runtime', () {
    Future<(CoachRuntime, FakeBridge)> started() async {
      final bridge = FakeBridge();
      final rt = await CoachRuntime.start(
        config: const CoachConfig(),
        action: _action,
        prompt: const TrainingPromptInput(),
        facts: _facts,
        link: ValueNotifier(CoachLink.idle),
        bridgeOverride: bridge,
        mic: FakeMic(),
      );
      toGuiding(rt!);
      rt.onSetStarted(12);
      return (rt, bridge);
    }

    Map<String, dynamic> frame(
      String phase, {
      List<Map<String, dynamic>> errors = const [],
    }) => {
      'row': {'valid': true, 'phase': phase},
      'completed_reps': 0,
      'events': <Object>[],
      'errors': errors,
    };

    test('SDK errors on adjacent reps can change focus immediately after audio drains', () async {
      final transport = FakeTransport();
      final sink = _CountingSink();
      final rt = (await CoachRuntime.start(
        config: const CoachConfig(),
        action: _action,
        prompt: const TrainingPromptInput(),
        facts: _facts,
        link: ValueNotifier(CoachLink.idle),
        bridgeOverride: QwenLiveBridge(
          transportFactory: transportFor(transport),
          audioSink: sink,
          credentialFetch: stubCredential,
        ),
        mic: FakeMic(),
      ))!;
      addTearDown(rt.dispose);
      toGuiding(rt);
      rt.onSetStarted(12);

      final result = frame(
        'PUSHING',
        errors: [
          {
            'code': 'shoulder_shrug',
            'repId': 1,
            'side': 'right',
            'message': '放松右肩',
          },
        ],
      );
      rt.onFrame(result);
      rt.onFrame(result);
      await pump();

      expect(rt.session.orchestrator.repCount, 0);
      final text = transport.prompts.single;
      expect(text, contains('耸肩'));
      expect(text, contains('右侧'));
      expect(text, contains('放松右肩'));
      expect(text, isNot(contains('你的回合：')));

      final drained = rt.bridge.events
          .firstWhere((event) => event is CoachAudioEnd)
          .timeout(const Duration(seconds: 3));
      transport.voice('右肩放松一点，再来。');
      await drained;
      await pump();
      expect(sink.written, 1);

      rt.onFrame(frame('PUSHING', errors: [
        {'code': 'elbow_height_open', 'repId': 2, 'message': '肘抬高一点'},
      ]));
      await pump();
      expect(transport.prompts, hasLength(2));
      final next = transport.prompts.last;
      expect(next, contains('观察到：手肘高度不对'));
      expect(next, contains('检测所属动作：2'));
      expect(next, contains('肘抬高一点'));
      expect(next, contains('先前的教练转写'));
      expect(next, isNot(contains('确认改善：')));
      expect(sink.written, 1, reason: '传入观察本身不生成本地语音');
    });

    test('a wrist alert is told to the coach before the count', () async {
      final (rt, bridge) = await started();
      rt.onFrame(frame('PUSHING'));
      rt.onWristAlert(repId: 1, right: true);
      await pump();
      expect(rt.session.orchestrator.repCount, 0);
      final text = bridge.observations.last.text;
      expect(text, contains('塌腕'));
      expect(text, contains('右手'));
      await rt.dispose();
    });

    test(
      'a per-frame SDK error is told to the coach before the count',
      () async {
        final (rt, bridge) = await started();
        rt.onFrame(
          frame(
            'PUSHING',
            errors: [
              {
                'code': 'shoulder_shrug',
                'repId': 1,
                'side': null,
                'message': '请放松肩膀',
                'eventId': '1:shoulder_shrug',
              },
            ],
          ),
        );
        await pump();
        expect(rt.session.orchestrator.repCount, 0);
        expect(bridge.observations.last.text, contains('耸肩'));
        await rt.dispose();
      },
    );

    test('a wrist alert with both wrists fine says nothing', () async {
      final (rt, bridge) = await started();
      rt.onFrame(frame('PUSHING'));
      rt.onWristAlert(repId: 1, left: false, right: false);
      rt.onFrame(frame('RETURNING'));
      expect(bridge.observations.last.text, isNot(contains('塌腕')));
      await rt.dispose();
    });

    test(
      'coach mute reaches the real bridge: silent, and he can unmute',
      () async {
        final transport = FakeTransport();
        final sink = _CountingSink();
        final rt = (await CoachRuntime.start(
          config: const CoachConfig(),
          action: _action,
          prompt: const TrainingPromptInput(),
          facts: _facts,
          link: ValueNotifier(CoachLink.idle),
          bridgeOverride: QwenLiveBridge(
            transportFactory: transportFor(transport),
            audioSink: sink,
            credentialFetch: stubCredential,
          ),
          mic: FakeMic(),
        ))!;

        // 测外放静音，而不是准备确认。只有进入正式带练才放行自由的双工回复。
        rt.session.machine
          ..go(TrainingState.prepareCameraGuide)
          ..go(TrainingState.prepareReadyCheck)
          ..go(TrainingState.prepareCountdown)
          ..go(TrainingState.guiding);
        rt.setCoachMuted(true);
        transport.voice('静音时不播放');
        await pump();
        expect(sink.written, 0);

        rt.setCoachMuted(false);
        transport.voice('恢复外放声音');
        await pump();
        expect(sink.written, 1);
        await rt.dispose();
      },
    );

    test('errors are dropped outside a set, not told to the coach', () async {
      final (rt, bridge) = await started();
      // 收尾后页面把状态迁到休息：休息里不做纠正。
      rt.onSetStopped();
      rt.machine.go(TrainingState.resting);
      final before = bridge.observations.length;
      rt.onWristAlert(repId: 1, right: true);
      expect(bridge.observations.length, before);
      expect(rt.session.orchestrator.droppedFormErrors, 1);
      await rt.dispose();
    });
  });
}
