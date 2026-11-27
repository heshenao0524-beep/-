import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_lina/coach/coach_session.dart';
import 'package:flutter_lina/coach/orchestrator.dart';
import 'package:flutter_lina/coach/perception_event.dart';
import 'package:flutter_lina/coach/screen_awake.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/voice/realtime/realtime_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

class Obs {
  Obs(this.text, this.respond, this.priority);
  final String text;
  final bool respond;
  final ObservationPriority priority;
}

class FakeBridge implements RealtimeBridge {
  final controller = StreamController<BridgeEvent>.broadcast();
  final observations = <Obs>[];
  final toolResults = <String, Map<String, Object?>>{};
  final modes = <ListenMode>[];
  int cancels = 0;

  @override
  Stream<BridgeEvent> get events => controller.stream;
  @override
  void sendObservation(
    String text, {
    required bool respond,
    ObservationPriority priority = ObservationPriority.normal,
    int? maxOutputTokens,
    DateTime? expiresAt,
  }) => observations.add(Obs(text, respond, priority));
  @override
  void cancelCurrentResponse() => cancels++;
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

  setUp(() {
    bridge = FakeBridge();
    machine = TrainingStateMachine(initial: TrainingState.ready);
    orchestrator = Orchestrator(bridge: bridge, machine: machine);
    safety = [];
    session = CoachSession(
      bridge: bridge,
      machine: machine,
      orchestrator: orchestrator,
      screenAwake: ScreenAwake(backend: NoWakelock()),
      onSafety: safety.add,
    );
  });

  Future<void> toInSet() async {
    session.startSet(targetReps: 12);
    session.beginSetNow();
  }

  void call(String name, [Map<String, Object?> args = const {}]) {
    bridge.controller.add(
      ToolCallEvent(ToolCall(callId: 'c-$name', name: name, arguments: args)),
    );
  }

  group('safety', () {
    test(
      'pain interrupts speech, pauses counting and asks the coach to stop him',
      () async {
        await toInSet();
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
      },
    );

    test('negated sentence does not trigger', () async {
      await toInSet();
      bridge.controller.add(const UserTranscript('一点都不疼'));
      await pump();
      expect(bridge.cancels, 0);
      expect(safety, isEmpty);
    });

    test('pain is recognised in review too', () async {
      machine.go(TrainingState.countdown);
      machine.go(TrainingState.inSet);
      machine.go(TrainingState.setEnd);
      machine.go(TrainingState.review);
      bridge.controller.add(const UserTranscript('肩膀好痛'));
      await pump();
      expect(safety, isNotEmpty);
    });

    test('starting a new set clears the safety hold', () async {
      await toInSet();
      bridge.controller.add(const UserTranscript('好痛'));
      await pump();
      expect(session.safetyActive, isTrue);
      session.endSet();
      session.enterReview();
      session.startSet(targetReps: 12);
      expect(session.safetyActive, isFalse);
    });
  });

  group('he talks during training', () {
    test('mid-set: she answers him first, ahead of counting', () async {
      await toInSet();
      bridge.controller.add(const UserTranscript('这个重量是不是太轻了'));
      await pump();
      final obs = bridge.observations.last;
      expect(obs.respond, isTrue);
      expect(
        obs.priority,
        ObservationPriority.high,
        reason: '比报数（normal）高，报数不会掐掉她',
      );
      expect(obs.text, contains('这个重量是不是太轻了'));
      expect(obs.text, contains('他正在做这一组'));
    });

    test('resting: she still answers', () async {
      await toInSet();
      session.endSet();
      session.enterReview();
      bridge.controller.add(const UserTranscript('下一组我想加点重量'));
      await pump();
      expect(bridge.observations.last.text, contains('他在休息'));
      expect(bridge.observations.last.respond, isTrue);
    });

    test('pain still goes to the safety path, not a normal answer', () async {
      await toInSet();
      bridge.controller.add(const UserTranscript('我膝盖疼'));
      await pump();
      expect(bridge.observations.last.priority, ObservationPriority.safety);
    });
  });

