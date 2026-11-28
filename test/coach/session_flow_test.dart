import 'package:flutter_lina/coach/session_flow.dart';
import 'package:flutter_lina/coach/session_plan.dart';
import 'package:flutter_test/flutter_test.dart';

SetResult result(int set, {int reps = 12, bool forced = false}) =>
    SetResult(setIndex: set, reps: reps, targetReps: 12, forcedReview: forced);

const squat = PlannedExercise(
  name: '徒手深蹲',
  code: 'squat',
  sets: 2,
  restSeconds: 45,
);
const lunge = PlannedExercise(
  name: '箭步蹲',
  code: 'lunge',
  sets: 1,
  restSeconds: 60,
);

void main() {
  late Duration now;
  late SessionFlow flow;

  setUp(() {
    now = Duration.zero;
    flow = SessionFlow(exercises: const [squat, lunge], clock: () => now);
  });

  test('starts on the demo page', () {
    expect(flow.stage, SessionStage.demo);
    expect(flow.exerciseIndex, 0);
    expect(flow.setIndex, 1);
  });

  test('demo -> set -> rest -> next set -> rest -> next exercise demo', () {
    flow.startFromDemo();
    expect(flow.stage, SessionStage.inSet);

    flow.finishSet(result(1));
    expect(flow.stage, SessionStage.rest);
    expect(flow.isLastSetOfExercise, isFalse);

    flow.next();
    expect(flow.stage, SessionStage.inSet);
    expect(flow.setIndex, 2);

    flow.finishSet(result(2));
    expect(flow.isLastSetOfExercise, isTrue);
    expect(flow.isLastOfAll, isFalse);

    flow.next();
    expect(flow.stage, SessionStage.demo, reason: '换动作回到演示页');
    expect(flow.exercise.name, '箭步蹲');
    expect(flow.setIndex, 1);
  });

  test('after the very last set, next finishes the training', () {
    flow.startFromDemo();
    flow.finishSet(result(1));
    flow.next();
    flow.finishSet(result(2));
    flow.next();
    flow.startFromDemo();
    flow.finishSet(result(1));
    expect(flow.isLastOfAll, isTrue);
    flow.next();
    expect(flow.stage, SessionStage.done);
    expect(flow.results, hasLength(3));
  });

  test('actions out of order are ignored', () {
    flow.finishSet(result(1)); // 还在演示页
    expect(flow.stage, SessionStage.demo);
    flow.next();
    expect(flow.stage, SessionStage.demo);
    flow.startFromDemo();
    flow.startFromDemo();
    expect(flow.stage, SessionStage.inSet);
    flow.resumeAfterForcedReview();
    expect(flow.stage, SessionStage.inSet);
  });

  group('forced review', () {
    test('pauses at the current rep and continues from it', () {
      flow.startFromDemo();
      flow.forceReview(atRep: 9);
      expect(flow.stage, SessionStage.forcedReview);
      expect(flow.resumeFromRep, 9);
      flow.resumeAfterForcedReview();
      expect(flow.stage, SessionStage.inSet);
      expect(flow.resumeFromRep, 9, reason: '继续时从第 9 次接着做');
    });

    test('restart begins the set from rep 1', () {
      flow.startFromDemo();
      flow.forceReview(atRep: 9);
      flow.restartSet();
      expect(flow.stage, SessionStage.inSet);
      expect(flow.resumeFromRep, 0);
      expect(flow.results, isEmpty, reason: '重新训练不记入结果');
    });

    test('a forced review cannot start outside a set', () {
      flow.forceReview(atRep: 3);
      expect(flow.stage, SessionStage.demo);
    });

    test('a set that ends from the forced review page still counts', () {
      flow.startFromDemo();
      flow.forceReview(atRep: 9);
      flow.finishSet(result(1, reps: 9, forced: true));
      expect(flow.stage, SessionStage.rest);
      expect(flow.lastResult!.forcedReview, isTrue);
    });
  });

  group('rest countdown', () {
    setUp(() {
      flow.startFromDemo();
      flow.finishSet(result(1));
    });

    test('counts down from the exercise rest time', () {
      expect(flow.restTotal, const Duration(seconds: 45));
      expect(flow.restRemaining, const Duration(seconds: 45));
      now = const Duration(seconds: 14);
      expect(flow.restRemaining, const Duration(seconds: 31));
    });

    test(
      'stops at zero and reports it is over, without starting the next set',
      () {
        now = const Duration(seconds: 50);
        expect(flow.restRemaining, Duration.zero);
        expect(flow.restOver, isTrue);
        expect(flow.stage, SessionStage.rest, reason: '休息结束不自动开始');
      },
    );

    test('extend adds 30 seconds', () {
      now = const Duration(seconds: 40);
      flow.extendRest();
      expect(flow.restTotal, const Duration(seconds: 75));
      expect(flow.restRemaining, const Duration(seconds: 35));
    });

    test('extend after the countdown ended counts from now', () {
      now = const Duration(seconds: 100);
      flow.extendRest();
      expect(flow.restRemaining, const Duration(seconds: 30));
    });

    test('extend cannot exceed the 600 second cap', () {
      for (var i = 0; i < 30; i++) {
        flow.extendRest();
      }
      expect(flow.restTotal, const Duration(seconds: 600));
    });

    test('skip ends the rest at once but stays on the page', () {
      now = const Duration(seconds: 10);
      flow.skipRest();
      expect(flow.restRemaining, Duration.zero);
      expect(flow.restOver, isTrue);
      expect(flow.stage, SessionStage.rest);
    });

    test('the coach can lengthen the rest but never shorten it', () {
      flow.setRestSeconds(120);
      expect(flow.restTotal, const Duration(seconds: 120));
      flow.setRestSeconds(20);
      expect(flow.restTotal, const Duration(seconds: 120));
    });

    test('the coach is told what really happened to the rest', () {
      expect(flow.setRestSeconds(120), 120);
      expect(flow.setRestSeconds(20), isNull, reason: '比现在短，没有改');
      expect(flow.setRestSeconds(120), isNull, reason: '一样长，也没有改');
      expect(flow.restTotal, const Duration(seconds: 120));
    });

    test('adding seconds builds on what is there, any number of times', () {
      expect(flow.extendRestBy(30), 75);
      expect(flow.extendRestBy(30), 105);
      expect(flow.restTotal, const Duration(seconds: 105));
    });

    test('adding is capped, and nonsense amounts are brought into range', () {
      flow.extendRestBy(9999); // 最多一次加 300 秒
      expect(flow.restTotal, const Duration(seconds: 345));
      for (var i = 0; i < 5; i++) {
        flow.extendRestBy(300);
      }
      expect(flow.restTotal, const Duration(seconds: 600));
    });

    test('rest asked for during the set is added when the set ends', () {
      final f = SessionFlow(exercises: const [squat], clock: () => now);
      f.startFromDemo();
      expect(f.extendRestBy(30), 75, reason: '计划的 45 秒再加 30');
      f.finishSet(result(1));
      expect(f.restTotal, const Duration(seconds: 75));
    });

    test('there is nothing to add outside a set or a rest', () {
      final f = SessionFlow(exercises: const [squat], clock: () => now);
      expect(f.extendRestBy(30), isNull, reason: '还在演示页');
      expect(f.setRestSeconds(90), isNull);
    });

    test('the coach rest time is clamped to something sensible', () {
      flow.setRestSeconds(99999);
      expect(flow.restTotal, const Duration(seconds: 600));
    });

    test('the rest clock restarts for every set', () {
      now = const Duration(seconds: 40);
      flow.next();
      flow.finishSet(result(2));
      expect(flow.restRemaining, const Duration(seconds: 45));
    });

    test('remaining is zero outside the rest stage', () {
      flow.next();
      expect(flow.restRemaining, Duration.zero);
      expect(flow.restOver, isFalse);
    });
  });

  test('finishing early jumps to done from any stage', () {
    flow.startFromDemo();
    flow.finishEarly();
    expect(flow.stage, SessionStage.done);
    flow.finishEarly();
    expect(flow.stage, SessionStage.done);
  });

  test('listeners are told about every change', () {
    var n = 0;
    flow.addListener(() => n++);
    flow.startFromDemo();
    flow.finishSet(result(1));
    flow.extendRest();
    flow.next();
    expect(n, 4);
  });

  test('set result helpers', () {
    const r = SetResult(
      setIndex: 1,
      reps: 9,
      targetReps: 12,
      errors: {
        '右膝内扣': [6, 8, 9],
        '下蹲太浅': [8],
      },
    );
    expect(r.completed, isFalse);
    expect(r.errorTypes, 2);
    expect(r.repsWithErrors, 3);
  });
}
