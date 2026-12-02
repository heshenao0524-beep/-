import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_lina/coach/coach_config.dart';
import 'package:flutter_lina/coach/coach_session.dart';
import 'package:flutter_lina/coach/orchestrator.dart';
import 'package:flutter_lina/coach/perception_event.dart';
import 'package:flutter_lina/coach/screen_awake.dart';
import 'package:flutter_lina/coach/sdk_perception_adapter.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/voice/realtime/realtime_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeBridge implements RealtimeBridge {
  final controller = StreamController<BridgeEvent>.broadcast();
  final observations = <String>[];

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
  }) => observations.add(text);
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

Map<String, dynamic> frame({required bool valid, String reason = ''}) => {
  'row': {'valid': valid, 'reason': reason, 'phase': 'PUSHING'},
  'completed_reps': 0,
};

void main() {
  group('适配器：关键点长期低置信', () {
    test('超过阈值发一次 poor，恢复清晰发解除；no_person 不算低置信', () {
      final adapter = SdkPerceptionAdapter(
        effortPhase: 'PUSHING',
        returnPhase: 'RETURNING',
        lowConfidenceAfterMs: 8000,
      );
      final poor = <ViewQualityEvent>[];
      // 前 7 秒低置信：不提示。
      for (var t = 0; t <= 7000; t += 1000) {
        poor.addAll(
          adapter
              .onFrame(frame(valid: false, reason: 'confidence_below_threshold'), t)
              .whereType<ViewQualityEvent>(),
        );
      }
      expect(poor, isEmpty);
      // 第 8 秒：提示一次。
      poor.addAll(
        adapter
            .onFrame(frame(valid: false, reason: 'confidence_below_threshold'), 8000)
            .whereType<ViewQualityEvent>(),
      );
      expect(poor.single.poor, isTrue);
      // 持续低置信不重复提示。
      expect(
        adapter
            .onFrame(frame(valid: false, reason: 'confidence_below_threshold'), 12000)
            .whereType<ViewQualityEvent>(),
        isEmpty,
      );
      // 恢复清晰：解除。
      final back = adapter
          .onFrame(frame(valid: true), 13000)
          .whereType<ViewQualityEvent>()
          .toList();
      expect(back.single.poor, isFalse);
    });

    test('人不在画面（no_person）走低置信以外的通道', () {
      final adapter = SdkPerceptionAdapter(
        effortPhase: 'PUSHING',
        returnPhase: 'RETURNING',
        lowConfidenceAfterMs: 8000,
      );
      final events = <PerceptionEvent>[];
      for (var t = 0; t <= 20000; t += 1000) {
        events.addAll(adapter.onFrame(frame(valid: false, reason: 'no_person'), t));
      }
      expect(events.whereType<ViewQualityEvent>(), isEmpty);
      expect(
        events.whereType<PersonEvent>().any((e) => !e.present),
        isTrue,
        reason: 'personLost 照旧',
      );
    });

    test('阈值走 CoachConfig', () {
      final adapter = SdkPerceptionAdapter.fromAction(
        const {
          'phase_labels': ['PUSHING', 'RETURNING'],
        },
        config: const CoachConfig(lowConfidenceAfter: Duration(seconds: 3)),
      )!;
      expect(adapter.lowConfidenceAfterMs, 3000);
      // 第一帧开始计时，3 秒后仍低置信才提示。
      adapter.onFrame(
        frame(valid: false, reason: 'confidence_below_threshold'),
        0,
      );
      final events = adapter.onFrame(
        frame(valid: false, reason: 'confidence_below_threshold'),
        3000,
      );
      expect(events.whereType<ViewQualityEvent>().single.poor, isTrue);
    });
  });

  group('CoachSession：低置信暂停纠错但保留会话', () {
    late FakeBridge bridge;
    late TrainingStateMachine machine;
    late CoachSession session;
    late Orchestrator orchestrator;
    late List<String> errors;

    setUp(() {
      bridge = FakeBridge();
      machine = TrainingStateMachine(initial: TrainingState.guiding);
      orchestrator = Orchestrator(bridge: bridge, machine: machine);
      errors = [];
      session = CoachSession(
        bridge: bridge,
        machine: machine,
        orchestrator: orchestrator,
        screenAwake: ScreenAwake(backend: NoWakelock()),
      );
      session.onErrorRecorded = (type, rep) => errors.add('$type@$rep');
      session.startSet(targetReps: 12);
    });

    tearDown(() async {
      await session.dispose();
      await bridge.controller.close();
    });

    test('poor 时提示调整机位，错误不记录，会话留在 guiding', () {
      session.onPerception(const ViewQualityEvent(1000, poor: true));
      expect(
        bridge.observations.any((t) => t.contains('调整机位')),
        isTrue,
      );
      session.onPerception(
        const FormErrorEvent(1100, errorType: '塌腕', repIndex: 1),
      );
      expect(errors, isEmpty, reason: '纠错暂停');
      expect(orchestrator.droppedFormErrors, 1);
      expect(machine.state, TrainingState.guiding, reason: '会话保留，不进强制暂停');
    });

    test('恢复清晰后纠错重新记录', () {
      session.onPerception(const ViewQualityEvent(1000, poor: true));
      session.onPerception(const ViewQualityEvent(5000, poor: false));
      session.onPerception(
        const FormErrorEvent(5100, errorType: '塌腕', repIndex: 2),
      );
      expect(errors, ['塌腕@2']);
    });
  });
}