import 'package:flutter/material.dart';
import 'package:flutter_lina/coach/coach_link.dart';
import 'package:flutter_lina/coach/session_flow.dart';
import 'package:flutter_lina/coach/session_plan.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/pages/session/demo_page.dart';
import 'package:flutter_lina/pages/session/forced_pause_page.dart';
import 'package:flutter_lina/pages/session/live_overlay.dart';
import 'package:flutter_lina/pages/session/rest_review_page.dart';
import 'package:flutter_lina/pages/session/review_summary.dart';
import 'package:flutter_lina/pages/session/session_theme.dart';
import 'package:flutter_test/flutter_test.dart';

const squat = PlannedExercise(
  name: '徒手深蹲',
  code: 'squat',
  sets: 3,
  reps: 12,
  restSeconds: 45,
  keyPoints: [
    (title: '膝盖朝脚尖方向', detail: '双脚与肩同宽，避免膝盖向内扣。'),
    (title: '保持腰背稳定', detail: '收紧核心，下蹲时不要弓背。'),
  ],
);

Widget wrap(Widget child) => MaterialApp(home: child);

/// 注入状态机并走到组中：finishSet 只在 guiding 被接受。
SessionFlow guidingFlow({
  required List<PlannedExercise> exercises,
  required ValueGetter<Duration> clock,
}) {
  final machine = TrainingStateMachine();
  final flow = SessionFlow(machine: machine, exercises: exercises, clock: clock);
  machine
    ..go(TrainingState.prepareCameraGuide)
    ..go(TrainingState.prepareReadyCheck)
    ..go(TrainingState.prepareCountdown)
    ..go(TrainingState.guiding);
  return flow;
}

/// 手机尺寸的视口，ListView 才会把整页内容都构建出来。
void phone(WidgetTester t) {
  t.view.physicalSize = const Size(900, 3200);
  t.view.devicePixelRatio = 2.0;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
}

