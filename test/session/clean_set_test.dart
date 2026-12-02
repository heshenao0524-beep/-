import 'package:flutter_lina/coach/session_flow.dart';
import 'package:flutter_lina/coach/session_plan.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/pages/session/review_summary.dart';
import 'package:flutter_test/flutter_test.dart';

SetResult set({
  int reps = 12,
  int target = 12,
  List<int> flawed = const [],
  bool early = false,
  bool forced = false,
}) => SetResult(
  setIndex: 1,
  evaluatedReps: reps,
  reps: reps,
  targetReps: target,
  errors: flawed.isEmpty ? {} : {'塌腕': flawed},
  stoppedEarly: early,
  forcedPause: forced,
);

void main() {
  // SessionFlow 的快照同步会摸 SharedPreferences，需要测试绑定。
  TestWidgetsFlutterBinding.ensureInitialized();

  group('isCleanSet', () {
    test(
      'full set without problems is clean',
      () => expect(isCleanSet(set()), isTrue),
    );

    test('missing assessments are not a perfect score', () {
      const unknown = SetResult(setIndex: 1, reps: 12, targetReps: 12);
      expect(ReviewSummary.from(unknown).stabilityPercent, isNull);
      expect(isCleanSet(unknown), isFalse);
    });

    test('one flawed rep in twelve is still clean', () {
      expect(isCleanSet(set(flawed: [3])), isTrue);
    });

    test('two flawed reps in twelve is not clean', () {
      expect(isCleanSet(set(flawed: [3, 4])), isFalse);
    });

    test('not reaching the target is not clean', () {
      expect(isCleanSet(set(reps: 9)), isFalse);
    });

    test('giving up or a forced pause is not clean', () {
      expect(isCleanSet(set(early: true)), isFalse);
      expect(isCleanSet(set(forced: true)), isFalse);
    });

    test('a set with no reps is not clean', () {
      expect(isCleanSet(set(reps: 0, target: 0)), isFalse);
    });
  });

  group('flow restInPlace', () {
    /// 走完准备阶段到组中：状态机是唯一来源，流程注入同一个实例。
    SessionFlow flow({int sets = 2}) {
      final machine = TrainingStateMachine();
      final f = SessionFlow(
        machine: machine,
        exercises: [
          PlannedExercise(
            name: 'a',
            code: 'a',
            sets: sets,
            reps: 12,
            restSeconds: 45,
          ),
        ],
        clock: () => Duration.zero,
      );
      machine
        ..go(TrainingState.prepareCameraGuide)
        ..go(TrainingState.prepareReadyCheck)
        ..go(TrainingState.prepareCountdown)
        ..go(TrainingState.guiding);
      return f;
    }

    test('is on after a clean set when there is a next set', () {
      final f = flow()..finishSet(set(), restInPlace: true);
      expect(f.restInPlace, isTrue);
    });

    test('is never on for the last set of everything', () {
      final f = flow(sets: 1)..finishSet(set(), restInPlace: true);
      expect(f.restInPlace, isFalse);
    });

    test('is off by default and after leaving rest', () {
      final f = flow()..finishSet(set());
      expect(f.restInPlace, isFalse);
      final g = flow()
        ..finishSet(set(), restInPlace: true)
        ..next();
      expect(g.restInPlace, isFalse);
    });
  });
}
