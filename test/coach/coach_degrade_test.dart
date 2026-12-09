import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_lina/coach/coach_link.dart';
import 'package:flutter_lina/coach/coach_prompts.dart';
import 'package:flutter_lina/coach/coach_runtime.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/voice/live/live_bridge.dart';
import 'package:flutter/services.dart' show MethodCall, MethodChannel;
import 'package:flutter_test/flutter_test.dart';

class FakeBridge implements LiveBridge {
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
  TestWidgetsFlutterBinding.ensureInitialized();
  const localTts = MethodChannel('flutter_tts');
  final calls = <MethodCall>[];
  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(localTts, (call) async {
          calls.add(call);
          return 1;
        });
  });
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(localTts, null),
  );

  test('做组掉线只显示状态：计数继续，掉线、报数和恢复均不调用系统语音', () async {
    final bridge = FakeBridge();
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
    ))!;
    rt.onSetStarted(12);
    expect(rt.voiceDegraded, isFalse);

    // 断线提示是屏幕状态，不是交给系统朗读的教练话术。
    bridge.controller.add(const Disconnected('closed'));
    await pump();
    await pump();
    expect(rt.voiceDegraded, isTrue);
    expect(link.value, CoachLink.reconnecting);
    expect(calls, isEmpty);
    expect(rt.degradedHint, '网络断开，计数照常');
    expect(rt.degradedHint!.length, lessThanOrEqualTo(12));

    // 没有 Live 音频也能正常计数。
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
    expect(calls, isEmpty);
    rt.machine.go(TrainingState.forcedPause);
    await pump();
    expect(calls, isEmpty);

    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(bridge.rollovers, 1);
    expect(rt.voiceDegraded, isFalse);
    expect(link.value, CoachLink.ready);
    await rt.dispose();
    expect(calls, isEmpty);
  });

  test('一开始就连不上：没有运行时，也不会有本地降级提示', () async {
    final bridge = FakeBridge()..failConnect = true;
    final link = ValueNotifier(CoachLink.idle);
    final rt = await CoachRuntime.start(
      action: _action,
      prompt: const TrainingPromptInput(),
      facts: _facts,
      link: link,
      bridgeOverride: bridge,
      mic: FakeMic(),
      tone: () {},
    );
    expect(rt, isNull);
    expect(link.value, CoachLink.unavailable);
    expect(calls, isEmpty);
  });
}
