import 'package:flutter_lina/coach/session_flow.dart';
import 'package:flutter_lina/coach/session_plan.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

SetResult result(int set, {int reps = 12, bool forced = false}) =>
    SetResult(setIndex: set, reps: reps, targetReps: 12, forcedPause: forced);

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
  // SessionFlow 的快照同步会摸 SharedPreferences，需要测试绑定和内存替身，
  // 否则 getInstance 的插件缺失异常会在测试结束后才抛出。
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  late Duration now;
  late SessionFlow flow;

  SessionFlow make({List<PlannedExercise> exercises = const [squat, lunge]}) =>
      SessionFlow(
        machine: TrainingStateMachine(),
        exercises: exercises,
        clock: () => now,
      );

  /// 走完准备四步到组中：演示 → 机位 → 确认 → 倒计时 → guiding。
  void toGuiding(SessionFlow f) {
    f.demoFinished();
    f.cameraConfirmed();
    f.confirmReady();
    f.countdownFinished();
  }

  setUp(() {
    now = Duration.zero;
    flow = make();
  });

  test('starts on the demo page', () {
    expect(flow.state, TrainingState.prepareDemo);
    expect(flow.exerciseIndex, 0);
    expect(flow.setIndex, 1);
  });

  test('prepare chain walks demo -> camera -> ready -> countdown -> guiding', () {
    flow.demoFinished();
    expect(flow.state, TrainingState.prepareCameraGuide);
    flow.cameraConfirmed();
    expect(flow.state, TrainingState.prepareReadyCheck);
    flow.confirmReady();
    expect(flow.state, TrainingState.prepareCountdown);
    flow.countdownFinished();
    expect(flow.state, TrainingState.guiding);
  });

  test('demo -> set -> rest -> next set -> rest -> next exercise demo', () {
    toGuiding(flow);

    flow.finishSet(result(1));
    expect(flow.state, TrainingState.resting);
    expect(flow.isLastSetOfExercise, isFalse);

    flow.next();
    expect(flow.state, TrainingState.prepareReadyCheck, reason: '下一组也先确认');
    flow.confirmReady();
    expect(flow.setIndex, 2);
    flow.countdownFinished();
    expect(flow.state, TrainingState.guiding);

    flow.finishSet(result(2));
    expect(flow.isLastSetOfExercise, isTrue);
    expect(flow.isLastOfAll, isFalse);

    flow.next();
    expect(flow.state, TrainingState.prepareDemo, reason: '换动作回到演示页');
    expect(flow.exercise.name, '箭步蹲');
    expect(flow.setIndex, 1);
  });

  test('after the very last set, next finishes the training', () {
    toGuiding(flow);
    flow.finishSet(result(1));
    flow.next();
    flow.confirmReady();
    flow.countdownFinished();
    flow.finishSet(result(2));
    flow.next();
    toGuiding(flow);
    flow.finishSet(result(1));
    expect(flow.isLastOfAll, isTrue);
    flow.next();
    expect(flow.state, TrainingState.completed);
    expect(flow.results, hasLength(3));
  });

  test('actions out of order are ignored', () {
    flow.finishSet(result(1)); // 还在演示页
    expect(flow.state, TrainingState.prepareDemo);
    flow.next();
    expect(flow.state, TrainingState.prepareDemo);
    flow.demoFinished();
    flow.demoFinished(); // 已经在机位引导，重复调用无效果
    expect(flow.state, TrainingState.prepareCameraGuide);
    toGuiding(flow);
    flow.continueAfterForcedPause(); // 没有暂停，谈不上继续
    expect(flow.state, TrainingState.guiding);
    flow.restartSet();
    expect(flow.state, TrainingState.guiding);
  });

  group('forced pause', () {
    test('pauses at the current rep and continues from it', () {
      toGuiding(flow);
      flow.forcePause(atRep: 9);
      expect(flow.state, TrainingState.forcedPause);
      expect(flow.resumeFromRep, 9);
      flow.continueAfterForcedPause();
      expect(flow.state, TrainingState.guiding);
      expect(flow.resumeFromRep, 9, reason: '继续时从第 9 次接着做');
    });

    test('restart walks the countdown again from rep 1', () {
      toGuiding(flow);
      flow.forcePause(atRep: 9);
      flow.restartSet();
      expect(flow.state, TrainingState.prepareReadyCheck);
      flow.confirmReady();
      expect(flow.resumeFromRep, 0);
      expect(flow.results, isEmpty, reason: '重新训练不记入结果');
      flow.countdownFinished();
      expect(flow.state, TrainingState.guiding);
    });

    test('a forced pause cannot start outside a set', () {
      flow.forcePause(atRep: 3);
      expect(flow.state, TrainingState.prepareDemo);
    });

    test('a set that ends after a forced pause still counts', () {
      toGuiding(flow);
      flow.forcePause(atRep: 9);
      flow.continueAfterForcedPause();
      flow.finishSet(result(1, reps: 9, forced: true));
      expect(flow.state, TrainingState.resting);
      expect(flow.lastResult!.forcedPause, isTrue);
    });

    test('skip moves to the next exercise demo, or ends when none left', () {
      toGuiding(flow);
      flow.skipAction(); // guiding 经 forcedPause 中转到演示页
      expect(flow.state, TrainingState.prepareDemo);
      expect(flow.exercise.name, '箭步蹲');
      toGuiding(flow);
      flow.forcePause(atRep: 2);
      flow.skipAction(); // 最后一个动作：暂停页跳过 = 结束
      expect(flow.state, TrainingState.completed);
    });
  });

  group('rest countdown', () {
    setUp(() {
      toGuiding(flow);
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
        expect(flow.state, TrainingState.resting, reason: '休息结束不自动开始');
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
      expect(flow.state, TrainingState.resting);
    });

    test('adding seconds builds on what is there, any number of times', () {
      expect(flow.extendRestBy(30), 75);
      expect(flow.extendRestBy(30), 105);
      expect(flow.restTotal, const Duration(seconds: 105));
    });

    test('adding is capped, and nonsense amounts are brought into range', () {
      expect(flow.extendRestBy(1), 50, reason: '最少一次加 5 秒');
      expect(flow.extendRestBy(9999), 350, reason: '最多一次加 300 秒');
      for (var i = 0; i < 5; i++) {
        flow.extendRestBy(300);
      }
      expect(flow.restTotal, const Duration(seconds: 600));
    });

    test('rest asked for during the set is added when the set ends', () {
      final f = make(exercises: const [squat]);
      toGuiding(f);
      expect(f.extendRestBy(30), 75, reason: '计划的 45 秒再加 30');
      f.finishSet(result(1));
      expect(f.restTotal, const Duration(seconds: 75));
    });

    test('rest asked for while paused also lands on the next rest', () {
      final f = make(exercises: const [squat]);
      toGuiding(f);
      f.forcePause(atRep: 5);
      expect(f.extendRestBy(30), 75);
      f.continueAfterForcedPause();
      f.finishSet(result(1));
      expect(f.restTotal, const Duration(seconds: 75));
    });

    test('there is nothing to add outside a set or a rest', () {
      final f = make(exercises: const [squat]);
      expect(f.extendRestBy(30), isNull, reason: '还在演示页');
      f.finishSet(result(1)); // 不在组中，收不了组
      expect(f.state, TrainingState.prepareDemo);
    });

    test('the rest clock restarts for every set', () {
      now = const Duration(seconds: 40);
      flow.next();
      flow.confirmReady();
      flow.countdownFinished();
      flow.finishSet(result(2));
      expect(flow.restRemaining, const Duration(seconds: 45));
    });

    test('remaining is zero outside the rest state', () {
      flow.next();
      expect(flow.restRemaining, Duration.zero);
      expect(flow.restOver, isFalse);
    });
  });

  test('finishing early jumps to completed from any state', () {
    flow.finishEarly(); // 演示页
    expect(flow.state, TrainingState.completed);
    flow.finishEarly();
    expect(flow.state, TrainingState.completed);

    final f = make();
    toGuiding(f);
    f.finishEarly(); // 组中
    expect(f.state, TrainingState.completed);

    final g = make();
    toGuiding(g);
    g.finishSet(result(1));
    g.finishEarly(); // 休息中
    expect(g.state, TrainingState.completed);
  });

  test('listeners are told about every change', () {
    var n = 0;
    flow.addListener(() => n++);
    toGuiding(flow); // 4 次状态转移
    flow.finishSet(result(1)); // → resting
    flow.extendRest(); // 休息时长变化
    flow.next(); // → prepareCountdown
    expect(n, 7);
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