import 'package:flutter/foundation.dart';
import 'package:flutter_lina/coach/coach_link.dart';
import 'package:flutter_lina/coach/coach_prompts.dart';
import 'package:flutter_lina/coach/coach_runtime.dart';
import 'package:flutter_lina/coach/motion_observation.dart';
import 'package:flutter_lina/coach/perception_event.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/fitness/fitness_action.dart';
import 'package:flutter_lina/fitness/rep_feedback.dart';
import 'package:flutter_lina/fitness/wrist_feedback_gate.dart';
import 'package:flutter_lina/voice/live/audio_sink.dart';
import 'package:flutter_lina/voice/omni/omni_coach_bridge.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pec_fly_sdk/pec_fly_sdk.dart';

import '../session/support/chest_press_pose_replay.dart';
import '../voice/fake_transport.dart';
import '../voice/omni_transport.dart';
import 'coach_runtime_test.dart' show FakeMic;

class _Sink implements AudioSink {
  @override
  void write(Uint8List data) {}
  @override
  Future<void> flush() async {}
}

Iterable<String> _observations(OmniTransport wire) => wire
    .sentOf('conversation.item.create')
    .map((m) => m['item'] as Map)
    .where((item) => item['role'] == 'system')
    .map((item) => item['content'][0]['text'] as String);

