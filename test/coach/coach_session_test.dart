import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';

import 'package:flutter_lina/coach/coach_config.dart';
import 'package:flutter_lina/coach/coach_session.dart';
import 'package:flutter_lina/coach/orchestrator.dart';
import 'package:flutter_lina/coach/perception_event.dart';
import 'package:flutter_lina/coach/screen_awake.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/voice/live/live_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

class Obs {
  Obs(this.text, this.respond, this.priority);
  final String text;
  final bool respond;
  final ObservationPriority priority;
}

class FakeBridge implements LiveBridge, WorkoutTransitionFeedback {
  final controller = StreamController<BridgeEvent>.broadcast();
  final observations = <Obs>[];
  final toolResults = <String, Map<String, Object?>>{};
  final modes = <ListenMode>[];
  final continuedTransitions = <String, bool>{};
  @override
  bool hasPlayableCall(String callId) => false;
  int cancels = 0;
  void Function(String)? playback;

  @override
  Stream<BridgeEvent> get events => controller.stream;
  @override
  void sendObservation(
    String text, {
    required bool respond,
    bool fromPage = false,
    ObservationPriority priority = ObservationPriority.normal,
    int? maxOutputTokens,
    DateTime? expiresAt,
    void Function(String responseId)? onPlaybackStart,
  }) { observations.add(Obs(text, respond, priority)); playback = onPlaybackStart; }
  @override
  void cancelCurrentResponse() => cancels++;
  @override
  void setListenMode(ListenMode mode) => modes.add(mode);
  @override
  void sendToolResult(
    String callId,
    Map<String, Object?> result, {
    bool respond = true,
    bool continueTransition = false,
  }) {
    if (continueTransition) continuedTransitions[callId] = true;
    toolResults[callId] = result;
    toolReplies[callId] = respond;
  }

  final toolReplies = <String, bool>{};
  @override
  Future<void> connect({
    required String systemPrompt,
    required List<ToolDef> tools,
  }) async {}
  @override
  Future<void> rollover(String systemPrompt) async {}
  @override
  void pushMicAudio(Uint8List pcm16) {}
  @override
  Future<void> close() async {}
}

class NoWakelock implements WakelockBackend {
  @override
  Future<void> enable() async {}
  @override
  Future<void> disable() async {}
}

Future<void> pump() => Future<void>.delayed(Duration.zero);

