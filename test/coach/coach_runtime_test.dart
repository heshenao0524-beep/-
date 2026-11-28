import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_lina/coach/coach_link.dart';
import 'package:flutter_lina/coach/coach_prompts.dart';
import 'package:flutter_lina/coach/coach_runtime.dart';
import 'package:flutter_lina/coach/rep_counter_offset.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/voice/realtime/audio_sink.dart';
import 'package:flutter_lina/voice/realtime/qwen_realtime_bridge.dart';
import 'package:flutter_lina/voice/realtime/realtime_bridge.dart';
import 'package:flutter_lina/voice/realtime/realtime_transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'dart:convert';

class Obs {
  Obs(this.text, this.respond, this.priority);
  final String text;
  final bool respond;
  final ObservationPriority priority;
}

class FakeBridge implements RealtimeBridge {
  final controller = StreamController<BridgeEvent>.broadcast();
  final observations = <Obs>[];
  String? prompt;
  int rollovers = 0;
  bool failRollover = false;
  bool failConnect = false;

  @override
  Stream<BridgeEvent> get events => controller.stream;

  @override
  Future<void> connect({
    required String systemPrompt,
    required List<ToolDef> tools,
  }) async {
    if (failConnect) throw StateError('no network');
    prompt = systemPrompt;
  }

  @override
  Future<void> rollover(String systemPrompt) async {
    rollovers++;
    if (failRollover) throw StateError('still down');
    prompt = systemPrompt;
  }

  @override
  void sendObservation(
    String text, {
    required bool respond,
    ObservationPriority priority = ObservationPriority.normal,
    int? maxOutputTokens,
    DateTime? expiresAt,
  }) => observations.add(Obs(text, respond, priority));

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
  Future<void> close() async => closed = true;
  bool closed = false;
}

class NoMic implements MicInput {
  bool disposed = false;
  bool failDispose = false;
  @override
  Future<Stream<Uint8List>?> start() async => null;
  @override
  Future<void> dispose() async {
    disposed = true;
    if (failDispose) throw StateError('mic');
  }
}

class _QuietTransport implements RealtimeTransport {
  final incoming = StreamController<String>();
  final sent = <Map<String, dynamic>>[];
  @override
  Stream<String> get messages => incoming.stream;
  @override
  void send(String json) => sent.add(jsonDecode(json) as Map<String, dynamic>);
  @override
  Future<void> close() async {}
}

class _CountingSink implements AudioSink {
  int written = 0;
  int flushed = 0;
  @override
  void write(Uint8List pcm16) => written++;
  @override
  Future<void> flush() async => flushed++;
}

const _action = {
  'features': {
    'phase_labels': ['PUSHING', 'RETURNING'],
  },
};

const _facts = OpeningFacts(
  exerciseName: '蝴蝶机夹胸',
  firstExerciseOfDay: true,
  targetReps: 12,
  totalSets: 3,
  partOfDay: '晚上',
);

Future<void> pump() => Future<void>.delayed(Duration.zero);

