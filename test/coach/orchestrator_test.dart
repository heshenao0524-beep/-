import 'dart:typed_data';

import 'package:flutter_lina/coach/coach_config.dart';
import 'package:flutter_lina/coach/orchestrator.dart';
import 'package:flutter_lina/coach/perception_event.dart';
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
    test('every peak triggers a respond observation with the system count', () {
      for (var i = 1; i <= 3; i++) {
        o.onPerception(peak(i));
      }
      expect(bridge.sent, hasLength(3));
      expect(bridge.sent.every((s) => s.respond), isTrue);
      expect(bridge.sent[2].text, contains('第3/12次'));
      expect(bridge.sent[2].text, contains('先报“3”'));
      expect(o.repCount, 3);
    });

    test(
      'observation expires after the configured ttl and is length capped',
      () {
        o.onPerception(peak(1));
        final s = bridge.sent.single;
        expect(s.expiresAt, now.add(const Duration(milliseconds: 1500)));
        expect(s.maxTokens, 24);
      },
    );

    test('ttl and length follow the config', () {
      final o2 = Orchestrator(
        bridge: bridge,
        machine: machine,
        config: const CoachConfig(
          peakObservationTtl: Duration(milliseconds: 800),
          maxSetReplyChars: 8,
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
      expect(s.text, contains('让他去看手机上的复盘'));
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

  test('concentric time feeds fatigue', () {
    for (var i = 1; i <= 6; i++) {
      o.onPerception(
        RepPhaseEvent(
          0,
          phase: RepPhase.end,
          repIndex: i,
          concentricMs: i <= 3 ? 1800 : 2520,
        ),
      );
    }
    o.onPerception(peak(7));
    expect(bridge.sent.single.text, contains('非常慢'));
  });
}