void main() {
  late FakeBridge bridge;
  late TrainingStateMachine machine;
  late Orchestrator orchestrator;
  late CoachSession session;
  late List<String> safety;
  late DateTime now;

  /// 重建会话（换初始状态）。先解散旧会话，避免两个会话同时听同一个桥。
  Future<void> rebuild({TrainingState initial = TrainingState.guiding}) async {
    await session.dispose();
    machine = TrainingStateMachine(initial: initial);
    orchestrator = Orchestrator(bridge: bridge, machine: machine);
    session = CoachSession(
      bridge: bridge,
      machine: machine,
      orchestrator: orchestrator,
      screenAwake: ScreenAwake(backend: NoWakelock()),
      onSafety: safety.add,
    );
  }

  setUp(() {
    bridge = FakeBridge();
    machine = TrainingStateMachine(initial: TrainingState.guiding);
    now = DateTime(2026, 12, 7, 12);
    orchestrator = Orchestrator(bridge: bridge, machine: machine, clock: () => now);
    safety = [];
    session = CoachSession(
      bridge: bridge,
      machine: machine,
      orchestrator: orchestrator,
      screenAwake: ScreenAwake(backend: NoWakelock()),
      onSafety: safety.add,
    );
    session.startSet(targetReps: 12);
  });

  tearDown(() async {
    await session.dispose();
    await bridge.controller.close();
  });

  void call(String name, [Map<String, Object?> args = const {}]) {
    bridge.controller.add(
      ToolCallEvent(ToolCall(callId: 'c-$name', name: name, arguments: args)),
    );
  }

  /// 一次完整动作：顶点报数 + 这一次的错误（错误在顶点后到，并入下一次观察）。
  void repWith(int rep, {bool error = true}) {
    session.onPerception(RepPhaseEvent(0, phase: RepPhase.peak, repIndex: rep));
    if (error) {
      session.onPerception(FormErrorEvent(0, errorType: '塌腕', repIndex: rep));
    }
  }

  int told(String needle) =>
      bridge.observations.where((o) => o.text.contains(needle)).length;

  group('组中连续带教', () {
    for (final ms in [250, 3500, 3600, 3700]) {
      test('播完纠错后 ${ms}ms 的普通动作仍有可选开口机会', () async {
        repWith(1);
        await pump();
        bridge.controller.add(const CoachTranscript('r1', '手腕立住'));
        bridge.controller.add(const CoachAudioEnd('r1'));
        await pump();
        now = now.add(Duration(milliseconds: ms));
        repWith(2, error: false);
        final next = bridge.observations.last;
        expect(next.respond, isTrue);
        expect(next.priority, ObservationPriority.normal);
        expect(next.text, contains('第2/12次'));
        expect(next.text, contains('“手腕立住”'));
        expect(next.text, isNot(contains('[需要回应]')));
      });
    }

    test('当前组明确要求逐下报数时，不跳拍，进入下一组后恢复', () async {
      call('set_rep_count_preference', {'every_rep': true, 'scope': 'set'});
      await pump();
      expect(orchestrator.prefersEveryRepCount, isTrue);
      repWith(1);
      await pump();
      bridge.controller.add(const CoachAudioEnd('error'));
      await pump();
      repWith(2, error: false);
      expect(bridge.observations.last.respond, isTrue);
      expect(bridge.observations.last.text, contains('用户明确要求逐下报数'));
      orchestrator.prefersEveryRepCount = false; // 档案刷新不能覆盖当前组。
      expect(orchestrator.prefersEveryRepCount, isTrue);
      session.startSet(targetReps: 12);
      expect(orchestrator.prefersEveryRepCount, isFalse);
    });

    test('听到偏好不冒充已办理；本组取消不擦掉其他组的偏好', () async {
      bridge.controller.add(const UserTranscript('我刚做了几个？'));
      bridge.controller.add(const UserTranscript('这组每一下都帮我数。'));
      await pump();
      expect(orchestrator.prefersEveryRepCount, isFalse);
      expect(bridge.toolResults, isEmpty);

      call('set_rep_count_preference', {'every_rep': true, 'scope': 'session'});
      await pump();
      bridge.controller.add(const UserTranscript('这组不用再数了。'));
      await pump();
      expect(orchestrator.prefersEveryRepCount, isTrue);
      call('set_rep_count_preference', {'every_rep': false, 'scope': 'set'});
      await pump();
      expect(orchestrator.prefersEveryRepCount, isFalse);
      expect(bridge.toolResults['c-set_rep_count_preference'],
          {'ok': true, 'every_rep': false, 'scope': 'set'});
      session.startSet(targetReps: 12);
      expect(orchestrator.prefersEveryRepCount, isTrue);
    });

    test('组间设置本场逐下报数会确认，下一组继续采用', () async {
      machine.go(TrainingState.resting);
      call('set_rep_count_preference', {'every_rep': true, 'scope': 'session'});
      await pump();
      expect(bridge.toolReplies['c-set_rep_count_preference'], isTrue);
      session.startSet(targetReps: 12);
      expect(orchestrator.prefersEveryRepCount, isTrue);
    });
  });

  group('safety', () {
    test(
      'pain interrupts speech, pauses counting and asks the coach to stop him',
      () async {
        bridge.controller.add(const UserTranscript('我膝盖有点疼'));
        await pump();
        expect(bridge.cancels, 1);
        expect(safety, ['我膝盖有点疼']);
        final obs = bridge.observations.last;
        expect(obs.priority, ObservationPriority.safety);
        expect(obs.respond, isTrue);
        expect(obs.text, contains('立刻建议他停下'));
        expect(obs.text, contains('不要鼓励坚持'));

        // 之后的感知事件不再计数。
        final before = bridge.observations.length;
        session.onPerception(
          const RepPhaseEvent(0, phase: RepPhase.peak, repIndex: 1),
        );
        expect(bridge.observations.length, before);
        expect(orchestrator.repCount, 0);
      },
    );

    test('negated sentence does not trigger', () async {
      bridge.controller.add(const UserTranscript('一点都不疼'));
      await pump();
      expect(bridge.cancels, 0);
      expect(safety, isEmpty);
    });

    test('pain is recognised in rest too', () async {
      machine.go(TrainingState.resting);
      bridge.controller.add(const UserTranscript('肩膀好痛'));
      await pump();
      expect(safety, isNotEmpty);
    });

    test('after the training is over there is no safety path', () async {
      machine.go(TrainingState.completed);
      bridge.controller.add(const UserTranscript('我膝盖疼'));
      await pump();
      expect(safety, isEmpty);
      expect(bridge.cancels, 0);
    });

    test('starting a new set clears the safety hold', () async {
      bridge.controller.add(const UserTranscript('好痛'));
      await pump();
      expect(session.safetyActive, isTrue);
      session.startSet(targetReps: 12);
      expect(session.safetyActive, isFalse);
    });
  });

  group('safety hold release', () {
    test(
      'hurt -> forced pause -> continue lets perception through again',
      () async {
        bridge.controller.add(const UserTranscript('我膝盖有点疼'));
        await pump();
        machine.go(TrainingState.forcedPause);
        expect(session.safetyActive, isTrue, reason: '进暂停不解除');
        machine.go(TrainingState.guiding);
        expect(session.safetyActive, isFalse);
        final last = bridge.observations.last;
        expect(last.text, contains('恢复训练'));
        expect(last.respond, isFalse);
        final before = bridge.observations.length;
        session.onPerception(
          const RepPhaseEvent(0, phase: RepPhase.peak, repIndex: 1),
        );
        expect(bridge.observations.length, greaterThan(before));
      },
    );

    test('entering the rest clears the hold without a coach note', () async {
      bridge.controller.add(const UserTranscript('好痛'));
      await pump();
      final n = bridge.observations.length;
      machine.go(TrainingState.resting);
      expect(session.safetyActive, isFalse);
      expect(bridge.observations.length, n);
    });
  });

  group('end_session confirmation expires', () {
    test('a stale ask cannot finish after unrelated speech', () async {
      var finished = 0;
      session.onFinishRequested = (_) => finished++;
      call('end_session');
      await pump();
      expect(bridge.toolResults['c-end_session']!['ok'], isFalse);
      bridge.controller.add(const UserTranscript('嗯，我再想想'));
      await pump();
      bridge.controller.add(const UserTranscript('再来一组吧'));
      await pump();
      call('end_session');
      await pump();
      expect(finished, 0);
      expect(bridge.toolResults['c-end_session']!['ok'], isFalse);
    });

    test('the very next answer still lets the second call through', () async {
      var finished = 0;
      session.onFinishRequested = (_) => finished++;
      call('end_session');
      await pump();
      bridge.controller.add(const UserTranscript('好，结束吧'));
      await pump();
      call('end_session');
      await pump();
      expect(finished, 1);
      expect(bridge.toolResults['c-end_session']!['ok'], isTrue);
    });

    test(
      'a successful finish stays quiet (the farewell speaks), a refusal asks',
      () async {
        session.onFinishRequested = (_) {};
        call('end_session');
        await pump();
        // 第一次被拒绝：要让教练开口去问他。
        expect(bridge.toolReplies['c-end_session'], isTrue);
        expect(
          bridge.toolResults['c-end_session']!['reason'],
          contains('确认'),
        );
        bridge.controller.add(const UserTranscript('好，结束吧'));
        await pump();
        call('end_session');
        await pump();
        // 成功：结束语由 sayFarewell 说，工具结果不再另说一句。
        expect(bridge.toolReplies['c-end_session'], isFalse);
      },
    );

    test('pain after the ask voids it', () async {
      var finished = 0;
      session.onFinishRequested = (_) => finished++;
      call('end_session');
      await pump();
      bridge.controller.add(const UserTranscript('膝盖疼'));
      await pump();
      bridge.controller.add(const UserTranscript('嗯'));
      await pump();
      call('end_session');
      await pump();
      expect(finished, 0);
    });

    test('a state change voids the ask', () async {
      var finished = 0;
      session.onFinishRequested = (_) => finished++;
      call('end_session');
      await pump();
      machine.go(TrainingState.resting); // 状态变了，之前问过的不算数
      bridge.controller.add(const UserTranscript('好，结束吧'));
      await pump();
      call('end_session');
      await pump();
      expect(finished, 0);
      expect(bridge.toolResults['c-end_session']!['ok'], isFalse);
    });

    test('without a session there is nothing to end', () async {
      await rebuild(initial: TrainingState.completed);
      call('end_session');
      await pump();
      expect(bridge.toolResults['c-end_session']!['reason'], '现在没有训练');
    });
  });

  group('he talks during training', () {
    test('mid-set: the server already answers him, we add nothing', () async {
      // 全量收音：服务端在他说完的那一刻就自动回他了，转写晚到再要一条回复只会重复。
      bridge.controller.add(const UserTranscript('这个重量是不是太轻了'));
      await pump();
      expect(bridge.observations, isEmpty);
    });

    test('a transcript that arrives right after a tool call adds nothing', () async {
      // 他说「继续」：模型调了工具，工具结果已经让她开口，晚几十毫秒到的转写不能再顶掉它。
      machine.go(TrainingState.resting);
      bridge.controller.add(
        const ToolCallEvent(
          ToolCall(callId: 'x', name: 'extend_rest', arguments: {'seconds': 30}),
        ),
      );
      await pump();
      final before = bridge.observations.length;
      bridge.controller.add(const UserTranscript('再休息一会儿'));
      await pump();
      expect(bridge.observations.length, before);
    });

    test('resting: she still answers', () async {
      machine.go(TrainingState.resting);
      bridge.controller.add(const UserTranscript('下一组我想加点重量'));
      await pump();
      expect(bridge.observations.last.text, contains('他在组间休息'));
      expect(bridge.observations.last.respond, isTrue);
    });

    test('paused: he is told what his choices are', () async {
      machine.go(TrainingState.forcedPause);
      bridge.controller.add(const UserTranscript('我不想做了'));
      await pump();
      expect(bridge.observations.last.text, contains('这一组暂停着'));
    });

    test('pain still goes to the safety path, not a normal answer', () async {
      bridge.controller.add(const UserTranscript('我膝盖疼'));
      await pump();
      expect(bridge.observations.last.priority, ObservationPriority.safety);
    });

    test('after the training is over she does not answer', () async {
      machine.go(TrainingState.completed);
      final n = bridge.observations.length;
      bridge.controller.add(const UserTranscript('今天练得怎么样'));
      await pump();
      expect(bridge.observations.length, n);
    });

    test(
      'what he says while getting ready is told as not started yet',
      () async {
        await rebuild(initial: TrainingState.prepareDemo);
        bridge.controller.add(const UserTranscript('我准备好了'));
        await pump();
        expect(bridge.observations.last.text, contains('还没开始'));
      },
    );
  });

  group('demo and camera guide openings', () {
    test('introduceDemo makes the coach speak during the demo page', () async {
      await rebuild(initial: TrainingState.prepareDemo);
      session.introduceDemo(
        exerciseName: '蝴蝶机夹胸',
        switchingExercise: false,
      );
      final obs = bridge.observations.single;
      expect(obs.respond, isTrue);
      expect(obs.priority, ObservationPriority.high);
      expect(obs.text, contains('蝴蝶机夹胸'));
      expect(obs.text, contains('主动开始带教'));
    });

    test('guideCamera makes the coach speak on the camera page', () async {
      await rebuild(initial: TrainingState.prepareCameraGuide);
      session.guideCamera(exerciseName: '蝴蝶机夹胸');
      final obs = bridge.observations.single;
      expect(obs.respond, isTrue);
      expect(obs.priority, ObservationPriority.high);
      expect(obs.text, contains('摆放手机'));
    });

    test('both do nothing outside their own page', () async {
      await rebuild(initial: TrainingState.prepareReadyCheck);
      session.introduceDemo(
        exerciseName: 'x',
        switchingExercise: false,
      );
      session.guideCamera(exerciseName: 'x');
      expect(bridge.observations, isEmpty);
    });
  });

  group('askReady and countdown', () {
    test('askReady asks the coach to speak with the real facts', () async {
      await rebuild(initial: TrainingState.prepareReadyCheck);
      session.askReady(
        exerciseName: '蝴蝶机夹胸',
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 3,
        nickname: '小雨',
      );
      final obs = bridge.observations.single;
      expect(obs.respond, isTrue);
      expect(obs.priority, ObservationPriority.high);
      expect(obs.text, contains('当天第一个动作：蝴蝶机夹胸'));
      expect(obs.text, contains('他叫小雨'));
      expect(obs.text, contains('3组，每组12次'));
      expect(obs.text, contains('准备好了吗'));
      expect(orchestrator.targetReps, 12);
    });

    test('a later exercise is introduced as a switch, not a greeting', () async {
      await rebuild(initial: TrainingState.prepareReadyCheck);
      session.askReady(
        exerciseName: '箭步蹲',
        firstExerciseOfDay: false,
        targetReps: 12,
        totalSets: 2,
      );
      expect(bridge.observations.single.text, contains('换到下一个动作：箭步蹲'));
    });

    test('askReady carries the key point and the usual mistake', () async {
      await rebuild(initial: TrainingState.prepareReadyCheck);
      session.askReady(
        exerciseName: '蝴蝶机夹胸',
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 3,
        keyPoint: '肩胛后收',
        usualError: '塌腕',
      );
      final text = bridge.observations.single.text;
      expect(text, contains('肩胛后收'));
      expect(text, contains('塌腕'));
    });

    test('askReady outside the ready check does nothing', () async {
      session.askReady(
        exerciseName: 'x',
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 3,
      );
      expect(bridge.observations, isEmpty);
    });

    test('form errors and peaks are ignored before the set', () async {
      await rebuild(initial: TrainingState.prepareReadyCheck);
      session.onPerception(const FormErrorEvent(0, errorType: '塌腕', repIndex: 1));
      session.onPerception(
        const RepPhaseEvent(0, phase: RepPhase.peak, repIndex: 1),
      );
      expect(bridge.observations, isEmpty);
      expect(orchestrator.droppedFormErrors, 1);
      expect(orchestrator.repCount, 0);
    });

    test('beginCountdown asks for the 3-2-1 only in the countdown', () async {
      await rebuild(initial: TrainingState.prepareCountdown);
      session.beginCountdown();
      final obs = bridge.observations.single;
      expect(obs.respond, isTrue);
      expect(obs.text, contains('简短回应他的确认'));
      expect(obs.text, contains('同一句话'));
      expect(obs.text, contains('3、2、1，开始'));
      await rebuild();
      final n = bridge.observations.length;
      session.beginCountdown(); // guiding：不该再带倒数
      expect(bridge.observations.length, n);
    });
  });

  group('hard error thresholds', () {
    test('4 in a row warns once, 6 forces the pause from code', () async {
      var forced = 0;
      session.onForcePauseRequested = () {
        forced++;
        machine.tryGo(TrainingState.forcedPause);
      };
      for (var rep = 1; rep <= 6; rep++) {
        repWith(rep);
      }
      expect(told('达到预警线'), 1, reason: '同一连续段只预警一次');
      expect(told('系统已强制暂停'), 1);
      expect(forced, 1);
      expect(machine.state, TrainingState.forcedPause);
      expect(session.consecutiveErrors, 6);
    });

    test('warning and forced pause name the main error', () async {
      session.onForcePauseRequested = () =>
          machine.tryGo(TrainingState.forcedPause);
      for (var rep = 1; rep <= 6; rep++) {
        repWith(rep);
      }
      final warn = bridge.observations.firstWhere(
        (o) => o.text.contains('达到预警线'),
      );
      expect(warn.text, contains('「塌腕」'));
      final pause = bridge.observations.firstWhere(
        (o) => o.text.contains('系统已强制暂停'),
      );
      expect(pause.text, contains('「塌腕」'));
    });

    test('dispute_error tool silences that error and says which', () async {
      repWith(1);
      call('dispute_error', {'error': '塌腕'});
      await pump();
      expect(bridge.toolResults['c-dispute_error'], {
        'ok': true,
        'error': '塌腕',
      });
      final n = bridge.observations.length;
      repWith(2);
      final text = bridge.observations.skip(n).map((o) => o.text).join('\n');
      expect(text, isNot(contains('塌腕')), reason: '本组不再提');
    });

    test('dispute_error is denied for empty, long names or after the end',
        () async {
      call('dispute_error', {'error': ''});
      await pump();
      expect(bridge.toolResults['c-dispute_error']!['ok'], isFalse);
      call('dispute_error', {'error': '一二三四五六七八九十一二三四五六七八九十一'});
      await pump();
      expect(bridge.toolResults['c-dispute_error']!['ok'], isFalse);
      machine.go(TrainingState.completed);
      call('dispute_error', {'error': '塌腕'});
      await pump();
      expect(bridge.toolResults['c-dispute_error']!['ok'], isFalse);
    });

    test('one clean rep breaks the run: two short runs do not force a pause', () async {
      var forced = 0;
      session.onForcePauseRequested = () => forced++;
      for (var rep = 1; rep <= 4; rep++) {
        repWith(rep);
      }
      repWith(5, error: false);
      // 最新一次的纠错可能还在路上（SDK 晚到），这时还不算断。
      expect(session.consecutiveErrors, 4);
      repWith(6, error: false); // 再一次也干净：这一段确实断了
      expect(session.consecutiveErrors, 0);
      for (var rep = 7; rep <= 10; rep++) {
        repWith(rep);
      }
      expect(forced, 0, reason: '两段各 4 次，都没到 6');
      expect(machine.state, TrainingState.guiding);
      expect(session.consecutiveErrors, 4);
    });

    test('continuing after the pause re-arms the thresholds', () async {
      session.onForcePauseRequested = () =>
          machine.tryGo(TrainingState.forcedPause);
      for (var rep = 1; rep <= 6; rep++) {
        repWith(rep);
      }
      expect(machine.state, TrainingState.forcedPause);
      machine.go(TrainingState.guiding);
      session.startSet(targetReps: 12, continuing: true);
      expect(session.consecutiveErrors, 0);
      // 接着做：错误从新的次数重新累计，阈值重新武装。
      orchestrator.repCount = 6;
      for (var rep = 7; rep <= 10; rep++) {
        repWith(rep);
      }
      expect(told('达到预警线'), 2);
    });

    test('errors outside guiding are dropped, not counted', () async {
      machine.go(TrainingState.resting);
      session.onPerception(const FormErrorEvent(0, errorType: '塌腕', repIndex: 1));
      expect(orchestrator.droppedFormErrors, 1);
      expect(session.consecutiveErrors, 0);
      expect(bridge.observations, isEmpty);
    });
  });

  group('listen mode follows the state', () {
    test(
      'only done is muted, demo, camera guide, countdown, rest and pause intent-only',
      () async {
        bridge.modes.clear(); // 先清掉旧会话的记录，只数新会话按状态设的收音
        await rebuild(initial: TrainingState.prepareDemo);
        machine
          ..go(TrainingState.prepareCameraGuide)
          ..go(TrainingState.prepareReadyCheck)
          ..go(TrainingState.prepareCountdown)
          ..go(TrainingState.guiding)
          ..go(TrainingState.resting)
          ..go(TrainingState.prepareReadyCheck)
          ..go(TrainingState.prepareCountdown) // 休息里不能直接进暂停，先回倒计时
          ..go(TrainingState.guiding)
          ..go(TrainingState.forcedPause)
          ..go(TrainingState.guiding)
          ..go(TrainingState.completed);
        expect(bridge.modes, [
          ListenMode.intentOnly, // 建会话时：prepareDemo
          ListenMode.intentOnly, // prepareCameraGuide
          ListenMode.full, // prepareReadyCheck
          ListenMode.countdown, // prepareCountdown
          ListenMode.full, // guiding
          ListenMode.intentOnly, // resting
          ListenMode.full, // prepareReadyCheck
          ListenMode.countdown, // prepareCountdown
          ListenMode.full, // guiding
          ListenMode.intentOnly, // forcedPause
          ListenMode.full, // guiding
          ListenMode.muted, // completed
        ]);
      },
    );
  });

  group('tools', () {
    test('start_set in rest triggers the page callback', () async {
      machine.go(TrainingState.resting);
      var started = false;
      session.onStartSetRequested = () => started = true;
      call('start_set');
      await pump();
      expect(started, isTrue);
      expect(bridge.toolResults['c-start_set'], {'ok': true});
    });

    test('start_set is refused in the middle of a set', () async {
      call('start_set');
      await pump();
      expect(bridge.toolResults['c-start_set']!['ok'], false);
      expect(
        bridge.toolResults['c-start_set']!['reason'],
        '现在不是开始下一组的时候',
      );
    });

    test('start_set on the pause page means continue', () async {
      machine.go(TrainingState.forcedPause);
      call('start_set');
      await pump();
      expect(bridge.toolResults['c-start_set'], {'ok': true});
      expect(machine.state, TrainingState.guiding);
    });

    test('start_set while recognition is stalled resumes it', () async {
      session.isRecognitionPaused = () => true;
      var resumed = 0;
      session.onResumeRequested = () {
        resumed++;
        return true;
      };
      call('start_set');
      await pump();
      expect(resumed, 1);
      expect(bridge.toolResults['c-start_set'], {'ok': true});
      expect(machine.state, TrainingState.guiding);
    });

    test('confirm_ready only works at the ready check', () async {
      call('confirm_ready');
      await pump();
      expect(bridge.toolResults['c-confirm_ready']!['ok'], false);

      await rebuild(initial: TrainingState.prepareReadyCheck);
      var confirmed = 0;
      session.onReadyConfirmed = () {
        confirmed++;
        machine.tryGo(TrainingState.prepareCountdown);
      };
      session.askReady(exerciseName: '推胸', firstExerciseOfDay: true, targetReps: 10, totalSets: 1);
      bridge.playback!('ready-question');
      bridge.controller.add(const UserSpeechStart());
      call('confirm_ready');
      await pump();
      expect(confirmed, 1);
      expect(bridge.toolResults['c-confirm_ready'], {'ok': true});
      expect(machine.state, TrainingState.prepareCountdown);
    });

    test('pause then resume goes back to where he was', () async {
      call('pause');
      await pump();
      expect(machine.state, TrainingState.forcedPause);
      expect(bridge.toolResults['c-pause'], {'ok': true});
      call('pause');
      await pump();
      expect(bridge.toolResults['c-pause']!['reason'], '已经是暂停的');
      call('resume');
      await pump();
      expect(machine.state, TrainingState.guiding);
      expect(bridge.toolResults['c-resume'], {'ok': true});
      call('resume');
      await pump();
      expect(bridge.toolResults['c-resume']!['reason'], '现在没有暂停');
    });

    test('pause/resume 真实迁移标记延续原声段，且 get_current_workout 只读返回实时进度并允许开口', () async {
      orchestrator.repCount = 2;
      call('pause');
      await pump();
      expect(bridge.continuedTransitions['c-pause'], isTrue);
      expect(bridge.toolReplies['c-pause'], isTrue);

      call('get_current_workout');
      await pump();
      expect(bridge.toolResults['c-get_current_workout'], {
        'ok': true,
        'stage': 'forcedPause',
        'stage_summary': '这一组已暂停，等他选再试、跳过或结束',
        'set': 1,
        'target_reps': 12,
        'reps': 2,
        'reps_recorded': true,
        'every_rep_count': false,
      });
      expect(
        bridge.toolReplies['c-get_current_workout'],
        isTrue,
        reason: '暂停页询问做了几个必须允许教练有声回答，不能静音吞掉',
      );
      expect(machine.state, TrainingState.forcedPause, reason: '只读查询绝不擅自恢复');

      call('confirm_ready');
      await pump();
      expect(bridge.toolResults['c-confirm_ready']!['ok'], isFalse);
      expect(
        bridge.toolResults['c-confirm_ready']!['reason'],
        contains('resume'),
      );

      call('resume');
      await pump();
      expect(bridge.continuedTransitions['c-resume'], isTrue);
      expect(machine.state, TrainingState.guiding);
    });

    test('pause outside a set is refused', () async {
      machine.go(TrainingState.resting);
      call('pause');
      await pump();
      expect(
        bridge.toolResults['c-pause']!['reason'],
        '现在没有在做的一组，没有可暂停的',
      );
      expect(bridge.continuedTransitions, isEmpty);
    });

    test('the page can veto a pause or a resume', () async {
      session.onPauseRequested = () => false;
      call('pause');
      await pump();
      expect(bridge.toolResults['c-pause']!['reason'], '没能暂停');
      expect(machine.state, TrainingState.guiding);

      machine.go(TrainingState.forcedPause);
      session.onResumeRequested = () => false;
      call('resume');
      await pump();
      expect(bridge.toolResults['c-resume']!['ok'], false);
      expect(machine.state, TrainingState.forcedPause);
    });

    test('adjust_weight validates the value and stays quiet', () async {
      call('adjust_weight', {'kg': 20});
      await pump();
      expect(orchestrator.weightKg, 20);
      expect(bridge.toolResults['c-adjust_weight'], {'ok': true});
      expect(bridge.toolReplies['c-adjust_weight'], isFalse);
      call('adjust_weight', {'kg': 9999});
      await pump();
      expect(bridge.toolResults['c-adjust_weight']!['reason'], '重量不合理');
      expect(orchestrator.weightKg, 20);
    });

    test('adjust_weight after the training is over is refused', () async {
      machine.go(TrainingState.completed);
      call('adjust_weight', {'kg': 20});
      await pump();
      expect(bridge.toolResults['c-adjust_weight']!['reason'], '训练已经结束了');
    });

    test('skip_action needs a set or a rest and a page hook', () async {
      call('skip_action');
      await pump();
      expect(bridge.toolResults['c-skip_action']!['reason'], '现在跳不了');
      var skipped = 0;
      session.onSkipActionRequested = () => skipped++;
      call('skip_action');
      await pump();
      expect(skipped, 1);
      expect(bridge.toolResults['c-skip_action'], {'ok': true});

      await rebuild(initial: TrainingState.prepareDemo);
      session.onSkipActionRequested = () => skipped++;
      call('skip_action');
      await pump();
      expect(
        bridge.toolResults['c-skip_action']!['reason'],
        '现在没有可以跳过的动作',
      );
    });

    test('extend_rest validates the seconds and reports the total', () async {
      machine.go(TrainingState.resting);
      session.onRestExtraRequested = (sec) => 45 + sec;
      call('extend_rest', {'seconds': 30});
      await pump();
      expect(bridge.toolResults['c-extend_rest'], {'ok': true, 'total': 75});
      call('extend_rest', {'seconds': 2});
      await pump();
      expect(bridge.toolResults['c-extend_rest']!['reason'], '加的时间不合理');
      call('extend_rest', {'seconds': 9999});
      await pump();
      expect(bridge.toolResults['c-extend_rest']!['reason'], '加的时间不合理');
    });

    test('extend_rest with nothing to add says so', () async {
      call('extend_rest', {'seconds': 30}); // guiding，没有流程钩子
      await pump();
      expect(bridge.toolResults['c-extend_rest']!['reason'], '现在加不了休息时间');
    });

    test('unknown tools are refused', () async {
      call('delete_everything');
      await pump();
      expect(bridge.toolResults['c-delete_everything']!['ok'], false);
      expect(bridge.toolResults['c-delete_everything']!['reason'], '不支持这个操作');
    });

    test('a refused action still lets the coach explain', () async {
      call('start_set'); // 组中不允许
      await pump();
      expect(bridge.toolResults['c-start_set']!['ok'], false);
      expect(bridge.toolReplies['c-start_set'], isTrue);
    });
  });

  group('recall_exercise_history', () {
    test('returns the profile the page found', () async {
      String? asked;
      session.onExerciseHistoryRequested = (q) async {
        asked = q;
        return '深蹲：塌腰改好了';
      };
      call('recall_exercise_history', {'exercise': ' 深蹲 '});
      await pump();
      await pump();
      expect(asked, '深蹲');
      expect(bridge.toolResults['c-recall_exercise_history'], {
        'ok': true,
        'history': '深蹲：塌腰改好了',
      });
      expect(bridge.toolReplies['c-recall_exercise_history'], isTrue);
    });

    test('no record says so plainly', () async {
      session.onExerciseHistoryRequested = (q) async => null;
      call('recall_exercise_history', {'exercise': '硬拉'});
      await pump();
      await pump();
      final r = bridge.toolResults['c-recall_exercise_history']!;
      expect(r['ok'], true);
      expect(r['history'], isNull);
      expect(r['note'], contains('没有这个动作的训练记录'));
    });

    test(
      'a failing lookup or missing hook does not break the session',
      () async {
        session.onExerciseHistoryRequested = (q) async => throw StateError('x');
        call('recall_exercise_history', {'exercise': '深蹲'});
        await pump();
        await pump();
        expect(
          bridge.toolResults['c-recall_exercise_history']!['note'],
          contains('没有这个动作'),
        );
        session.onExerciseHistoryRequested = null;
        call('recall_exercise_history', {'exercise': '深蹲'});
        await pump();
        await pump();
        expect(bridge.toolResults['c-recall_exercise_history']!['ok'], true);
      },
    );

    test('empty exercise is refused', () async {
      call('recall_exercise_history', {'exercise': '  '});
      await pump();
      await pump();
      expect(bridge.toolResults['c-recall_exercise_history']!['ok'], false);
    });
  });

  group('memory tools', () {
    test('save_preference writes through and stays quiet', () async {
      final saved = <String>[];
      session.onMemoryRequested = (kind, text) async {
        saved.add('$kind:$text');
        return true;
      };
      call('save_preference', {'text': '组中少说点'});
      await pump();
      await pump();
      expect(saved, ['preference:组中少说点']);
      expect(bridge.toolResults['c-save_preference'], {'ok': true});
      expect(
        bridge.toolReplies['c-save_preference'],
        isFalse,
        reason: '组中记偏好不能让教练开口',
      );
    });

    test('save_body_status is routed as body', () async {
      final saved = <String>[];
      session.onMemoryRequested = (kind, text) async {
        saved.add('$kind:$text');
        return true;
      };
      call('save_body_status', {'text': '最近膝盖不舒服'});
      await pump();
      await pump();
      expect(saved, ['body:最近膝盖不舒服']);
    });

    test('empty content is refused and nothing is saved', () async {
      var calls = 0;
      session.onMemoryRequested = (k, t) async {
        calls++;
        return true;
      };
      call('save_preference', {'text': '   '});
      await pump();
      expect(calls, 0);
      expect(bridge.toolResults['c-save_preference']!['ok'], false);
    });

    test('a failed save tells the coach, but only if it may speak', () async {
      session.onMemoryRequested = (k, t) async => false;
      call('save_preference', {'text': '少说点'});
      await pump();
      await pump();
      expect(bridge.toolResults['c-save_preference']!['ok'], false);
      expect(bridge.toolReplies['c-save_preference'], isTrue);
    });

    test('a save that throws is treated as failed, not crashed', () async {
      session.onMemoryRequested = (k, t) async => throw StateError('disk');
      call('save_preference', {'text': '少说点'});
      await pump();
      await pump();
      expect(bridge.toolResults['c-save_preference']!['ok'], false);
    });

    test('a failed save during rest does not make the coach speak', () async {
      session.onMemoryRequested = (k, t) async => false;
      machine.go(TrainingState.resting);
      call('save_preference', {'text': '少说点'});
      await pump();
      await pump();
      expect(bridge.toolReplies['c-save_preference'], isFalse);
    });

    test('without a handler the tool is refused', () async {
      call('save_preference', {'text': '少说点'});
      await pump();
      expect(bridge.toolResults['c-save_preference']!['ok'], false);
    });
  });

  test(
    'a leak adds nothing to the conversation: no reminder carrying marks',
    () async {
      bridge.controller.add(const LeakDetected('marker', 'r1'));
      await pump();
      expect(bridge.observations, isEmpty);
    },
  );

  test('coach lines are remembered for the next observation', () async {
    bridge.controller.add(const CoachTranscript('r1', '手腕立住'));
    await pump();
    session.onPerception(
      const RepPhaseEvent(0, phase: RepPhase.peak, repIndex: 1),
    );
    expect(bridge.observations.last.text, contains('“手腕立住”'));
  });


  group('away debounce', () {
    CoachSession build() => CoachSession(
      bridge: bridge,
      machine: machine,
      orchestrator: orchestrator,
      config: const CoachConfig(
        awayConfirm: Duration(seconds: 2),
      ),
      screenAwake: ScreenAwake(backend: NoWakelock()),
      onSafety: safety.add,
    );

    test('短暂跟丢又恢复不制造离开或回来的观察', () {
      fakeAsync((async) {
        final s = build()..startSet(targetReps: 12);
        final n = bridge.observations.length;
        s.personAway(true);
        async.elapse(const Duration(seconds: 1));
        expect(bridge.observations.length, n);
        s.personAway(false);
        async.elapse(const Duration(seconds: 6));
        expect(bridge.observations.length, n, reason: '没报过「看不到」，回来也不用说');
      });
    });

    test('持续不在即使是开组也形成一次事实；回来也是可选机会', () {
      fakeAsync((async) {
        final s = build()..startSet(targetReps: 12);
        final n = bridge.observations.length;
        s.personAway(true);
        async.elapse(const Duration(seconds: 1));
        s.personAway(true); // 重复跟丢样本不重启证据计时。
        async.elapse(const Duration(seconds: 1));
        expect(bridge.observations.length, n + 1);
        expect(bridge.observations.last.respond, isTrue);
        s.personAway(false);
        expect(bridge.observations.last.priority, ObservationPriority.normal);
        expect(bridge.observations.last.respond, isTrue);
      });
    });
  });

  group('keeping him company', () {
    // 直接构造已确认的画面变化；跟踪防抖另有测试。
    setUp(() async {
      await session.dispose();
      session = CoachSession(
        bridge: bridge,
        machine: machine,
        orchestrator: orchestrator,
        config: const CoachConfig(
          awayConfirm: Duration.zero,
        ),
        screenAwake: ScreenAwake(backend: NoWakelock()),
        onSafety: safety.add,
      );
      session.startSet(targetReps: 12);
    });

    test('leaving the frame mid-set is told with the rep he got to', () {
      orchestrator.repCount = 4;
      session.personAway(true);
      expect(bridge.observations.last.text, contains('第4次之后'));
      session.personAway(false);
      final back = bridge.observations.last.text;
      expect(back, contains('已经做了4次'));
      // 不给还没做的那一次的数：她会在他还没动时就报“5”。
      expect(back, isNot(contains('第5次')));
      expect(back, contains('下一次还没开始'));
    });

    test('重复帧不制造事件，不同的真实离开和回来不按时间限次', () {
      session.personAway(true);
      session.personAway(true);
      session.personAway(false);
      session.personAway(false);
      session.personAway(true);
      session.personAway(false);
      expect(bridge.observations.length, 4);
      expect(bridge.observations.every((o) => o.respond &&
          o.priority == ObservationPriority.normal && !o.text.contains('[需要回应]')), isTrue);
    });

    test('away does nothing outside a set', () async {
      machine.go(TrainingState.resting);
      final before = bridge.observations.length;
      session.personAway(true);
      expect(bridge.observations.length, before);
    });

    test('the rest reminder carries the next set focus', () async {
      machine.go(TrainingState.resting);
      session.restEnding(secondsLeft: 8, next: '第2组', focus: '别塌腕');
      final text = bridge.observations.last.text;
      expect(text, contains('下一组的重点：别塌腕'));
      expect(text, contains('顺便点一下下一组的重点'));
    });

    test('the rest reminder only speaks while resting', () async {
      session.restEnding(secondsLeft: 10, next: '第2组');
      expect(told('休息还剩'), 0, reason: '不在休息');
      machine.go(TrainingState.resting);
      session.restEnding(secondsLeft: 10, next: '第2组');
      expect(told('休息还剩'), 1);
      final text = bridge.observations.last.text;
      expect(text, contains('休息还剩10秒'));
      expect(text, contains('第2组'));
      expect(bridge.observations.last.respond, isTrue);
    });
  });

  group('sayFarewell', () {
    Future<void> farewell({
      bool early = false,
      Duration timeout = const Duration(seconds: 8),
    }) => session.sayFarewell(
      exercises: 2,
      sets: 5,
      reps: 52,
      early: early,
      timeout: timeout,
    );

    test('sends one high-priority responding observation, once only', () async {
      final f = farewell();
      final obs = bridge.observations.last;
      expect(obs.respond, isTrue);
      expect(obs.priority, ObservationPriority.high);
      expect(obs.text, contains('2个动作'));
      expect(obs.text, contains('5组'));
      expect(obs.text, contains('52次'));
      bridge.controller.add(const CoachAudioStart('r1'));
      bridge.controller.add(const CoachAudioEnd('r1'));
      await f;
      final n = bridge.observations.length;
      await farewell();
      expect(bridge.observations.length, n, reason: '一个会话只道别一次');
    });

    test('waits for the farewell audio, not the earlier response', () async {
      var done = false;
      final f = farewell().then((_) => done = true);
      // 之前那句话在道别之前开始，道别发出后才结束：不算。
      bridge.controller.add(const CoachAudioEnd('old'));
      await pump();
      expect(done, isFalse);
      bridge.controller.add(const CoachAudioStart('r2'));
      bridge.controller.add(const CoachAudioEnd('r2'));
      await f;
      expect(done, isTrue);
    });

    test('a disconnect completes the wait instead of hanging', () async {
      final f = farewell();
      bridge.controller.add(const Disconnected('network'));
      await f; // 断线不会再有音频，不让页面干等
    });

    test('times out when no audio comes', () async {
      await farewell(timeout: const Duration(milliseconds: 20));
    });

    test('early flag is told to the coach', () async {
      final f = farewell(early: true, timeout: const Duration(milliseconds: 5));
      expect(bridge.observations.last.text, contains('提前结束'));
      await f;
    });

    test('works from guiding, rest, pause and done; stays muted', () async {
      for (final s in [
        TrainingState.guiding,
        TrainingState.resting,
        TrainingState.forcedPause,
        TrainingState.completed,
      ]) {
        final b = FakeBridge();
        final m = TrainingStateMachine(initial: TrainingState.guiding);
        if (s != TrainingState.guiding) m.go(s);
        final c = CoachSession(
          bridge: b,
          machine: m,
          orchestrator: Orchestrator(bridge: b, machine: m),
          screenAwake: ScreenAwake(backend: NoWakelock()),
        );
        await c.sayFarewell(
          exercises: 1,
          sets: 1,
          reps: 12,
          early: false,
          timeout: const Duration(milliseconds: 5),
        );
        expect(
          b.observations.where((o) => o.respond),
          hasLength(1),
          reason: '$s',
        );
        expect(b.modes.last, ListenMode.muted, reason: '$s');
        // 道别之后用户说话不触发回复。
        b.controller.add(const UserTranscript('嗯'));
        await pump();
        expect(
          b.observations.where((o) => o.respond),
          hasLength(1),
          reason: '$s',
        );
        await c.dispose();
        await b.controller.close();
      }
    });

    test('no-op after pain', () async {
      bridge.controller.add(const UserTranscript('我胸口疼'));
      await pump();
      final n = bridge.observations.length;
      await farewell();
      expect(bridge.observations.length, n);
    });

    test('safety after the farewell still gets through', () async {
      final f = farewell(timeout: const Duration(milliseconds: 5));
      await f;
      bridge.controller.add(const UserTranscript('我胸口疼'));
      await pump();
      expect(bridge.observations.last.priority, ObservationPriority.safety);
    });
  });

  group('weight per exercise', () {
    test('a new exercise forgets the previous weight, sets of one keep it', () async {
      await rebuild(initial: TrainingState.prepareReadyCheck);
      session.startSet(targetReps: 12, weightKg: 30);
      expect(orchestrator.weightKg, 30);
      session.startSet(targetReps: 12);
      expect(orchestrator.weightKg, 30, reason: '同一动作的下一组保留');
      session.askReady(
        exerciseName: '下一个动作',
        firstExerciseOfDay: false,
        targetReps: 12,
        totalSets: 3,
      );
      expect(orchestrator.weightKg, isNull, reason: '换动作重新问重量');
      session.startSet(targetReps: 12);
      expect(orchestrator.weightKg, isNull);
    });
  });
}
