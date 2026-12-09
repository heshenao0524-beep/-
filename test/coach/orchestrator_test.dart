import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';

import 'package:flutter_lina/coach/action_coverage.dart';
import 'package:flutter_lina/coach/coach_config.dart';
import 'package:flutter_lina/coach/orchestrator.dart';
import 'package:flutter_lina/coach/perception_event.dart';
import 'package:flutter_lina/coach/sdk_perception_adapter.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/voice/live/live_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

class Sent {
  Sent(this.text, this.respond, this.priority, this.maxTokens, this.expiresAt);
  final String text;
  final bool respond;
  final ObservationPriority priority;
  final int? maxTokens;
  final DateTime? expiresAt;
}

class FakeBridge implements LiveBridge {
  final sent = <Sent>[];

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
    sent.add(Sent(text, respond, priority, maxOutputTokens, expiresAt));
    if (respond) onPlaybackStart?.call('fake-reply');
  }

  @override
  Stream<BridgeEvent> get events => const Stream.empty();
  @override
  Future<void> connect({
    required String systemPrompt,
    required List<ToolDef> tools,
  }) async {}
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
  Future<void> rollover(String systemPrompt) async {}
  @override
  void pushMicAudio(Uint8List pcm16) {}
  @override
  Future<void> close() async {}
}