  group('opening', () {
    CoachSession fresh({TrainingState from = TrainingState.noSession}) {
      machine = TrainingStateMachine(initial: from);
      orchestrator = Orchestrator(bridge: bridge, machine: machine);
      return CoachSession(
        bridge: bridge,
        machine: machine,
        orchestrator: orchestrator,
        screenAwake: ScreenAwake(backend: NoWakelock()),
      );
    }

    test('begin enters opening and asks the coach to speak', () async {
      final s = fresh();
      s.begin(
        exerciseName: '蝴蝶机夹胸',
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 3,
        nickname: '小雨',
      );
      expect(machine.state, TrainingState.opening);
      final obs = bridge.observations.single;
      expect(obs.respond, isTrue);
      expect(obs.text, contains('蝴蝶机夹胸'));
      expect(obs.text, endsWith('[需要回应] 该你开口了'));
      expect(orchestrator.targetReps, 12);
      await s.dispose();
    });

    test('form errors and peaks are ignored during opening', () async {
      final s = fresh();
      s.begin(
        exerciseName: 'x',
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 3,
      );
      final before = bridge.observations.length;
      s.onPerception(const FormErrorEvent(0, errorType: '塌腕', repIndex: 1));
      s.onPerception(const RepPhaseEvent(0, phase: RepPhase.peak, repIndex: 1));
      expect(bridge.observations.length, before);
      expect(orchestrator.droppedFormErrors, 1);
      await s.dispose();
    });

    test('the end of the opening speech moves to ready', () async {
      final s = fresh();
      s.begin(
        exerciseName: 'x',
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 3,
      );
      bridge.controller.add(const CoachAudioEnd('r1'));
      await pump();
      expect(machine.state, TrainingState.ready);
      await s.dispose();
    });

    test(
      'if the opening never finishes, a timeout still moves to ready',
      () async {
        final s = fresh();
        s.begin(
          exerciseName: 'x',
          firstExerciseOfDay: true,
          targetReps: 12,
          totalSets: 3,
          openingTimeout: const Duration(milliseconds: 20),
        );
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(machine.state, TrainingState.ready);
        await s.dispose();
      },
    );

    test('speech ending in other states does not move the state', () async {
      final s = fresh(from: TrainingState.review);
      bridge.controller.add(const CoachAudioEnd('r1'));
      await pump();
      expect(machine.state, TrainingState.review);
      await s.dispose();
    });

    test('begin does nothing when a session is already running', () async {
      final s = fresh(from: TrainingState.inSet);
      s.begin(
        exerciseName: 'x',
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 3,
      );
      expect(machine.state, TrainingState.inSet);
      expect(bridge.observations, isEmpty);
      await s.dispose();
    });
  });

  group('listen mode follows the state', () {
    test(
      'review and pause only listen for intent, in-set listens fully',
      () async {
        await toInSet();
        session.endSet();
        session.enterReview();
        session.startSet(targetReps: 12);
        session.beginSetNow();
        session.pause();
        expect(bridge.modes, [
          ListenMode.full, // countdown
          ListenMode.full, // inSet
          ListenMode.full, // setEnd
          ListenMode.intentOnly, // review
          ListenMode.full, // countdown
          ListenMode.full, // inSet
          ListenMode.intentOnly, // paused
        ]);
      },
    );
  });

