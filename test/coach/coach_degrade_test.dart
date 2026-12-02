import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_lina/coach/coach_link.dart';
import 'package:flutter_lina/coach/coach_prompts.dart';
import 'package:flutter_lina/coach/coach_runtime.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/voice/realtime/realtime_bridge.dart';
import 'package:flutter_lina/voice/training_speech.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeBridge implements RealtimeBridge {
  final controller = StreamController<BridgeEvent>.broadcast();
  int rollovers = 0;
  bool failConnect = false;

  @override
  Stream<BridgeEvent> get events => controller.stream;
  @override
  Future<void> connect({
    required String systemPrompt,
    required List<ToolDef> tools,
  }) async {
    if (failConnect) throw StateError('no network');
  }
  @override
  Future<void> rollover(String systemPrompt) async => rollovers++;
  @override
  void sendObservation(
    String text, {
    required bool respond,
    bool fromPage = false,
    ObservationPriority priority = ObservationPriority.normal,
    int? maxOutputTokens,
    DateTime? expiresAt,
    void Function(String responseId)? onPlaybackStart,
  }) {}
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
  void pushMicAudio(Uint8List pcm16) {}
  @override
  Future<void> close() async {}
}

class FakeMic implements MicInput {
  @override
  Future<Stream<Uint8List>?> start() async =>
      StreamController<Uint8List>().stream;
  @override
  Future<void> dispose() async {}
}

class FakeEngine implements TrainingSpeechEngine {
  final spoken = <String>[];
  int stops = 0;

  @override
  Future<void> initialize() async {}
  @override
  Future<void> speak(String text) async => spoken.add(text);
  @override
  Future<void> stop() async => stops++;
}

const _action = {
  'phase_labels': ['PUSHING', 'RETURNING'],
};

const _facts = OpeningFacts(
  exerciseName: '推胸',
  firstExerciseOfDay: true,
  targetReps: 12,
  totalSets: 3,
);

Future<void> pump() => Future<void>.delayed(Duration.zero);

void main() {
  test('断网降级：本地短提示顶上，报数继续，重连后交回语音桥', () async {
    final bridge = FakeBridge();
    final engine = FakeEngine();
    final link = ValueNotifier(CoachLink.idle);
    final rt = (await CoachRuntime.start(
      action: _action,
      prompt: const TrainingPromptInput(currentAction: '推胸'),
      facts: _facts,
      link: link,
      bridgeOverride: bridge,
      mic: FakeMic(),
      tone: () {},
      machine: TrainingStateMachine(initial: TrainingState.guiding),
      localSpeech: TrainingSpeech(engine: engine, cooldown: Duration.zero),
    ))!;
    rt.onSetStarted(12);
    expect(rt.voiceDegraded, isFalse);

    // 掉线：进入降级，本地 TTS 说一句短提示（≤12 字）。
    bridge.controller.add(const Disconnected('closed'));
    await pump();
    await pump();
    expect(rt.voiceDegraded, isTrue);
    expect(link.value, CoachLink.reconnecting);
    expect(engine.spoken, contains('网络断了，继续练'));
    expect(rt.degradedHint, '网络断开，计数照常');
    expect(rt.degradedHint!.length, lessThanOrEqualTo(12));

    // 降级期间端侧计数照常，报数用本地短提示。
    rt.onFrame({
      'row': {'valid': true, 'phase': 'PUSHING'},
      'completed_reps': 0,
    });
    rt.onFrame({
      'row': {'valid': true, 'phase': 'RETURNING'},
      'completed_reps': 0,
    });
    await pump();
    await pump();
    expect(rt.session.orchestrator.repCount, 1);
    expect(engine.spoken, contains('第1个'));

    // 自动重连成功：退出降级，本地提示停止。
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(bridge.rollovers, 1);
    expect(rt.voiceDegraded, isFalse);
    expect(link.value, CoachLink.ready);
    expect(engine.stops, greaterThan(0));
    await rt.dispose();
  });

  test('一开始就连不上：没有运行时，也不会有本地降级提示', () async {
    final bridge = FakeBridge()..failConnect = true;
    final engine = FakeEngine();
    final link = ValueNotifier(CoachLink.idle);
    final rt = await CoachRuntime.start(
      action: _action,
      prompt: const TrainingPromptInput(),
      facts: _facts,
      link: link,
      bridgeOverride: bridge,
      mic: FakeMic(),
      tone: () {},
      localSpeech: TrainingSpeech(engine: engine, cooldown: Duration.zero),
    );
    expect(rt, isNull);
    expect(link.value, CoachLink.unavailable);
    expect(engine.spoken, isEmpty);
  });
}