void main() {
  test(
    'start connects, marks ready and sends the opening observation',
    () async {
      final bridge = FakeBridge();
      final link = ValueNotifier(CoachLink.idle);
      final seen = <CoachLink>[];
      link.addListener(() => seen.add(link.value));

      final rt = await CoachRuntime.start(
        action: _action,
        prompt: const TrainingPromptInput(exerciseName: '蝴蝶机夹胸'),
        facts: _facts,
        link: link,
        bridgeOverride: bridge,
        mic: NoMic(),
      );

      expect(rt, isNotNull);
      expect(seen, [CoachLink.connecting, CoachLink.ready]);
      expect(rt!.machine.state, TrainingState.opening);
      expect(bridge.prompt, contains('蝴蝶机夹胸'));
      final obs = bridge.observations.single;
      expect(obs.respond, isTrue);
      expect(obs.text, contains('当天第一个动作：蝴蝶机夹胸'));
      expect(obs.text, contains('现在是晚上'));
      await rt.dispose();
    },
  );

  test(
    'an action with no phase labels disables the coach and says so',
    () async {
      final link = ValueNotifier(CoachLink.idle);
      final rt = await CoachRuntime.start(
        action: const {'x': 1},
        prompt: const TrainingPromptInput(),
        facts: _facts,
        link: link,
        bridgeOverride: FakeBridge(),
        mic: NoMic(),
      );
      expect(rt, isNull);
      expect(link.value, CoachLink.unavailable);
    },
  );

  test(
    'a failed connection leaves the coach unavailable, no exception',
    () async {
      final link = ValueNotifier(CoachLink.idle);
      final rt = await CoachRuntime.start(
        action: _action,
        prompt: const TrainingPromptInput(),
        facts: _facts,
        link: link,
        bridgeOverride: FakeBridge()..failConnect = true,
        mic: NoMic(),
      );
      expect(rt, isNull);
      expect(link.value, CoachLink.unavailable);
    },
  );

  test('a failed start releases what was already created', () async {
    final link = ValueNotifier(CoachLink.idle);
    final bridge = FakeBridge()..failConnect = true;
    final mic = NoMic();
    final rt = await CoachRuntime.start(
      action: _action,
      prompt: const TrainingPromptInput(),
      facts: _facts,
      link: link,
      bridgeOverride: bridge,
      mic: mic,
    );
    expect(rt, isNull);
    expect(bridge.closed, isTrue);
    expect(mic.disposed, isTrue);
  });

  test('dispose keeps cleaning up when one step throws', () async {
    final bridge = FakeBridge();
    final mic = NoMic()..failDispose = true;
    final rt = (await CoachRuntime.start(
      action: _action,
      prompt: const TrainingPromptInput(),
      facts: _facts,
      link: ValueNotifier(CoachLink.idle),
      bridgeOverride: bridge,
      mic: mic,
    ))!;
    await rt.dispose();
    expect(bridge.closed, isTrue);
  });

  test('a reconnect uses the prompt input updated mid-session', () async {
    final bridge = FakeBridge();
    final rt = (await CoachRuntime.start(
      action: _action,
      prompt: const TrainingPromptInput(exerciseName: '蝴蝶机夹胸'),
      facts: _facts,
      link: ValueNotifier(CoachLink.idle),
      bridgeOverride: bridge,
      mic: NoMic(),
      tone: () {},
    ))!;
    rt.prompt = const TrainingPromptInput(
      exerciseName: '侧平举',
      preferences: ['组中少说点'],
    );
    bridge.controller.add(const Disconnected('closed'));
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(bridge.rollovers, 1);
    expect(bridge.prompt, contains('侧平举'));
    expect(bridge.prompt, contains('组中少说点'));
    await rt.dispose();
  });

  test(
    'a drop rebuilds the session, plays the tone and tells him where he is',
    () async {
      final bridge = FakeBridge();
      final link = ValueNotifier(CoachLink.idle);
      var tones = 0;
      final rt = (await CoachRuntime.start(
        action: _action,
        prompt: const TrainingPromptInput(),
        facts: _facts,
        link: link,
        bridgeOverride: bridge,
        mic: NoMic(),
        tone: () => tones++,
      ))!;
      bridge.observations.clear();

      bridge.controller.add(const Disconnected('closed'));
      await Future<void>.delayed(const Duration(milliseconds: 1200));

      expect(tones, 1);
      expect(bridge.rollovers, 1);
      expect(link.value, CoachLink.ready);
      final obs = bridge.observations.single;
      expect(obs.text, contains('网络断了一下'));
      expect(obs.text, contains('不要补说'));
      expect(obs.text, contains('不用解释断线'));
      await rt.dispose();
    },
  );

  test(
    'after a reconnect during review the coach is not asked to speak',
    () async {
      final bridge = FakeBridge();
      final link = ValueNotifier(CoachLink.idle);
      final rt = (await CoachRuntime.start(
        action: _action,
        prompt: const TrainingPromptInput(),
        facts: _facts,
        link: link,
        bridgeOverride: bridge,
        mic: NoMic(),
        tone: () {},
      ))!;
      rt.machine
        ..go(TrainingState.ready)
        ..go(TrainingState.countdown)
        ..go(TrainingState.inSet)
        ..go(TrainingState.setEnd)
        ..go(TrainingState.review);
      bridge.observations.clear();

      bridge.controller.add(const Disconnected('closed'));
      await Future<void>.delayed(const Duration(milliseconds: 1200));

      expect(bridge.observations.single.respond, isFalse);
      await rt.dispose();
    },
  );

  test(
    'a corrected count: the screen and the coach keep saying the same number',
    () async {
      final bridge = FakeBridge();
      final rt = (await CoachRuntime.start(
        action: _action,
        prompt: const TrainingPromptInput(exerciseName: '推胸'),
        facts: _facts,
        link: ValueNotifier(CoachLink.idle),
        bridgeOverride: bridge,
        mic: NoMic(),
      ))!;
      rt.onSetStarted(12);
      bridge.observations.clear();

      // 屏幕数的是 SDK 确认的次数（completed_reps）；教练数顶点。
      final screen = RepCounterOffset();
      Map<String, dynamic> frame(String phase, int completed) => {
        'row': {'valid': true, 'phase': phase},
        'completed_reps': completed,
        'events': <Map<String, dynamic>>[],
      };
      var completed = 0;
      int lastSpoken() {
        final text = bridge.observations.last.text;
        return int.parse(RegExp(r'第(\d+)/12次').firstMatch(text)!.group(1)!);
      }

      void toPeak() {
        rt.onFrame(frame('PUSHING', completed));
        rt.onFrame(frame('RETURNING', completed));
      }

      void confirm() {
        completed++;
        rt.onFrame(frame('RETURNING', completed));
        screen.onSdkReps(completed);
      }

      for (var i = 0; i < 3; i++) {
        toPeak();
        confirm();
      }
      toPeak(); // 第 4 次到顶点，还没确认
      expect(lastSpoken(), 4);

      // 他说“只做了 2 次”：屏幕和教练一起改。
      screen.correctTo(2);
      rt.correctRepCount(2);
      expect(rt.session.orchestrator.repCount, 2);

      confirm(); // 第 4 次确认，屏幕数到 3
      expect(screen.shown, 3);
      toPeak();
      expect(lastSpoken(), screen.shown + 1, reason: '教练报的是屏幕的下一个数');
      confirm();
      expect(screen.shown, 4);
      toPeak();
      expect(lastSpoken(), 5);
      await rt.dispose();
    },
  );

  test('link labels shown on the page match the states', () {
    expect(CoachLink.connecting.label, 'Lina 连接中…');
    expect(CoachLink.ready.label, 'Lina 在线');
    expect(CoachLink.unavailable.label, contains('计数和纠错照常'));
  });

  group('several exercises in one session', () {
    test(
      'switching to an exercise with other phase names keeps counting',
      () async {
        final bridge = FakeBridge();
        final rt = (await CoachRuntime.start(
          action: _action,
          prompt: const TrainingPromptInput(exerciseName: '推胸'),
          facts: _facts,
          link: ValueNotifier(CoachLink.idle),
          bridgeOverride: bridge,
          mic: NoMic(),
        ))!;
        // 换到侧平举：相位是 RAISING / LOWERING。
        expect(
          rt.switchAction({
            'features': {
              'phase_labels': ['RAISING', 'LOWERING'],
            },
          }),
          isTrue,
        );
        rt.session.machine.go(TrainingState.ready);
        rt.onSetStarted(12);
        rt.onFrame({
          'row': {'valid': true, 'phase': 'RAISING'},
          'completed_reps': 0,
          'events': <Object>[],
        });
        rt.onFrame({
          'row': {'valid': true, 'phase': 'LOWERING'},
          'completed_reps': 0,
          'events': <Object>[],
        });
        expect(bridge.observations.last.text, contains('第1/12次'));
        await rt.dispose();
      },
    );

    test(
      'an exercise it cannot read is refused, the old one is kept',
      () async {
        final rt = (await CoachRuntime.start(
          action: _action,
          prompt: const TrainingPromptInput(),
          facts: _facts,
          link: ValueNotifier(CoachLink.idle),
          bridgeOverride: FakeBridge(),
          mic: NoMic(),
        ))!;
        final before = rt.adapter;
        expect(rt.switchAction({'x': 1}), isFalse);
        expect(identical(rt.adapter, before), isTrue);
        await rt.dispose();
      },
    );
  });

  group('a failed switch suspends perception', () {
    Future<CoachRuntime> start(FakeBridge bridge) async =>
        (await CoachRuntime.start(
          action: _action,
          prompt: const TrainingPromptInput(),
          facts: _facts,
          link: ValueNotifier(CoachLink.idle),
          bridgeOverride: bridge,
          mic: NoMic(),
        ))!;

    test('frames are ignored until a later switch succeeds', () async {
      final bridge = FakeBridge();
      final rt = await start(bridge);
      rt.session.machine.go(TrainingState.ready);
      rt.onSetStarted(12);
      expect(rt.switchAction({'x': 1}), isFalse);
      rt.suspendPerception();
      expect(rt.perceptionSuspended, isTrue);
      final before = bridge.observations.length;
      for (final p in ['RAISING', 'LOWERING']) {
        rt.onFrame({
          'row': {'valid': true, 'phase': p},
          'completed_reps': 0,
          'events': <Object>[],
        });
      }
      rt.onWristAlert(repId: 1, left: true);
      expect(bridge.observations.length, before);
      expect(
        rt.switchAction({
          'features': {
            'phase_labels': ['RAISING', 'LOWERING'],
          },
        }),
        isTrue,
      );
      expect(rt.perceptionSuspended, isFalse);
      rt.onSetStarted(12);
      for (final p in ['RAISING', 'LOWERING']) {
        rt.onFrame({
          'row': {'valid': true, 'phase': p},
          'completed_reps': 0,
          'events': <Object>[],
        });
      }
      expect(bridge.observations.last.text, contains('第1/12次'));
      await rt.dispose();
    });
  });

  group('corrections reach the coach through the runtime', () {
    Future<(CoachRuntime, FakeBridge)> started() async {
      final bridge = FakeBridge();
      final rt = await CoachRuntime.start(
        action: _action,
        prompt: const TrainingPromptInput(exerciseName: '蝴蝶机夹胸'),
        facts: _facts,
        link: ValueNotifier(CoachLink.idle),
        bridgeOverride: bridge,
        mic: NoMic(),
      );
      rt!.session.machine.go(TrainingState.ready);
      rt.onSetStarted(12);
      return (rt, bridge);
    }

    Map<String, dynamic> frame(
      String phase, {
      List<Map<String, dynamic>> errors = const [],
    }) => {
      'row': {'valid': true, 'phase': phase},
      'completed_reps': 0,
      'events': <Object>[],
      'errors': errors,
    };

    test('a wrist alert is told to the coach at the next count', () async {
      final (rt, bridge) = await started();
      rt.onFrame(frame('PUSHING'));
      rt.onWristAlert(repId: 1, right: true);
      rt.onFrame(frame('RETURNING'));
      final text = bridge.observations.last.text;
      expect(text, contains('塌腕'));
      expect(text, contains('右手'));
      await rt.dispose();
    });

    test(
      'a per-frame SDK error is told to the coach at the next count',
      () async {
        final (rt, bridge) = await started();
        rt.onFrame(
          frame(
            'PUSHING',
            errors: [
              {
                'code': 'shoulder_shrug',
                'repId': 1,
                'side': null,
                'message': '请放松肩膀',
                'eventId': '1:shoulder_shrug',
              },
            ],
          ),
        );
        rt.onFrame(frame('RETURNING'));
        expect(bridge.observations.last.text, contains('耸肩'));
        await rt.dispose();
      },
    );

    test('a wrist alert with both wrists fine says nothing', () async {
      final (rt, bridge) = await started();
      rt.onFrame(frame('PUSHING'));
      rt.onWristAlert(repId: 1, left: false, right: false);
      rt.onFrame(frame('RETURNING'));
      expect(bridge.observations.last.text, isNot(contains('塌腕')));
      await rt.dispose();
    });

    test(
      'coach mute reaches the real bridge: silent, and he can unmute',
      () async {
        final transport = _QuietTransport();
        final sink = _CountingSink();
        final rt = (await CoachRuntime.start(
          action: _action,
          prompt: const TrainingPromptInput(exerciseName: '蝴蝶机夹胸'),
          facts: _facts,
          link: ValueNotifier(CoachLink.idle),
          bridgeOverride: QwenRealtimeBridge(
            transportFactory: () async => transport,
            audioSink: sink,
          ),
          mic: NoMic(),
        ))!;
        String delta() => base64Encode(Uint8List.fromList([1, 2, 3, 4]));

        // 开口前就按了静音：开场白不出声。
        rt.setCoachMuted(true);
        transport.incoming.add(
          jsonEncode({'type': 'response.audio.delta', 'delta': delta()}),
        );
        await pump();
        expect(sink.written, 0);

        rt.setCoachMuted(false);
        transport.incoming.add(
          jsonEncode({'type': 'response.audio.delta', 'delta': delta()}),
        );
        await pump();
        expect(sink.written, 1);
        await rt.dispose();
      },
    );

    test('errors are dropped outside a set, not told to the coach', () async {
      final (rt, bridge) = await started();
      rt.onSetStopped();
      final before = bridge.observations.length;
      rt.onWristAlert(repId: 1, right: true);
      expect(bridge.observations.length, before);
      expect(rt.session.orchestrator.droppedFormErrors, 1);
      await rt.dispose();
    });
  });
}
