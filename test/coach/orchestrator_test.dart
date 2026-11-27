import 'dart:typed_data';

import 'package:flutter_lina/coach/coach_config.dart';
import 'package:flutter_lina/coach/orchestrator.dart';
import 'package:flutter_lina/coach/perception_event.dart';
import 'package:flutter_lina/coach/sdk_perception_adapter.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/voice/realtime/realtime_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

class Sent {
  Sent(this.text, this.respond, this.priority, this.maxTokens, this.expiresAt);
  final String text;
  final bool respond;
  final ObservationPriority priority;
  final int? maxTokens;
  final DateTime? expiresAt;
}

class FakeBridge implements RealtimeBridge {
  final sent = <Sent>[];

  @override
  void sendObservation(
    String text, {
    required bool respond,
    ObservationPriority priority = ObservationPriority.normal,
    int? maxOutputTokens,
    DateTime? expiresAt,
  }) => sent.add(Sent(text, respond, priority, maxOutputTokens, expiresAt));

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
    machine = TrainingStateMachine(initial: TrainingState.inSet);
    o = Orchestrator(bridge: bridge, machine: machine, clock: () => now)
      ..startSet(targetReps: 12, weightKg: 20);
  });

  RepPhaseEvent peak(int rep) =>
      RepPhaseEvent(0, phase: RepPhase.peak, repIndex: rep);

  group('counting', () {
    test(
      'every peak reaches the coach, but she is not asked to talk every time',
      () {
        for (var i = 1; i <= 3; i++) {
          o.onPerception(peak(i));
        }
        expect(bridge.sent, hasLength(3), reason: '每一下的事实都给她');
        expect(bridge.sent[0].respond, isTrue, reason: '第一下开个头');
        expect(bridge.sent[1].respond, isFalse, reason: '没问题的中间几下留白');
        expect(bridge.sent[2].respond, isFalse);
        expect(bridge.sent[2].text, contains('第3/12次'));
        expect(bridge.sent[2].text, isNot(contains('[需要回应]')));
        expect(o.repCount, 3);
      },
    );

    test(
      'she gets a turn after a few quiet reps, so the set is not silent',
      () {
        for (var i = 1; i <= 6; i++) {
          o.onPerception(peak(i));
        }
        // 第 1 下开口，然后安静 3 下，第 5 下再给她一次。
        expect(bridge.sent.map((s) => s.respond).toList(), [
          true,
          false,
          false,
          false,
          true,
          false,
        ]);
      },
    );

    test('a rep with a problem always gets a turn', () {
      o.onPerception(peak(1));
      o.onPerception(peak(2));
      o.onPerception(
        FormErrorEvent(0, errorType: '塌腕', repIndex: 3, side: 'right'),
      );
      o.onPerception(peak(3));
      expect(bridge.sent.last.respond, isTrue);
      expect(bridge.sent.last.text, contains('塌腕'));
    });

    test('the last reps always get a turn', () {
      for (var i = 1; i <= 12; i++) {
        o.onPerception(peak(i));
      }
      final last3 = bridge.sent.skip(9).map((s) => s.respond).toList();
      expect(last3, [true, true, true]);
      expect(bridge.sent.last.text, contains('这是最后一次'));
      expect(bridge.sent[10].text, contains('还剩1次'));
    });

    test('a turn is a signal, not a script', () {
      o.onPerception(peak(1));
      final text = bridge.sent.single.text;
      expect(text, endsWith('[需要回应] 第1次，该你开口了'));
      for (final script in ['先报', '不超过', '说什么你判断']) {
        expect(text, isNot(contains(script)), reason: script);
      }
    });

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

    test('peaks outside inSet are ignored', () {
      final m = TrainingStateMachine(initial: TrainingState.review);
      final o2 = Orchestrator(bridge: bridge, machine: m, clock: () => now);
      o2.onPerception(peak(1));
      expect(bridge.sent, isEmpty);
    });
  });

  group('form error gate', () {
    test('error before the peak goes into this rep observation', () {
      o.onPerception(
        const FormErrorEvent(0, errorType: '塌腕', repIndex: 1, side: 'right'),
      );
      o.onPerception(peak(1));
      expect(bridge.sent.single.text, contains('本次：塌腕（右手）'));
    });

    test('error after the peak is carried into the next observation', () {
      o.onPerception(peak(1));
      o.onPerception(const FormErrorEvent(0, errorType: '没回到位', repIndex: 1));
      o.onPerception(peak(2));
      expect(bridge.sent.last.text, contains('上一次：没回到位'));
      expect(bridge.sent.last.text, isNot(contains('本次：')));
    });

    for (final s in TrainingState.values.where(
      (s) => s != TrainingState.inSet,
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

    test('disputed error needs high confidence', () {
      o.stats.dispute('塌腕');
      o.onPerception(
        const FormErrorEvent(0, errorType: '塌腕', repIndex: 1, confidence: 0.6),
      );
      expect(o.droppedFormErrors, 1);
      o.onPerception(
        const FormErrorEvent(0, errorType: '塌腕', repIndex: 2, confidence: 0.95),
      );
      expect(o.stats.errors['塌腕']!.reps, [2]);
    });
  });

  group('set end', () {
    test('endSet moves to setEnd and asks for a wrap-up line', () {
      o.onPerception(peak(12));
      bridge.sent.clear();
      o.endSet();
      expect(machine.state, TrainingState.setEnd);
      final s = bridge.sent.single;
      expect(s.respond, isTrue);
      expect(s.priority, ObservationPriority.high);
      expect(s.text, contains('完成12次'));
      expect(s.text, contains('接下来：进复盘页'));
      expect(s.text, contains('目标12次'));
      expect(s.text, isNot(contains('让他去看手机')));
    });

    test('endSet is ignored outside inSet', () {
      final m = TrainingStateMachine(initial: TrainingState.review);
      final o2 = Orchestrator(bridge: bridge, machine: m, clock: () => now);
      o2.endSet();
      expect(bridge.sent, isEmpty);
      expect(m.state, TrainingState.review);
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

  test('continuing after a forced review keeps what the set already has', () {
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
    // 复盘页点「继续训练」：从第 3 次接着做。
    o.startSet(targetReps: 12, continuing: true);
    o.repCount = 3;
    o.onPerception(
      RepPhaseEvent(0, phase: RepPhase.peak, repIndex: 4, concentricMs: 1500),
    );
    bridge.sent.clear();
    o.endSet();
    final text = bridge.sent.single.text;
    expect(text, contains('塌腕1次（第2次）'));
    expect(text, contains('第1次1.1、第2次1.2、第3次1.3、第4次1.5'));
  });

  test('a fresh set starts from nothing', () {
    o.onPerception(
      RepPhaseEvent(0, phase: RepPhase.peak, repIndex: 1, concentricMs: 1100),
    );
    o.startSet(targetReps: 12);
    expect(o.stats.timedReps, isEmpty);
  });

  test('his corrected count wins, and the rest of the set follows from it', () {
    for (var i = 1; i <= 8; i++) {
      o.onPerception(
        RepPhaseEvent(
          0,
          phase: RepPhase.peak,
          repIndex: i,
          concentricMs: 1000 + i * 10,
        ),
      );
    }
    o.onPerception(
      FormErrorEvent(0, errorType: '塌腕', repIndex: 8, side: 'right'),
    );
    o.correctCount(7);
    expect(o.repCount, 7);
    expect(o.stats.timedReps.map((e) => e.$1).last, 7);
    expect(o.stats.errors.containsKey('塌腕'), isFalse);
    bridge.sent.clear();
    o.endSet();
    final text = bridge.sent.single.text;
    expect(text, contains('完成7次'));
    expect(text, isNot(contains('第8次')));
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

  test(
    'while she is correcting him, the next plain reps do not cut her off',
    () {
      // 目标 12：第 10、11、12 下本来都要开口。第 10 下有错误，她正在讲，
      // 第 11 下的开口请求会把她切掉。
      final times = <DateTime>[now];
      final o2 = Orchestrator(
        bridge: bridge,
        machine: machine,
        clock: () => times.last,
      )..startSet(targetReps: 12);
      for (var i = 1; i <= 9; i++) {
        o2.onPerception(peak(i));
      }
      bridge.sent.clear();
      o2.onPerception(
        FormErrorEvent(0, errorType: '塌腕', repIndex: 10, side: 'right'),
      );
      o2.onPerception(peak(10));
      expect(bridge.sent.last.respond, isTrue, reason: '有错误，开口');
      times.add(now.add(const Duration(seconds: 2))); // 她还在讲
      o2.onPerception(peak(11));
      expect(bridge.sent.last.respond, isFalse, reason: '不打断她');
      times.add(now.add(const Duration(seconds: 6))); // 讲完了
      o2.onPerception(peak(12));
      expect(bridge.sent.last.respond, isTrue, reason: '最后一下照常');
    },
  );
}