Future<(CoachRuntime, OmniTransport)> _training({
  TrainingState initial = TrainingState.guiding,
}) async {
  final wire = OmniTransport();
  final action = await FitnessAction.load(
    'seated_chest_press',
    assetOnly: true,
  );
  final coach = (await CoachRuntime.start(
    action: action.action,
    prompt: TrainingPromptInput(currentAction: action.name),
    facts: OpeningFacts(
      exerciseName: action.name,
      firstExerciseOfDay: true,
      targetReps: 12,
      totalSets: 2,
    ),
    link: ValueNotifier(CoachLink.idle),
    machine: TrainingStateMachine(initial: initial),
    bridgeOverride: OmniCoachBridge(
      audioSink: _Sink(),
      credentialFetch: stubCredential,
      transportFactory: transportFor(wire),
    ),
    mic: FakeMic(),
  ))!;
  addTearDown(coach.dispose);
  if (initial == TrainingState.guiding) coach.onSetStarted(12);
  return (coach, wire);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'no pose or wrist facts before user intent, during countdown, or before the counter starts',
    () async {
      final (coach, wire) = await _training(
        initial: TrainingState.prepareReadyCheck,
      );
      void sample() {
        coach.onFrame({
          'row': {
            'valid': true,
            'phase': 'PUSHING',
            'q_left': 0.4,
            'q_right': 0.2,
          },
          'completed_reps': 0,
        });
        coach.onWristObservation(
          const WristFeedbackUpdate(
            left: WristState.dorsiflexion,
            right: WristState.normal,
          ),
        );
      }

      Iterable<String> facts() =>
          _observations(wire).where((s) => s.startsWith('动作传感器：'));
      Future<void> confirm(String id) async {
        wire.emit('response.created', {
          'response': {'id': id},
        });
        wire.emit('response.function_call_arguments.done', {
          'name': 'confirm_ready',
          'response_id': id,
          'call_id': id,
          'arguments': '{}',
        });
        wire.emit('response.done', {
          'response': {'id': id, 'status': 'completed'},
        });
        await Future<void>.delayed(Duration.zero);
      }

      coach.session.askReady(
        exerciseName: '坐姿推胸',
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 2,
      );
      wire.speak('question');
      sample();
      await confirm('noUser');
      expect(coach.machine.state, TrainingState.prepareReadyCheck);
      expect(facts(), isEmpty);
      wire.emit('input_audio_buffer.speech_started', {'item_id': 'athlete1'});
      wire.emit('input_audio_buffer.speech_stopped', {'item_id': 'athlete1'});
      wire.emit('conversation.item.input_audio_transcription.completed', {
        'item_id': 'athlete1',
        'transcript': '可以，咱们开练吧。',
      });
      sample();
      expect(coach.machine.state, TrainingState.prepareReadyCheck);
      expect(facts(), isEmpty);
      await confirm('ready');
      expect(coach.machine.state, TrainingState.prepareCountdown);
      sample();
      expect(facts(), isEmpty);
      coach.machine.go(
        TrainingState.guiding,
      ); // The page completes its verified audible countdown.
      sample();
      expect(facts(), isEmpty);
      coach.onSetStarted(12);
      sample();
      expect(facts(), hasLength(2));
      expect(facts().last, contains('左手塌腕'));
    },
  );
  test(
    'all seven shipped SDKs stream their observable geometry without inventing a threshold failure',
    () async {
      const expected = {
        'pec_fly_handle': ['打开角度', '肘关节角度', '肘相对肩线偏移'],
        'seated_chest_press': ['手臂伸直比例', '肘相对肩高度', '肩髋高度差'],
        'incline_chest_press': ['腕相对肩高度', '肩髋高度差'],
        'flat_chest_press': <String>[],
        'dumbbell_lateral_raise': ['肘相对肩高度', '双腕间距'],
        'seated_shoulder_press': ['腕相对肩高度', '肘相对肩高度', '画面上臂长度'],
        'rear_delt_fly': ['肩髋高度差', '双腕间距'],
      };
      for (final action in await FitnessAction.list()) {
        final a = await FitnessAction.load(
          action['action_id'],
          assetOnly: true,
        );
        final sdk = PecFlySession.createSession(
          a.toMessage(),
          view: a.action['required_view'],
        );
        final motion = MotionObservation();
        final observed = StringBuffer();
        for (var i = 0; i < 152; i++) {
          final row = sdk.update(chestPressPose(i))['row'] as Map;
          final sample = motion.sample(
            row: row,
            exercise: a.name,
            set: 1,
            completed: 0,
            nowMs: i * 20,
            phase: '发力',
            verdicts: const [],
          );
          if (sample != null) observed.writeln(sample.progress);
        }
        final text = observed.toString();
        expect(text, contains('左侧行程'), reason: a.id);
        for (final label in expected[a.id]!) {
          expect(text, contains(label), reason: a.id);
        }
        if (a.id == 'flat_chest_press') expect(text, isNot(contains('当前画面测量')));
        expect(text, isNot(contains('正式通过')), reason: a.id);
        expect(text, isNot(contains('观察到：')), reason: a.id);
      }
    },
  );

  test(
    'confirmed errors in the same frame, passes without a previous error, and no-cue failures all reach the wire, not silent metrics',
    () async {
      final (coach, wire) = await _training();
      coach.onFrame({
        'completed_reps': 1,
        'row': {'valid': true, 'phase': 'RETURNING'},
        'events': [
          {
            'feedback_stage': 'final',
            'status': 'complete_settled_return',
            'rep_id': 1,
            'completed_reps': 1,
            'coach_rule_results': {
              'bilateral_sync': 'FAIL',
              'tempo': 'FAIL',
              'shoulder_tilt': 'PASS',
            },
            'completed_rep_corrections': {
              'tempo': '回位放慢一点',
              'push_short': '右侧再推直',
            },
          },
        ],
      });
      final fact = _observations(wire).last;
      for (final label in ['双手不同步', '节奏太快', '回位放慢一点', '正式通过：未见双肩不平']) {
        expect(fact, contains(label));
      }
      expect(fact, isNot(contains('没推到位')));
      expect(fact, isNot(contains('确认改善')));
      expect(
        coach.session.orchestrator.stats.errors.keys,
        unorderedEquals(['双手不同步', '节奏太快']),
      );
    },
  );

  test(
    'matched wrist classification is available before a rep and its final verdict counts once, without a second demand to speak',
    () async {
      final (coach, wire) = await _training();
      final gate = WristFeedbackGate();
      final feedback = RepFeedback(
        (c) => coach.onWristAlert(
          repId: c.repId!,
          left: c.wrist?.left,
          right: c.wrist?.right,
          normalObserved: c.wristNormalObserved,
          alreadyObserved: c.wristAlreadyObserved,
        ),
        onWristSample: coach.onWristObservation,
      );
      addTearDown(feedback.reset);
      for (final ms in [0, 200, 400, 600, 800]) {
        feedback.observeWrist(
          ms / 1000,
          gate.observe(
            captureNs: ms * 1000000,
            left: [.02, .96, .02],
            right: null,
          ),
        );
      }
      final live = _observations(wire).where((s) => s.contains('左手塌腕'));
      expect(live, hasLength(1));
      expect(live.single, contains('右手看不清'));
      expect(wire.sentOf('response.create'), hasLength(1));
      expect(coach.session.orchestrator.stats.errors, isEmpty);
      wire.speak('wrist');
      feedback.finish({
        'feedback_stage': 'final',
        'status': 'complete_settled_return',
        'rep_id': 1,
        'start': {'timestamp_sec': 0},
        'end': {'timestamp_sec': .8},
      });
      expect(coach.session.orchestrator.stats.errors['塌腕']!.count, 1);
      expect(_observations(wire).last, contains('第1次'));
      expect(wire.sentOf('response.create'), hasLength(1));

      final before = _observations(wire).length;
      coach.session.isRecognitionPaused = () => true;
      expect(coach.onWristObservation(gate.invalidate()), false);
      coach.session.isRecognitionPaused = () => false;
      coach.session.onPerception(const ViewQualityEvent(1000, poor: true));
      expect(coach.onWristObservation(gate.invalidate()), false);
      coach.session.onPerception(const ViewQualityEvent(1200, poor: false));
      coach.onSetStopped();
      expect(coach.onWristObservation(gate.invalidate()), false);
      expect(
        _observations(wire).skip(before).where((s) => s.contains('腕部当前画面')),
        isEmpty,
      );
    },
  );
}