void main() {
  group('demo page', () {
    testWidgets('shows the plan and the key points, and the button starts', (
      t,
    ) async {
      phone(t);
      var ready = 0;
      await t.pumpWidget(
        wrap(
          DemoPage(
            exercise: squat,
            exerciseIndex: 0,
            exerciseCount: 6,
            onReady: () => ready++,
            onClose: () {},
          ),
        ),
      );
      expect(find.text('徒手深蹲'), findsOneWidget);
      expect(find.text('第 1 / 6 个动作'), findsOneWidget);
      expect(find.text('12 次 × 3 组  ·  组间休息 45 秒'), findsOneWidget);
      expect(find.text('膝盖朝脚尖方向'), findsOneWidget);
      expect(find.text('保持腰背稳定'), findsOneWidget);
      await t.tap(find.text('看完了，摆放手机'));
      expect(ready, 1);
    });

    testWidgets('the coach is muted here, so no line is put in her mouth', (
      t,
    ) async {
      phone(t);
      await t.pumpWidget(
        wrap(
          DemoPage(
            exercise: squat,
            exerciseIndex: 0,
            exerciseCount: 6,
            onReady: () {},
            onClose: () {},
          ),
        ),
      );
      // 演示页教练是静音的、没有连接，页面不能写一句像她说的话。
      expect(find.textContaining('我会'), findsNothing);
      expect(find.textContaining('带你'), findsNothing);
    });

    testWidgets('does not pretend there is a video when there is none', (
      t,
    ) async {
      phone(t);
      await t.pumpWidget(
        wrap(
          DemoPage(
            exercise: squat,
            exerciseIndex: 0,
            exerciseCount: 1,
            onReady: () {},
            onClose: () {},
          ),
        ),
      );
      expect(find.text('这个动作我还没有演示视频'), findsOneWidget);
    });

    testWidgets('without key points the card is simply not drawn', (t) async {
      phone(t);
      await t.pumpWidget(
        wrap(
          DemoPage(
            exercise: const PlannedExercise(name: '平板支撑', code: 'plank'),
            exerciseIndex: 0,
            exerciseCount: 1,
            onReady: () {},
            onClose: () {},
          ),
        ),
      );
      expect(find.text('平板支撑'), findsOneWidget);
      expect(find.text('1'), findsNothing);
    });

    testWidgets(
      'the hint does not promise voice control the page cannot hear',
      (t) async {
        phone(t);
        await t.pumpWidget(
          wrap(
            DemoPage(
              exercise: squat,
              exerciseIndex: 0,
              exerciseCount: 1,
              onReady: () {},
              onClose: () {},
            ),
          ),
        );
        expect(find.textContaining('准备好了'), findsNothing);
      },
    );
  });

  group('rest review page', () {
    late Duration now;
    late SessionFlow flow;

    SetResult result({
      Map<String, List<int>> errors = const {},
      int reps = 12,
      bool stoppedEarly = false,
      bool forced = false,
    }) => SetResult(
      setIndex: 1,
      reps: reps,
      evaluatedReps: reps,
      targetReps: 12,
      errors: errors,
      stoppedEarly: stoppedEarly,
      forcedPause: forced,
    );

    setUp(() {
      now = Duration.zero;
      flow = guidingFlow(exercises: const [squat], clock: () => now);
    });

    Future<void> open(WidgetTester t, {VoidCallback? onNext, String? focus}) =>
        t.pumpWidget(
          wrap(
            RestReviewPage(
              flow: flow,
              onNext: onNext ?? () {},
              onClose: () {},
              nextFocus: focus,
            ),
          ),
        );

    testWidgets('shows the countdown and the real set numbers', (t) async {
      phone(t);
      flow.finishSet(
        result(
          errors: {
            '右膝内扣': [9, 10, 11],
          },
        ),
      );
      await open(t);
      expect(find.text('00:45'), findsOneWidget);
      expect(find.text('/ 45s'), findsOneWidget);
      expect(find.text('第 1 组完成 · 休息一下'), findsOneWidget);
      expect(find.text('12 / 12'), findsOneWidget);
      expect(find.text('75%'), findsOneWidget);
      expect(find.text('1 项'), findsOneWidget);
      expect(find.text('右膝内扣出现 3 次'), findsOneWidget);
      expect(find.textContaining('第 9、10、11 次'), findsOneWidget);
      expect(
        t.widget<Text>(find.byKey(const ValueKey('review-detail'))).data,
        '在第 9、10、11 次。',
        reason: '只写事实，一个字的建议也不加',
      );
    });

    testWidgets('lists every recorded error with its own rep numbers', (
      t,
    ) async {
      phone(t);
      flow.finishSet(
        result(
          errors: {
            '右膝内扣': [11, 9, 10],
            '耸肩': [2, 1],
            '没有发生的项目': [],
          },
        ),
      );
      await open(t);
      expect(find.text('右膝内扣出现 3 次'), findsOneWidget);
      expect(find.text('在第 9、10、11 次。'), findsOneWidget);
      expect(find.text('耸肩出现 2 次'), findsOneWidget);
      expect(find.text('在第 1、2 次。'), findsOneWidget);
      expect(find.text('2 项'), findsOneWidget);
      expect(find.textContaining('没有发生的项目'), findsNothing);
    });

    testWidgets('a clean set says so instead of inventing a problem', (
      t,
    ) async {
      phone(t);
      flow.finishSet(result());
      await open(t);
      expect(find.text('100%'), findsOneWidget);
      expect(find.text('0 项'), findsOneWidget);
      expect(find.text('这一组我没看到动作错误'), findsOneWidget);
    });

    testWidgets('the notice states facts: no advice, no coach face', (t) async {
      phone(t);
      flow.finishSet(
        result(
          errors: {
            '右膝内扣': [9, 10, 11],
          },
        ),
      );
      await open(t);
      // 好不好、下一组怎么做由教练自己说；这里不替他说，也不放教练头像。
      for (final advice in ['下一组先把', '做稳', '不用加快速度', '保持这个状态', '休息好再继续']) {
        expect(find.textContaining(advice), findsNothing, reason: advice);
      }
      expect(find.byType(CoachOrb), findsNothing);
    });

    testWidgets('a clean set has no advice line at all', (t) async {
      phone(t);
      flow.finishSet(result());
      await open(t);
      expect(find.byKey(const ValueKey('review-detail')), findsNothing);
      expect(find.byType(CoachOrb), findsNothing);
    });

    testWidgets('a set stopped early states only what happened', (t) async {
      phone(t);
      flow.finishSet(result(reps: 7, stoppedEarly: true));
      await open(t);
      expect(find.text('这一组提前结束了'), findsOneWidget);
      expect(
        t.widget<Text>(find.byKey(const ValueKey('review-detail'))).data,
        '你完成了 7 次，我记下了。',
      );
    });

    testWidgets('a set the coach paused, with no error recorded, says so', (
      t,
    ) async {
      phone(t);
      flow.finishSet(result(forced: true));
      await open(t);
      expect(find.text('这一组中途暂停过一次'), findsOneWidget);
      expect(find.text('这一组我没看到动作错误'), findsNothing);
    });

    testWidgets('the extend and skip buttons change the clock', (t) async {
      phone(t);
      flow.finishSet(result());
      await open(t);
      await t.tap(find.text('+ 再休息 30 秒'));
      await t.pump();
      expect(find.text('/ 75s'), findsOneWidget);
      await t.tap(find.text('跳过休息'));
      await t.pump();
      expect(find.text('00:00'), findsOneWidget);
      expect(find.text('休息结束，准备好就开始'), findsOneWidget);
    });

    testWidgets('when the rest ends nothing starts by itself', (t) async {
      phone(t);
      var started = 0;
      flow.finishSet(result());
      await open(t, onNext: () => started++);
      now = const Duration(minutes: 5);
      await t.pump(const Duration(seconds: 2));
      expect(find.text('00:00'), findsOneWidget);
      expect(started, 0);
      expect(flow.state, TrainingState.resting);
    });

    testWidgets('the primary button starts the next set', (t) async {
      phone(t);
      var started = 0;
      flow.finishSet(result());
      await open(t, onNext: () => started++);
      expect(find.text('开始第 2 组'), findsOneWidget);
      await t.tap(find.text('开始第 2 组'));
      expect(started, 1);
    });

    testWidgets('the last set offers to finish the training', (t) async {
      phone(t);
      flow = guidingFlow(
        exercises: const [PlannedExercise(name: 'x', code: 'x', sets: 1)],
        clock: () => now,
      );
      flow.finishSet(result());
      await open(t);
      expect(find.text('完成训练'), findsOneWidget);
    });

    testWidgets('the next-focus block only appears when there is one', (
      t,
    ) async {
      phone(t);
      flow.finishSet(result());
      await open(t);
      expect(find.text('下一组，只关注这一点'), findsNothing);
      await open(t, focus: '把“右膝内扣”做稳');
      await t.pump();
      expect(find.text('把“右膝内扣”做稳'), findsOneWidget);
    });

    testWidgets('the page never shows a compare video it has no material for', (
      t,
    ) async {
      phone(t);
      flow.finishSet(
        result(
          errors: {
            '右膝内扣': [9],
          },
        ),
      );
      await open(t);
      expect(find.text('动作对比'), findsNothing);
    });
  });

  group('forced pause page', () {
    testWidgets('shows where he stopped and what went wrong', (t) async {
      phone(t);
      await t.pumpWidget(
        wrap(
          ForcedPausePage(
            exerciseName: '徒手深蹲',
            setIndex: 1,
            doneReps: 9,
            targetReps: 12,
            error: '右膝内扣',
            errorReps: const [6, 8, 9],
            onContinue: () {},
            onSkip: () {},
            onEnd: () {},
          ),
        ),
      );
      expect(find.text('训练已暂停'), findsOneWidget);
      expect(find.text('徒手深蹲 · 第 1 组 · 已完成 9 / 12 次'), findsOneWidget);
      expect(
        find.text('动作连续出了几次问题，我先让你停下来调整，别急着继续。'),
        findsOneWidget,
      );
      expect(find.text('第 6、8、9 次'), findsOneWidget);
      expect(find.text('09 / 12 次'), findsOneWidget);
      expect(find.text('从第 9 次继续，还有 3 次'), findsOneWidget);
    });

    testWidgets('continue, skip and end are wired', (t) async {
      phone(t);
      var cont = 0, skip = 0, end = 0;
      await t.pumpWidget(
        wrap(
          ForcedPausePage(
            exerciseName: 'x',
            setIndex: 1,
            doneReps: 9,
            targetReps: 12,
            error: 'e',
            errorReps: const [9],
            onContinue: () => cont++,
            onSkip: () => skip++,
            onEnd: () => end++,
          ),
        ),
      );
      await t.tap(find.text('再试'));
      await t.tap(find.text('跳过这个动作'));
      await t.tap(find.text('结束训练'));
      expect([cont, skip, end], [1, 1, 1]);
    });

    testWidgets('a user pause reads differently from an error pause', (
      t,
    ) async {
      phone(t);
      await t.pumpWidget(
        wrap(
          ForcedPausePage(
            exerciseName: 'x',
            setIndex: 1,
            doneReps: 9,
            targetReps: 12,
            byUser: true,
            onContinue: () {},
            onSkip: () {},
            onEnd: () {},
          ),
        ),
      );
      expect(
        find.text('你让我先停一下。准备好了就接着做，也可以跳过或结束。'),
        findsOneWidget,
      );
      // 用户主动暂停没有具体错误，不画错误卡片。
      expect(find.text('本组主要问题'), findsNothing);
    });

    testWidgets('the coach line appears only when given, no invented fix tip', (
      t,
    ) async {
      phone(t);
      await t.pumpWidget(
        wrap(
          ForcedPausePage(
            exerciseName: 'x',
            setIndex: 1,
            doneReps: 9,
            targetReps: 12,
            error: 'e',
            errorReps: const [9],
            onContinue: () {},
            onSkip: () {},
            onEnd: () {},
          ),
        ),
      );
      expect(find.text('修正方法'), findsNothing);
      expect(find.byKey(const ValueKey('forced-coach')), findsNothing);

      await t.pumpWidget(
        wrap(
          ForcedPausePage(
            exerciseName: 'x',
            setIndex: 1,
            doneReps: 9,
            targetReps: 12,
            error: 'e',
            errorReps: const [9],
            coachLine: '先保证每一次都稳定',
            onContinue: () {},
            onSkip: () {},
            onEnd: () {},
          ),
        ),
      );
      expect(find.text('“先保证每一次都稳定”'), findsOneWidget);
    });

    testWidgets('no more reps left shows a plain continue label', (t) async {
      phone(t);
      await t.pumpWidget(
        wrap(
          ForcedPausePage(
            exerciseName: 'x',
            setIndex: 1,
            doneReps: 12,
            targetReps: 12,
            error: 'e',
            errorReps: const [12],
            onContinue: () {},
            onSkip: () {},
            onEnd: () {},
          ),
        ),
      );
      expect(find.text('从第 12 次继续'), findsOneWidget);
    });
  });

  group('live overlay', () {
    LiveOverlay overlay({
      int reps = 6,
      CoachLink link = CoachLink.ready,
      CoachBubble bubble = const CoachBubble(),
      bool muted = false,
      int consecutive = 0,
      String? status,
      VoidCallback? onPause,
      VoidCallback? onMute,
      VoidCallback? onEndSet,
    }) => LiveOverlay(
      exerciseName: '徒手深蹲',
      reps: reps,
      targetReps: 12,
      setIndex: 1,
      totalSets: 3,
      link: link,
      bubble: bubble,
      paused: false,
      muted: muted,
      onToggleMute: onMute ?? () {},
      onPause: onPause ?? () {},
      onClose: () {},
      onEndSet: onEndSet,
      status: status,
      consecutiveErrors: consecutive,
    );

    testWidgets('shows count, set progress and link', (t) async {
      phone(t);
      await t.pumpWidget(wrap(Scaffold(body: overlay())));
      expect(find.text('06'), findsOneWidget);
      expect(find.text('/ 12'), findsOneWidget);
      expect(find.text('第 1 / 3 组'), findsOneWidget);
      expect(find.text('Lumi 在线'), findsOneWidget);
    });

    testWidgets('the training screen shows no coach captions', (t) async {
      phone(t);
      await t.pumpWidget(
        wrap(
          Scaffold(
            body: overlay(bubble: const CoachBubble(line: '七，手腕立住')),
          ),
        ),
      );
      expect(find.text('“七，手腕立住”'), findsNothing);
      expect(find.byKey(const ValueKey('live-bubble')), findsNothing);
    });

    testWidgets('a lost connection is shown honestly', (t) async {
      phone(t);
      await t.pumpWidget(
        wrap(Scaffold(body: overlay(link: CoachLink.reconnecting))),
      );
      expect(find.text('网络较差，重连中'), findsOneWidget);
      await t.pumpWidget(
        wrap(Scaffold(body: overlay(link: CoachLink.unavailable))),
      );
      expect(find.text('Lumi 不在线'), findsOneWidget);
    });

    testWidgets('consecutive errors are shown as a fact, not a countdown', (
      t,
    ) async {
      phone(t);
      await t.pumpWidget(wrap(Scaffold(body: overlay(consecutive: 4))));
      expect(find.text('同类错误连续 4 次'), findsOneWidget);
      expect(
        find.textContaining('4 / 3'),
        findsNothing,
        reason: '预警/强制暂停由代码阈值触发，页面只报事实',
      );
      await t.pumpWidget(wrap(Scaffold(body: overlay())));
      expect(find.byKey(const ValueKey('live-consecutive')), findsNothing);
    });

    testWidgets('mute, pause and end set buttons are wired', (t) async {
      phone(t);
      var mute = 0, pause = 0, end = 0;
      await t.pumpWidget(
        wrap(
          Scaffold(
            body: overlay(
              onMute: () => mute++,
              onPause: () => pause++,
              onEndSet: () => end++,
            ),
          ),
        ),
      );
      await t.tap(find.byKey(const ValueKey('live-mute')));
      await t.tap(find.byKey(const ValueKey('live-pause')));
      await t.tap(find.byKey(const ValueKey('live-endset')));
      expect([mute, pause, end], [1, 1, 1]);
    });

    testWidgets('the chip says online only while the coach is there', (t) async {
      phone(t);
      await t.pumpWidget(wrap(Scaffold(body: overlay())));
      expect(find.text('Lumi 在线'), findsOneWidget);
      expect(find.text('Lumi · 正在指导'), findsNothing);
      expect(find.byKey(const ValueKey('live-coach-subtitle')), findsNothing);
      for (final link in [
        CoachLink.connecting,
        CoachLink.reconnecting,
        CoachLink.unavailable,
      ]) {
        await t.pumpWidget(wrap(Scaffold(body: overlay(link: link))));
        expect(find.text('Lumi 在线'), findsNothing, reason: '$link');
      }
    });

    testWidgets('muted coach says so', (t) async {
      phone(t);
      await t.pumpWidget(wrap(Scaffold(body: overlay(muted: true))));
      expect(find.text('Lumi 已静音'), findsOneWidget);
    });

    testWidgets('pause and end are locked, not hidden, before the set starts', (
      t,
    ) async {
      phone(t);
      var mute = 0, pause = 0, end = 0;
      await t.pumpWidget(
        wrap(
          Scaffold(
            body: LiveOverlay(
              exerciseName: '徒手深蹲',
              reps: 0,
              targetReps: 12,
              setIndex: 1,
              totalSets: 3,
              link: CoachLink.ready,
              bubble: const CoachBubble(),
              paused: false,
              muted: false,
              preparing: true,
              onToggleMute: () => mute++,
              onPause: () => pause++,
              onClose: () {},
              onEndSet: () => end++,
            ),
          ),
        ),
      );
      // 三个按钮一直在原位，静音不会因为另外两个收起来而跑到正中间。
      expect(find.byKey(const ValueKey('live-mute')), findsOneWidget);
      expect(find.byKey(const ValueKey('live-pause')), findsOneWidget);
      expect(find.byKey(const ValueKey('live-endset')), findsOneWidget);
      final muteX = t.getCenter(find.byKey(const ValueKey('live-mute'))).dx;
      final pauseX = t.getCenter(find.byKey(const ValueKey('live-pause'))).dx;
      expect(muteX, lessThan(pauseX));
      await t.tap(find.byKey(const ValueKey('live-mute')));
      await t.tap(find.byKey(const ValueKey('live-pause')));
      await t.tap(find.byKey(const ValueKey('live-endset')));
      expect([mute, pause, end], [1, 0, 0], reason: '只有静音能点');
    });

    testWidgets('the status pill only shows when there is a status', (t) async {
      phone(t);
      await t.pumpWidget(wrap(Scaffold(body: overlay())));
      expect(find.byKey(const ValueKey('live-status')), findsNothing);
      await t.pumpWidget(wrap(Scaffold(body: overlay(status: '我没看到你，站进画面里吧'))));
      expect(find.text('我没看到你，站进画面里吧'), findsOneWidget);
    });
  });

  group('review summary', () {
    test('stability is the share of reps without a problem', () {
      const r = SetResult(
        setIndex: 1,
        reps: 12,
        evaluatedReps: 12,
        targetReps: 12,
        errors: {
          '右膝内扣': [9, 10, 11],
        },
      );
      final s = ReviewSummary.from(r);
      expect(s.stabilityPercent, 75);
      expect(s.mainError, '右膝内扣');
      expect(s.mainErrorReps, [9, 10, 11]);
    });

    test('the same rep with two errors counts once', () {
      const r = SetResult(
        setIndex: 1,
        reps: 10,
        evaluatedReps: 10,
        targetReps: 10,
        errors: {
          'a': [1, 2],
          'b': [2, 3],
        },
      );
      final s = ReviewSummary.from(r);
      expect(s.stabilityPercent, 70);
      expect(s.attentionCount, 2);
    });

    test('no reps gives no percentage', () {
      const r = SetResult(setIndex: 1, reps: 0, targetReps: 12);
      expect(ReviewSummary.from(r).stabilityPercent, isNull);
      expect(ReviewSummary.from(r).hasError, isFalse);
    });

    test('the most frequent error is the main one', () {
      const r = SetResult(
        setIndex: 1,
        reps: 12,
        evaluatedReps: 12,
        targetReps: 12,
        errors: {
          'a': [1],
          'b': [4, 5, 6],
        },
      );
      expect(ReviewSummary.from(r).mainError, 'b');
    });
  });
}