  group('tools', () {
    test(
      'start_set is allowed in review and triggers the page callback',
      () async {
        await toInSet();
        session.endSet();
        session.enterReview();
        var started = false;
        session.onStartSetRequested = () => started = true;
        call('start_set');
        await pump();
        expect(started, isTrue);
        expect(bridge.toolResults['c-start_set'], {'ok': true});
      },
    );

    test('start_set is refused in the middle of a set', () async {
      await toInSet();
      call('start_set');
      await pump();
      expect(bridge.toolResults['c-start_set']!['ok'], false);
    });

    test('end_set ends the set with the system count', () async {
      await toInSet();
      session.onPerception(
        const RepPhaseEvent(0, phase: RepPhase.peak, repIndex: 1),
      );
      call('end_set', {'reason': '做不动'});
      await pump();
      expect(machine.state, TrainingState.setEnd);
      expect(bridge.toolResults['c-end_set'], {'ok': true, 'reps': 1});
    });

    test(
      'correct_rep_count takes the user number and rejects nonsense',
      () async {
        await toInSet();
        call('correct_rep_count', {'count': 8});
        await pump();
        expect(orchestrator.repCount, 8);
        call('correct_rep_count', {'count': -3});
        await pump();
        expect(bridge.toolResults['c-correct_rep_count']!['ok'], false);
        expect(orchestrator.repCount, 8);
      },
    );

    test('dispute_error marks the error for this set', () async {
      await toInSet();
      call('dispute_error', {'error': '塌腕'});
      await pump();
      expect(orchestrator.stats.isDisputed('塌腕'), isTrue);
    });

    test('record_weight validates the value', () async {
      call('record_weight', {'kg': 20});
      await pump();
      expect(orchestrator.weightKg, 20);
      call('record_weight', {'kg': 9999});
      await pump();
      expect(orchestrator.weightKg, 20);
    });

    test('pause then resume goes back to where he was', () async {
      await toInSet();
      call('pause_training');
      await pump();
      expect(machine.state, TrainingState.paused);
      call('resume_training');
      await pump();
      expect(machine.state, TrainingState.inSet);
    });

    test('unknown tools are refused', () async {
      call('delete_everything');
      await pump();
      expect(bridge.toolResults['c-delete_everything']!['ok'], false);
    });
  });