void main() {
  late FakeBridge bridge;
  late TrainingStateMachine machine;
  late Orchestrator o;
  final now = DateTime(2026, 11, 26, 10);

  setUp(() {
    bridge = FakeBridge();
    machine = TrainingStateMachine(initial: TrainingState.guiding);
    o = Orchestrator(bridge: bridge, machine: machine, clock: () => now)
      ..startSet(targetReps: 12, weightKg: 20);
  });

  RepPhaseEvent peak(int rep) =>
      RepPhaseEvent(0, phase: RepPhase.peak, repIndex: rep);

  test('暂停时只读查询保留真实组数次数；不会恢复、改偏好或发送带教', () {
    o.setIndex = 2;
    o.repCount = 4;
    final suspended = o.currentWorkoutFacts('坐姿推胸', perceptionSuspended: true);
    expect(suspended, contains('当前未接收动作检测'));
    expect(suspended, isNot(contains('检测进行中')));
    machine.pause();
    final facts = o.currentWorkoutFacts('坐姿推胸', perceptionSuspended: true);
    expect(facts, contains('这一组已暂停'));
    expect(facts, contains('第2组，本组计数4次'));
    expect(facts, isNot(contains('最近一次检测反馈')));
    expect(machine.state, TrainingState.forcedPause);
    expect(o.prefersEveryRepCount, isFalse);
    expect(bridge.sent, isEmpty);
  });

  group('带教：纠错不丢、按进度带', () {
    test('一次动作里有两个错误：两个都带上，不互相覆盖', () async {
      o.onPerception(const FormErrorEvent(0, errorType: '塌腕', repIndex: 1, side: 'right'));
      o.onPerception(const FormErrorEvent(0, errorType: '手肘抬高', repIndex: 1, side: 'left'));
      await Future<void>.value();
      final t = bridge.sent.single.text;
      expect(t, contains('右手塌腕'));
      expect(t, contains('检测所属动作：1'));
      expect(t, contains('左侧手肘抬高'));
      expect(o.repCount, 0);
    });

    test('纠错请求使用 coaching，4 秒有效期，回复上限 70', () async {
      o.onPerception(const FormErrorEvent(0, errorType: '塌腕', repIndex: 1));
      await Future<void>.value();
      final s = bridge.sent.single;
      expect(s.priority, ObservationPriority.coaching);
      expect(s.maxTokens, 70);
      expect(s.expiresAt, now.add(const Duration(seconds: 4)));
      expect(s.text, isNot(contains('[需要回应]')));
      expect(s.text, isNot(contains('动作参考：')), reason: '事件没有提供调法');
    });

    test('同一次同侧只记一次；不同侧和下一次同错都是新的观察', () async {
      const first = FormErrorEvent(0, errorType: '打开过大', repIndex: 1, side: 'left', cue: '两臂与肩成一线即可');
      o.onPerception(first);
      await Future<void>.value();
      expect(bridge.sent.single.text, contains('动作参考：两臂与肩成一线即可'));
      o.onPerception(first);
      await Future<void>.value();
      expect(bridge.sent, hasLength(1));
      o.onPerception(const FormErrorEvent(1, errorType: '打开过大', repIndex: 1, side: 'right'));
      await Future<void>.value();
      expect(bridge.sent.last.text, contains('右侧'));
      o.onPerception(const FormErrorEvent(2, errorType: '打开过大', repIndex: 2, side: 'left'));
      await Future<void>.value();
      expect(bridge.sent, hasLength(3));
      expect(bridge.sent.last.text, contains('左侧打开过大'));
      expect(bridge.sent.last.text, contains('检测所属动作：2'));
      expect(o.stats.errors['打开过大']!.reps, [1, 2]);
    });

    test('上一句说手腕，下一下可以直接管手肘；历史不是手腕已改正的证据', () async {
      o.onPerception(const FormErrorEvent(0, errorType: '塌腕', repIndex: 1));
      await Future<void>.value();
      o.noteCoachUtterance('手腕立住');
      o.onPerception(const FormErrorEvent(1, errorType: '手肘高度不对', repIndex: 2, cue: '肘抬高一点'));
      await Future<void>.value();
      final next = bridge.sent.last;
      expect(next.priority, ObservationPriority.coaching);
      expect(next.respond, isTrue);
      expect(next.text, contains('手肘高度不对'));
      expect(next.text, contains('检测所属动作：2'));
      expect(next.text, contains('肘抬高一点'));
      expect(next.text, contains('“手腕立住”'));
      for (final wrong in ['确认改善：', '别翘太高', '[需要回应]']) {
        expect(next.text, isNot(contains(wrong)));
      }
    });

    test('没有错误的这一下明说「没有收到纠错」，免得她复读自己上一句', () {
      o.onPerception(peak(1));
      expect(bridge.sent.single.text, contains('这一次没有收到任何纠错'));
      expect(bridge.sent.single.text, contains('尚无有效形态评估'));
    });

    test('没有形态检测的动作不说「未检测到错误」，也不夸动作标准', () {
      o.coverage = ActionCoverage.none;
      o.onPerception(peak(1));
      expect(o.latestEvent, isNot(contains('未检测到错误')));
      expect(bridge.sent.single.text, contains('没有形态检测，只有计数'));
    });

    test('只有动作结束后才出纠错的动作：说明「没收到不等于标准」', () {
      o.coverage = ActionCoverage.postRep;
      o.onPerception(peak(1));
      expect(bridge.sent.single.text, contains('不一定准'));
      expect(bridge.sent.single.text, contains('不等于动作标准'));
    });

    test('整组只发事实：前后半程均能参考要领，倒三、末次不切成预设口令', () {
      o.keyPoints = ['肩放松'];
      for (var i = 1; i <= 12; i++) {
        o.onPerception(peak(i));
        final turn = bridge.sent.last;
        expect(turn.text, contains('第$i/12次'));
        expect(turn.text, contains('肩放松'));
        expect(turn.text, isNot(contains('带教提示')));
        expect(turn.text, isNot(contains('[需要回应]')));
        expect(turn.priority, ObservationPriority.normal);
      }
      expect(bridge.sent[9].text, contains('还剩2次'));
      expect(bridge.sent.last.text, contains('这是最后一次'));
    });

    test('顶点之前同次先报改对、再报新错：事实合并，不发送两条相互竞争的语音指令', () async {
      o.onPerception(const FormErrorEvent(0, errorType: '塌腕', repIndex: 1));
      await Future<void>.value();
      o.onPerception(const RulePassEvent(1, ruleLabel: '塌腕', repIndex: 2));
      o.onPerception(const FormErrorEvent(1, errorType: '耸肩', repIndex: 2));
      await Future<void>.value();
      o.onPerception(peak(2));
      expect(bridge.sent, hasLength(2));
      final next = bridge.sent.last.text;
      expect(next, contains('确认改善：塌腕'));
      expect(next, contains('耸肩'));
      expect(next.indexOf('确认改善：塌腕'), lessThan(next.indexOf('耸肩')));
      expect(next, contains('检测所属动作：2'));
      expect(next, isNot(contains('[需要回应]')));
    });

    test('新组的相同编号重新评估，不引用上一组的教练转写', () async {
      const first = FormErrorEvent(0, errorType: '塌腕', repIndex: 1);
      o.onPerception(first);
      await Future<void>.value();
      o.noteCoachUtterance('上一组的提醒');
      o.startSet(targetReps: 8);
      o.onPerception(first);
      await Future<void>.value();
      expect(bridge.sent, hasLength(2));
      expect(bridge.sent.last.text, isNot(contains('上一组的提醒')));
    });

    test('不靠沉默判断改正：同项正式 PASS 才给具体反馈', () {
      o.onPerception(const FormErrorEvent(0, errorType: '塌腕', repIndex: 1));
      o.onPerception(peak(1));
      o.onPerception(peak(2));
      expect(bridge.sent.last.text, isNot(contains('改过来了')));
      final before = bridge.sent.length;
      o.onPerception(const RulePassEvent(1, ruleLabel: '双手不同步', repIndex: 2));
      expect(bridge.sent.length, before);
      o.onPerception(const RulePassEvent(2, ruleLabel: '塌腕', repIndex: 2));
      expect(bridge.sent.last.text, contains('确认改善：塌腕（仅此项）'));
      expect(bridge.sent.last.text, contains('计数 2'));
    });

    test('他反驳「我没塌腕」：这一组不再提，已经排着的也撤掉', () {
      o.onPerception(const FormErrorEvent(0, errorType: '塌腕', repIndex: 1));
      expect(o.dispute('塌腕'), '塌腕');
      expect(o.latestEvent, isNull, reason: '立刻重连也不能重新引用刚被否认的判定');
      o.onPerception(peak(1));
      expect(bridge.sent.single.text, isNot(contains('本次：塌腕')));
      o.onPerception(const FormErrorEvent(0, errorType: '塌腕', repIndex: 2));
      o.onPerception(peak(2));
      expect(bridge.sent.last.text, isNot(contains('塌腕，')));
      expect(bridge.sent.last.priority, ObservationPriority.normal);
      expect(bridge.sent.last.text, isNot(contains('没有收到任何纠错')));
      expect(o.latestEvent, '第2次完成', reason: '否认检测不是一次干净动作的证据');
      expect(o.stats.isDisputed('塌腕'), isTrue, reason: '记着他不认，复盘要看');
    });

    test('延后裁决的动作：检测已被否认，不把它说成尚未收到纠错', () {
      o.coverage = ActionCoverage.postRep;
      o.onPerception(const FormErrorEvent(0, errorType: '塌腕', repIndex: 1));
      o.dispute('塌腕');
      o.onPerception(peak(1));
      expect(o.latestEvent, '第1次完成');
    });

    test('待发的两项改善只撤回被反驳的一项，进度查询也不把它带回来', () async {
      for (final label in ['塌腕', '耸肩']) {
        o.onPerception(FormErrorEvent(0, errorType: label, repIndex: 1));
      }
      await Future<void>.value();
      for (final label in ['塌腕', '耸肩']) {
        o.onPerception(RulePassEvent(1, ruleLabel: label, repIndex: 2));
      }
      o.dispute('塌腕');
      o.onPerception(peak(2));
      expect(bridge.sent.last.text, contains('确认改善：耸肩'));
      expect(bridge.sent.last.text, isNot(contains('塌腕')));
      expect(o.latestEvent, contains('耸肩'));
      o.dispute('耸肩');
      expect(o.latestEvent, isNull);
    });

    test('反驳时说的是简称也对得上已出现的标签', () {
      o.onPerception(const FormErrorEvent(0, errorType: '手肘抬高', repIndex: 1));
      expect(o.dispute('手肘'), '手肘抬高');
    });

    test('反驳不带到下一组', () async {
      o.onPerception(const FormErrorEvent(0, errorType: '塌腕', repIndex: 1));
      o.dispute('塌腕');
      await Future<void>.value();
      expect(bridge.sent, isEmpty);
      o.startSet(targetReps: 12);
      o.onPerception(const FormErrorEvent(0, errorType: '塌腕', repIndex: 1));
      await Future<void>.value();
      expect(bridge.sent.single.text, contains('塌腕'));
      expect(bridge.sent.single.text, contains('检测所属动作：1'));
    });
  });


  group('干净的一次要等纠错结果再开口', () {
    Orchestrator held(FakeBridge b) => Orchestrator(
      bridge: b,
      machine: machine,
      clock: () => now,
      config: const CoachConfig(verdictWait: Duration(milliseconds: 2500)),
    )..startSet(targetReps: 12);

    test('顶点后没错误：等到这一次确认才说，不是当场说', () {
      fakeAsync((async) {
        final oo = held(bridge);
        oo.onPerception(peak(1));
        async.flushMicrotasks();
        expect(bridge.sent, isEmpty, reason: '还不知道这一次有没有错');
        oo.onPerception(const RepPhaseEvent(0, phase: RepPhase.end, repIndex: 1));
        async.flushMicrotasks();
        expect(bridge.sent.single.text, contains('第1/12次'));
        expect(bridge.sent.single.text, contains('没有收到任何纠错'));
      });
    });

    test('纠错晚到：和这一次一起说，不先夸后报错', () {
      fakeAsync((async) {
        final oo = held(bridge);
        oo.onPerception(peak(3));
        async.elapse(const Duration(milliseconds: 900));
        expect(bridge.sent, isEmpty);
        oo.onPerception(const FormErrorEvent(0, errorType: '双手不同步', repIndex: 3));
        async.flushMicrotasks();
        final s = bridge.sent.single;
        expect(s.priority, ObservationPriority.coaching);
        expect(s.text, contains('双手不同步'));
        expect(s.text, isNot(contains('没有收到任何纠错')));
        expect(oo.stats.errors['双手不同步']!.reps, [3]);
      });
    });

    test('一直没有确认：超时也要开口，不会哑掉', () {
      fakeAsync((async) {
        final oo = held(bridge);
        oo.onPerception(peak(1));
        async.elapse(const Duration(milliseconds: 2400));
        expect(bridge.sent, isEmpty);
        async.elapse(const Duration(milliseconds: 200));
        expect(bridge.sent, hasLength(1));
      });
    });

    test('下一次顶点到了而上一次还压着：先交出上一次，次序不乱', () {
      fakeAsync((async) {
        final oo = held(bridge);
        oo.onPerception(peak(1));
        oo.onPerception(peak(2));
        async.flushMicrotasks();
        expect(bridge.sent.first.text, contains('检测所属动作：1\n进度背景：第1组，计数 2，目标 12'));
      });
    });

    test('收尾前压着的最后一次不单独说，只留收尾话', () {
      fakeAsync((async) {
        final oo = held(bridge);
        oo.onPerception(peak(12));
        oo.endSet(reps: 12);
        async.elapse(const Duration(seconds: 5));
        expect(bridge.sent, hasLength(1));
        expect(bridge.sent.single.text, contains('结束'));
      });
    });

    test('同次一项改善、另一项仍需纠正：合成一个回合，两条证据都在', () {
      fakeAsync((async) {
        final oo = held(bridge);
        oo.onPerception(const FormErrorEvent(0, errorType: '双手不同步', repIndex: 1));
        oo.onPerception(peak(1));
        oo.onPerception(peak(2));
        oo.onPerception(const RulePassEvent(1, ruleLabel: '双手不同步', repIndex: 2));
        oo.onPerception(const FormErrorEvent(1, errorType: '塌腕', repIndex: 2));
        async.flushMicrotasks();
        expect(bridge.sent, hasLength(2));
        expect(bridge.sent.last.text, contains('确认改善：双手不同步'));
        expect(bridge.sent.last.text, contains('塌腕'));
        expect(bridge.sent.last.text, contains('计数 2'));
        expect(bridge.sent.last.priority, ObservationPriority.coaching);
      });
    });

    test('最后一次刚改善就收组：只交给本组收尾，不丢失也不带到下一组', () {
      fakeAsync((async) {
        final oo = held(bridge);
        oo.onPerception(const FormErrorEvent(0, errorType: '双手不同步', repIndex: 11));
        oo.onPerception(peak(11));
        oo.onPerception(peak(12));
        oo.onPerception(const RulePassEvent(1, ruleLabel: '双手不同步', repIndex: 12));
        oo.endSet(reps: 12);
        async.elapse(const Duration(seconds: 3));
        expect(bridge.sent, hasLength(2));
        expect(bridge.sent.last.text, contains('第12次：确认改善：双手不同步（仅此项）'));
        oo.startSet(targetReps: 12);
        oo.onPerception(peak(1));
        async.elapse(const Duration(seconds: 3));
        expect(bridge.sent.last.text, isNot(contains('确认改善：')));
      });
    });
  });

  group('counting', () {
    for (final wristPassed in [false, true]) {
      test('腕后肘低：只交一次观察，${wristPassed ? "保留已证实的腕部改善" : "不把没报腕错当成改好"}', () async {
        o.onPerception(const FormErrorEvent(0, repIndex: 1, errorType: '塌腕'));
        o.onPerception(peak(1));
        await Future<void>.value();
        if (wristPassed) {
          o.onPerception(const RulePassEvent(0, repIndex: 2, ruleLabel: '塌腕'));
        }
        o.onPerception(const FormErrorEvent(0, repIndex: 2, errorType: '手肘高度不对', detail: '手肘位置偏低'));
        o.onPerception(peak(2));
        await Future<void>.value();
        expect(bridge.sent, hasLength(2));
        final msg = bridge.sent.last.text;
        const elbow = '观察到：手肘高度不对：手肘位置偏低\n';
        expect(msg, startsWith(wristPassed
            ? '[观察] 确认改善：塌腕（仅此项）\n$elbow'
            : '[观察] $elbow'));
        expect(msg.contains('确认改善：塌腕（仅此项）'), wristPassed);
        expect(msg.contains('腕'), wristPassed);
        expect('计数 2'.allMatches(msg), hasLength(1));
        expect(msg, isNot(contains('逐下报数')));
      });
    }

    test('旧检测在新顶点同一调用栈被提交：归属留在旧动作，计数取新顶点', () {
      o.onPerception(peak(1));
      o.onPerception(const FormErrorEvent(0, repIndex: 1, errorType: '塌腕'));
      o.onPerception(peak(2));
      final msg = bridge.sent.singleWhere((r) => r.text.contains('观察到：塌腕')).text;
      expect(msg, contains('检测所属动作：1\n进度背景：第1组，计数 2'));
    });

    test('晚到的正式改善保留所属动作，用户取消报数后不残留偏好', () async {
      o.setRepCountPreference(true, thisSetOnly: true);
      o.onPerception(const FormErrorEvent(0, repIndex: 1, errorType: '塌腕'));
      o.onPerception(peak(1));
      await Future<void>.value();
      expect(bridge.sent.single.text, contains('用户明确要求逐下报数'));
      o.setRepCountPreference(false, thisSetOnly: true);
      o.onPerception(peak(3));
      o.onPerception(const RulePassEvent(0, repIndex: 2, ruleLabel: '塌腕'));
      final msg = bridge.sent.last.text;
      expect(msg, contains('确认改善：塌腕（仅此项）\n检测所属动作：2\n进度背景：第1组，计数 3'));
      expect(msg, isNot(contains('逐下报数')));
      expect(o.latestEvent, contains('第2次：确认改善：塌腕'));
    });

    test('同批跨次结果只投递一次，迟到的改善不能挂到新的肘部检测上', () async {
      o.onPerception(const FormErrorEvent(0, repIndex: 1, errorType: '塌腕'));
      o.onPerception(peak(1));
      await Future<void>.value();
      o.onPerception(const RulePassEvent(0, repIndex: 2, ruleLabel: '塌腕'));
      o.onPerception(const FormErrorEvent(0, repIndex: 2, errorType: '耸肩'));
      o.onPerception(const FormErrorEvent(0, repIndex: 3, errorType: '手肘高度不对', detail: '肘偏低'));
      o.onPerception(peak(3));
      await Future<void>.value();
      expect(bridge.sent, hasLength(2));
      final msg = bridge.sent.last.text;
      expect(msg, contains('检测所属动作：2\n确认改善：塌腕（仅此项）\n观察到：耸肩'));
      expect(msg, contains('检测所属动作：3\n观察到：手肘高度不对：肘偏低'));
      expect('进度背景：'.allMatches(msg), hasLength(1));
      expect(msg, contains('进度背景：第1组，计数 3'));
    });

    test('已经数到三才补到第一下的检测，不能回报一或把旧错当成新错', () async {
      o.setRepCountPreference(true, thisSetOnly: true);
      o.onPerception(peak(3));
      o.onPerception(const FormErrorEvent(0, repIndex: 1, errorType: '塌腕'));
      await Future<void>.value();
      final msg = bridge.sent.last.text;
      expect(msg, startsWith('[观察] 观察到：塌腕\n'));
      expect(msg, contains('检测所属动作：1'));
      expect(msg, contains('进度背景：第1组，计数 3'));
      expect(msg, contains('逐下报数'));
      expect(o.repCount, 3);
    });

    test('every peak hands her the facts and a turn, no schedule in code', () {
      for (var i = 1; i <= 12; i++) {
        o.onPerception(peak(i));
      }
      expect(bridge.sent, hasLength(12));
      expect(
        bridge.sent.every((s) => s.respond),
        isTrue,
        reason: '她要有机会开口；说不说由她自己定',
      );
      expect(bridge.sent[2].text, contains('第3/12次'));
      expect(o.repCount, 12);
    });

    test('the turn is permission, not an order, and has no script', () {
      o.onPerception(peak(1));
      final text = bridge.sent.single.text;
      expect(text, isNot(contains('[需要回应]')), reason: '那个标记留给“该你开口了”的时刻');
      for (final script in ['先报', '不超过', '说什么你判断', '该你开口']) {
        expect(text, isNot(contains(script)), reason: script);
      }
    });

    test('she is told how many are left, and which is the last', () {
      for (var i = 1; i <= 12; i++) {
        o.onPerception(peak(i));
      }
      expect(bridge.sent[9].text, contains('还剩2次'));
      expect(bridge.sent[10].text, contains('还剩1次'));
      expect(bridge.sent.last.text, contains('这是最后一次'));
    });

    test(
      'the peak still updates the count without repeating a correction',
      () async {
        o.onPerception(peak(1));
        o.onPerception(
          const FormErrorEvent(0, errorType: '塌腕', repIndex: 2, side: 'right'),
        );
        await Future<void>.value();
        expect(o.repCount, 1);
        expect(bridge.sent.last.text, contains('塌腕'));
        expect(bridge.sent.last.text, contains('检测所属动作：2'));
        o.onPerception(peak(2));
        expect(o.repCount, 2);
        expect(bridge.sent, hasLength(2));
      },
    );

    test(
      'observation expires after the configured ttl and is length capped',
      () {
        o.onPerception(peak(1));
        final s = bridge.sent.single;
        expect(s.expiresAt, now.add(const Duration(milliseconds: 1500)));
        expect(s.maxTokens, 40, reason: '纠错加一句提醒要放得下，不再是 12 字的电报体');
      },
    );

    test('ttl and length follow the config', () {
      final o2 = Orchestrator(
        bridge: bridge,
        machine: machine,
        config: const CoachConfig(
          peakObservationTtl: Duration(milliseconds: 800),
          maxSetReplyTokens: 16,
        ),
        clock: () => now,
      )..startSet(targetReps: 10);
      o2.onPerception(peak(1));
      expect(
        bridge.sent.last.expiresAt,
        now.add(const Duration(milliseconds: 800)),
      );
      expect(bridge.sent.last.maxTokens, 16);
    });

    test('peaks outside guiding are ignored', () {
      final m = TrainingStateMachine(initial: TrainingState.resting);
      final o2 = Orchestrator(bridge: bridge, machine: m, clock: () => now);
      o2.onPerception(peak(1));
      expect(bridge.sent, isEmpty);
    });
  });

  group('form error gate', () {
    test(
      'error before the peak is sent immediately with its rep and side',
      () async {
        o.onPerception(
          const FormErrorEvent(0, errorType: '塌腕', repIndex: 1, side: 'right'),
        );
        await Future<void>.value();
        expect(o.repCount, 0);
        expect(bridge.sent.single.text, contains('右手塌腕'));
        expect(bridge.sent.single.text, contains('检测所属动作：1'));
      },
    );

    test('error after the peak does not wait for the next rep', () async {
      o.onPerception(peak(1));
      o.onPerception(const FormErrorEvent(0, errorType: '没回到位', repIndex: 1));
      await Future<void>.value();
      expect(o.repCount, 1);
      expect(bridge.sent.last.text, contains('没回到位'));
      expect(bridge.sent.last.text, contains('计数 1'));
      expect(bridge.sent.last.priority, ObservationPriority.coaching);
      o.onPerception(peak(2));
      expect(bridge.sent.last.priority, ObservationPriority.normal);
      expect(bridge.sent.last.text, isNot(contains('没回到位')));
    });

    for (final s in TrainingState.values.where(
      (s) => s != TrainingState.guiding,
    )) {
      test('errors are dropped and counted in $s', () {
        final m = TrainingStateMachine(initial: s);
        final o2 = Orchestrator(bridge: bridge, machine: m, clock: () => now);
        o2.onPerception(const FormErrorEvent(0, errorType: '塌腕', repIndex: 1));
        expect(o2.droppedFormErrors, 1);
        expect(o2.stats.errors, isEmpty);
        expect(bridge.sent, isEmpty);
      });
    }
  });

  group('set end', () {
    test('wrap-up can still relay the latest correction if it displaced its reply', () async {
      o.onPerception(
        const FormErrorEvent(
          0,
          errorType: '耸肩',
          repIndex: 12,
          cue: '放松右肩',
        ),
      );
      await Future<void>.value();
      expect(bridge.sent.single.priority, ObservationPriority.coaching);

      o.endSet(reps: 12);
      final wrap = bridge.sent.last;
      expect(wrap.priority, ObservationPriority.high);
      expect(wrap.text, contains('放松右肩'));
      expect(wrap.text, isNot(contains('补一句')), reason: '组末提供事实，不命令补播');
    });

    test('endSet asks for a wrap-up line without moving the state', () {
      o.onPerception(peak(12));
      bridge.sent.clear();
      o.endSet();
      // 状态迁移（guiding → resting）由页面在收尾播完后执行，编排器不动状态机。
      expect(machine.state, TrainingState.guiding);
      final s = bridge.sent.single;
      expect(s.respond, isTrue);
      expect(s.priority, ObservationPriority.high);
      expect(s.text, contains('完成12次'));
      expect(s.text, contains('接下来：进入组间休息'));
      expect(s.text, contains('目标12次'));
      expect(s.text, isNot(contains('让他去看手机')));
    });

    test('a clean set is told to rest in place', () {
      o.onPerception(peak(12));
      bridge.sent.clear();
      o.endSet(clean: true);
      expect(bridge.sent.single.text, contains('接下来：留在训练画面休息'));
      expect(bridge.sent.single.text, contains('剩10秒时系统会再叫你'));
    });

    test('endSet is ignored outside guiding', () {
      final m = TrainingStateMachine(initial: TrainingState.resting);
      final o2 = Orchestrator(bridge: bridge, machine: m, clock: () => now);
      o2.endSet();
      expect(bridge.sent, isEmpty);
      expect(m.state, TrainingState.resting);
    });
  });

  test('recent coach utterances are carried and capped', () {
    for (var i = 1; i <= 8; i++) {
      o.noteCoachUtterance('话$i');
    }
    o.onPerception(peak(1));
    final text = bridge.sent.single.text;
    expect(text, contains('“话8”'));
    expect(text, contains('“话4”'));
    expect(text, isNot(contains('“话3”')));
  });

  test('the time of each rep rides on its peak and reaches the coach', () {
    // 真实适配器把向心时长放在顶点事件上；结束事件不带。
    for (var i = 1; i <= 6; i++) {
      o.onPerception(
        RepPhaseEvent(
          0,
          phase: RepPhase.peak,
          repIndex: i,
          concentricMs: i <= 3 ? 1800 : 2520,
        ),
      );
    }
    final text = bridge.sent.last.text;
    expect(text, contains('最先记到的3次平均1.8秒，最近记到的3次平均2.5秒'));
    expect(text, isNot(contains('吃力')));
  });

  test('an end event adds no time of its own', () {
    for (var i = 1; i <= 6; i++) {
      o.onPerception(
        RepPhaseEvent(0, phase: RepPhase.end, repIndex: i, concentricMs: 2000),
      );
    }
    o.onPerception(peak(7));
    expect(bridge.sent.single.text, isNot(contains('用时')));
  });

  test('what the real adapter sends is what reaches the coach', () {
    // 单元测试自己造的事件会和真实适配器对不上（以前时长放错了事件，真机上一直没有）。
    // 这里用真实适配器的输出，经过编排器，看教练收到的观察。
    final a = SdkPerceptionAdapter(
      effortPhase: 'PUSHING',
      returnPhase: 'RETURNING',
    );
    Map<String, dynamic> frame(String phase, int completed) => {
      'row': {'valid': true, 'phase': phase},
      'completed_reps': completed,
      'events': <Map<String, dynamic>>[],
    };
    var t = 0;
    for (var rep = 1; rep <= 7; rep++) {
      final effort = rep <= 3 ? 1000 : 1600;
      for (final e in a.onFrame(frame('PUSHING', rep - 1), t)) {
        o.onPerception(e);
      }
      t += effort;
      for (final e in a.onFrame(frame('RETURNING', rep - 1), t)) {
        o.onPerception(e);
      }
      t += 700;
      // SDK 在回位做完时确认这一次。
      for (final e in a.onFrame(frame('RETURNING', rep), t)) {
        o.onPerception(e);
      }
    }
    expect(bridge.sent, hasLength(7));
    expect(bridge.sent.last.text, contains('第7/12次'));
    expect(bridge.sent.last.text, contains('最先记到的3次平均1.0秒，最近记到的3次平均1.6秒'));
  });

  test('a rep the adapter could not time stays a gap at the set end', () {
    // 暂停后接着做：第 3 次顶点没有用时。组末的列表要写第几次，不能让后面的错位。
    for (var i = 1; i <= 5; i++) {
      o.onPerception(
        RepPhaseEvent(
          0,
          phase: RepPhase.peak,
          repIndex: i,
          concentricMs: i == 3 ? null : 1000 + i * 100,
        ),
      );
    }
    bridge.sent.clear();
    o.endSet();
    final text = bridge.sent.single.text;
    expect(text, contains('第1次1.1、第2次1.2、第4次1.4、第5次1.5'));
    expect(text, isNot(contains('第3次')));
  });

  test('continuing after a forced pause keeps what the set already has', () {
    o.onPerception(
      FormErrorEvent(0, errorType: '塌腕', repIndex: 2, side: 'right'),
    );
    for (var i = 1; i <= 3; i++) {
      o.onPerception(
        RepPhaseEvent(
          0,
          phase: RepPhase.peak,
          repIndex: i,
          concentricMs: 1000 + i * 100,
        ),
      );
    }
    // 暂停页点「再试」：从第 3 次接着做。
    o.startSet(targetReps: 12, continuing: true);
    o.repCount = 3;
    o.onPerception(
      RepPhaseEvent(0, phase: RepPhase.peak, repIndex: 4, concentricMs: 1500),
    );
    bridge.sent.clear();
    o.endSet();
    final text = bridge.sent.single.text;
    expect(text, contains('塌腕1次，第2次'));
    expect(text, contains('第1次1.1、第2次1.2、第3次1.3、第4次1.5'));
  });

  test('a fresh set starts from nothing', () {
    o.onPerception(
      RepPhaseEvent(0, phase: RepPhase.peak, repIndex: 1, concentricMs: 1100),
    );
    o.startSet(targetReps: 12);
    expect(o.stats.timedReps, isEmpty);
  });

  test('the coach never counts past the target', () {
    for (var i = 1; i <= 14; i++) {
      o.onPerception(peak(i));
    }
    expect(bridge.sent, hasLength(12));
    expect(o.repCount, 12);
  });

  test('the set end tells the coach the count on the screen', () {
    for (var i = 1; i <= 6; i++) {
      o.onPerception(peak(i));
    }
    bridge.sent.clear();
    o.endSet(reps: 4); // 屏幕只确认了 4 次
    expect(bridge.sent.single.text, contains('完成4次'));
  });

  group('the confirmed rep gives the time, numbers never repeat', () {
    test('an end event corrects the time of an announced rep, no new turn', () {
      // 第一次翻转被 SDK 拒绝（0.8 秒），后来认下的那次是 2.5 秒。
      o.onPerception(
        RepPhaseEvent(0, phase: RepPhase.peak, repIndex: 1, concentricMs: 800),
      );
      expect(o.stats.concentricMsByRep[1], 800);
      o.onPerception(
        RepPhaseEvent(0, phase: RepPhase.end, repIndex: 1, concentricMs: 2500),
      );
      expect(o.stats.concentricMsByRep[1], 2500);
      expect(bridge.sent, hasLength(1), reason: '结束事件不再报一遍');
    });

    test('the real adapter: a rejected attempt does not leak its time', () {
      final a = SdkPerceptionAdapter(
        effortPhase: 'PUSHING',
        returnPhase: 'RETURNING',
      );
      void f(String phase, int at, int completed) {
        for (final e in a.onFrame({
          'row': {'valid': true, 'phase': phase},
          'completed_reps': completed,
          'events': <Map<String, dynamic>>[],
        }, at)) {
          o.onPerception(e);
        }
      }

      f('PUSHING', 0, 0);
      f('RETURNING', 800, 0); // 被拒绝的尝试
      f('PUSHING', 1000, 0);
      f('RETURNING', 3500, 0); // 被认下的一次：2.5 秒
      f('RETURNING', 3900, 1);
      expect(bridge.sent, hasLength(1));
      expect(o.stats.concentricMsByRep, {1: 2500});
    });

    test('a rep number already given is not given again', () {
      o.onPerception(peak(1));
      o.onPerception(peak(2));
      o.onPerception(peak(2)); // 暂停恢复后迟到的同一次
      o.onPerception(peak(1));
      expect(bridge.sent, hasLength(2));
      expect(o.repCount, 2);
      o.onPerception(peak(3));
      expect(bridge.sent, hasLength(3));
    });

    test('the set end drops an announced rep the screen never confirmed', () {
      for (var i = 1; i <= 4; i++) {
        o.onPerception(
          RepPhaseEvent(
            0,
            phase: RepPhase.peak,
            repIndex: i,
            concentricMs: 1000 + i * 100,
          ),
        );
      }
      // 第 4 次报过数，SDK 没确认；它的错误也不属于这一组。
      o.onPerception(
        FormErrorEvent(0, errorType: '塌腕', repIndex: 4, side: 'left'),
      );
      bridge.sent.clear();
      o.endSet(reps: 3);
      expect(o.stats.concentricMsByRep.keys, [1, 2, 3]);
      expect(o.stats.errors, isEmpty);
      final text = bridge.sent.single.text;
      expect(text, contains('完成3次'));
      expect(text, isNot(contains('第4次')));
      expect(text, isNot(contains('塌腕')));
    });
  });

  group('the set number the coach is told follows setIndex', () {
    // 页面进入下一组时把 setIndex 同步过来（见 session_page 的 _onCounterStarted）。
    // 编排器自己不数组数，所以观察里的“第N组”只能跟着它走。
    test('a peak says the set the page last reported', () {
      o.setIndex = 2;
      o.onPerception(peak(1));
      expect(bridge.sent.single.text, contains('第2组 第1/12次'));
      expect(bridge.sent.single.text, isNot(contains('第1组')));
    });

    test('the set end wrap-up says the same set', () {
      o.setIndex = 3;
      o.onPerception(peak(12));
      bridge.sent.clear();
      o.endSet();
      expect(bridge.sent.single.text, contains('第3组结束'));
    });

    test('starting the next set keeps the number the page gave', () {
      o.setIndex = 2;
      o.startSet(targetReps: 10);
      o.onPerception(peak(1));
      expect(o.setIndex, 2, reason: 'startSet 不该把组号清回 1');
      expect(bridge.sent.single.text, contains('第2组 第1/10次'));
    });

    test('a change mid-session shows from the next observation on', () {
      o.onPerception(peak(1));
      expect(bridge.sent.last.text, contains('第1组 第1/12次'));
      o.setIndex = 2;
      o.onPerception(peak(2));
      expect(bridge.sent.last.text, contains('第2组 第2/12次'));
    });
  });

  test(
    'resetForNewExercise clears the weight, startSet keeps it otherwise',
    () {
      final bridge = FakeBridge();
      final machine = TrainingStateMachine();
      final o = Orchestrator(bridge: bridge, machine: machine)
        ..startSet(targetReps: 10, weightKg: 25)
        ..startSet(targetReps: 10);
      expect(o.weightKg, 25);
      o.resetForNewExercise();
      expect(o.weightKg, isNull);
      o.startSet(targetReps: 10);
      expect(o.weightKg, isNull);
    },
  );
}