  group('memory tools', () {
    Future<void> inSet() async {
      await toInSet();
    }

    test('save_preference writes through and stays quiet', () async {
      final saved = <String>[];
      session.onMemoryRequested = (kind, text) async {
        saved.add('$kind:$text');
        return true;
      };
      await inSet();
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
      await inSet();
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
      await inSet();
      call('save_preference', {'text': '   '});
      await pump();
      expect(calls, 0);
      expect(bridge.toolResults['c-save_preference']!['ok'], false);
    });

    test('a failed save tells the coach, but only if it may speak', () async {
      session.onMemoryRequested = (k, t) async => false;
      await inSet();
      call('save_preference', {'text': '少说点'});
      await pump();
      await pump();
      expect(bridge.toolResults['c-save_preference']!['ok'], false);
      expect(bridge.toolReplies['c-save_preference'], isTrue);
    });

    test('a save that throws is treated as failed, not crashed', () async {
      session.onMemoryRequested = (k, t) async => throw StateError('disk');
      await inSet();
      call('save_preference', {'text': '少说点'});
      await pump();
      await pump();
      expect(bridge.toolResults['c-save_preference']!['ok'], false);
    });

    test('a failed save during review does not make the coach speak', () async {
      session.onMemoryRequested = (k, t) async => false;
      await inSet();
      session.endSet();
      session.enterReview();
      call('save_preference', {'text': '少说点'});
      await pump();
      await pump();
      expect(bridge.toolReplies['c-save_preference'], isFalse);
    });

    test('without a handler the tool is refused', () async {
      await inSet();
      call('save_preference', {'text': '少说点'});
      await pump();
      expect(bridge.toolResults['c-save_preference']!['ok'], false);
    });

    test('weight and dispute are recorded quietly', () async {
      await inSet();
      call('record_weight', {'kg': 20});
      call('dispute_error', {'error': '塌腕'});
      await pump();
      expect(bridge.toolReplies['c-record_weight'], isFalse);
      expect(bridge.toolReplies['c-dispute_error'], isFalse);
    });

    test('a refused action still lets the coach explain', () async {
      await inSet();
      call('start_set'); // 组中不允许
      await pump();
      expect(bridge.toolResults['c-start_set']!['ok'], false);
      expect(bridge.toolReplies['c-start_set'], isTrue);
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
    await toInSet();
    bridge.controller.add(const CoachTranscript('r1', '手腕立住'));
    await pump();
    session.onPerception(
      const RepPhaseEvent(0, phase: RepPhase.peak, repIndex: 1),
    );
    expect(bridge.observations.last.text, contains('“手腕立住”'));
  });

  group('getting him started and keeping him company', () {
    int told(String needle) =>
        bridge.observations.where((o) => o.text.contains(needle)).length;

    test('seeing him while ready tells the coach to wait for his go', () {
      session.personSeen();
      expect(told('看到他了'), 1);
      expect(bridge.observations.last.respond, isTrue);
    });

    test('seeing him during the opening does not add a second line', () {
      machine = TrainingStateMachine();
      orchestrator = Orchestrator(bridge: bridge, machine: machine);
      session = CoachSession(
        bridge: bridge,
        machine: machine,
        orchestrator: orchestrator,
        screenAwake: ScreenAwake(backend: NoWakelock()),
      );
      session.begin(
        exerciseName: '蝴蝶机夹胸',
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 2,
      );
      final before = bridge.observations.length;
      session.personSeen();
      expect(bridge.observations.length, before, reason: '开场白还在说，不插话');
      bridge.controller.add(const CoachAudioEnd('opening'));
      return pump().then((_) {
        expect(told('看到他了'), 0, reason: '开场里已经让他准备好了告诉你，不再为认出人多说一句');
      });
    });

    test('in the rest between sets seeing him is not worth a turn', () {
      // 休息页（review）教练保持安静；认出人的那一句只属于“准备开始”的 ready。
      session.startSet(targetReps: 12);
      session.beginSetNow();
      machine.go(TrainingState.setEnd);
      machine.go(TrainingState.review);
      final before = bridge.observations.length;
      session.personSeen();
      expect(bridge.observations.length, before);
    });

    test('the next set goes back to ready, and then seeing him speaks', () {
      // 页面进入下一组时把 review 拉回 ready（session_page 的 _applyVoiceBoundary）。
      // 回不到 ready，第二组教练认出人也不开口。
      session.startSet(targetReps: 12);
      session.beginSetNow();
      machine.go(TrainingState.setEnd);
      machine.go(TrainingState.review);
      expect(machine.tryGo(TrainingState.ready), isTrue);
      session.personSeen();
      expect(told('看到他了'), 1);
      expect(bridge.observations.last.respond, isTrue);
      expect(bridge.observations.last.priority, ObservationPriority.high);
    });

    test('he can say start before the camera has found him', () async {
      var started = 0;
      session.onStartSetRequested = () => started++;
      call('start_set');
      await pump();
      expect(started, 1);
      expect(bridge.toolResults['c-start_set'], {'ok': true});
    });

    test('leaving the frame mid-set is told with the rep he got to', () async {
      await toInSet();
      orchestrator.repCount = 4;
      session.personAway(true);
      expect(bridge.observations.last.text, contains('第4次之后'));
      session.personAway(false);
      final back = bridge.observations.last.text;
      expect(back, contains('已经做了4次'));
      // 不给还没做的那一次的数：她会在他还没动时就报“5”。
      expect(back, isNot(contains('第5次')));
      expect(back, contains('这一轮不用报数'));
    });

    test('away does nothing outside a set', () {
      final before = bridge.observations.length;
      session.personAway(true);
      expect(bridge.observations.length, before);
    });

    test(
      'a set that did not happen goes back to ready, not to the review',
      () async {
        await toInSet();
        session.redoSet(reps: 1);
        expect(machine.state, TrainingState.ready);
        final text = bridge.observations.last.text;
        expect(text, contains('只做了1次就停了，不算一组'));
        expect(text, contains('不进复盘页'), reason: '页面去向是事实');
        expect(text, isNot(contains('像真人教练')), reason: '怎么说由教练自己定');
      },
    );

    test('the rest reminder only speaks while resting', () async {
      session.restEnding(secondsLeft: 10, next: '第2组');
      expect(told('休息还剩'), 0, reason: '不在休息');
      machine.go(TrainingState.countdown);
      machine.go(TrainingState.inSet);
      machine.go(TrainingState.setEnd);
      machine.go(TrainingState.review);
      session.restEnding(secondsLeft: 10, next: '第2组');
      expect(told('休息还剩'), 1);
      expect(bridge.observations.last.text, contains('第2组'));
      // 屏幕上有倒计时，她回话要一两秒，念出来的数字已经不对了。
      expect(bridge.observations.last.text, isNot(contains('10')));
    });

    test(
      'what he says while getting ready is told as not started yet',
      () async {
        bridge.controller.add(const UserTranscript('我准备好了'));
        await pump();
        expect(bridge.observations.last.text, contains('还没开始'));
      },
    );
  });
}
