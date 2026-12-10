import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_lina/coach/motion_observation.dart';
import 'package:flutter_lina/models/qwen_live_credential.dart';
import 'package:flutter_lina/voice/live/live_bridge.dart';
import 'package:flutter_lina/voice/omni/omni_socket.dart';
import 'package:flutter_lina/voice/omni/omni_coach_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_transport.dart';
import 'qwen_live_bridge_test.dart' show FakeSink;

Future<void> tick() => Future<void>.delayed(Duration.zero);

Future<({OmniCoachBridge coach, FakeTransport wire, FakeSink sink})>
open() async {
  final wire = FakeTransport(autoReply: false), sink = FakeSink();
  final coach = OmniCoachBridge(
    audioSink: sink,
    credentialFetch: stubCredential,
    transportFactory: ({required credential, required model}) async {
      expect(model, coachRealtimeModel);
      return wire;
    },
  );
  final connect = coach.connect(systemPrompt: '训练', tools: const []);
  await tick();
  wire.emit('session.created', {
    'session': {'model': coachRealtimeModel, 'voice': coachRealtimeVoice},
  });
  final session = wire.sentOf('session.update').single['session'] as Map;
  expect(session['audio']['output']['voice'], 'Tina');
  expect(session['turn_detection']['type'], 'semantic_vad');
  expect(session.keys, isNot(contains('enable_thinking')));
  wire.emit('session.updated', {
    'session': {'model': coachRealtimeModel, 'voice': coachRealtimeVoice},
  });
  await connect;
  addTearDown(coach.close);
  return (coach: coach, wire: wire, sink: sink);
}

void main() {
  test(
    'the next spoken answer retains the ready-page tool context across turns',
    () async {
      final (:coach, :wire, :sink) = await open();
      coach.listenForReadyAnswer();
      final item =
          wire.sentOf('conversation.item.create').single['item'] as Map;
      expect(item['role'], 'system');
      expect(item['content'][0]['text'], contains('confirm_ready'));
      expect(wire.sentOf('response.create'), isEmpty);
      coach.setListenMode(ListenMode.countdown);
      final end = wire.sentOf('conversation.item.create').last['item'] as Map;
      expect(end['content'][0]['text'], contains('准备确认已经结束'));
      expect(sink.written, 0);
    },
  );

  test(
    'training dials the exact Realtime URL using a same-host temporary token',
    () async {
      Uri? url;
      const c = QwenLiveCredential(
        token: 'st-test',
        websocketUrl: 'wss://maas.qianwenaiapi.com/api-ws/v1/live',
      );
      await expectLater(
        openCoachOmniSocket(
          credential: c,
          model: coachRealtimeModel,
          dial: (u, auth) async {
            url = u;
            expect(auth, 'Bearer st-test');
            throw StateError('stub');
          },
        ),
        throwsStateError,
      );
      expect(
        url.toString(),
        'wss://maas.qianwenaiapi.com/api-ws/v1/realtime?model=qwen3.8-omni-flash-realtime',
      );
      expect(
        () => openCoachOmniSocket(
          credential: const QwenLiveCredential(
            token: 'st-test',
            websocketUrl: 'wss://another.example/api-ws/v1/realtime',
          ),
          model: coachRealtimeModel,
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'a quiet model decision completes while fresh motion continues on the same socket',
    () async {
      final (:coach, :wire, :sink) = await open();
      final events = <BridgeEvent>[];
      final sub = coach.events.listen(events.add);
      addTearDown(sub.cancel);
      coach.pushMicAudio(Uint8List(640));
      coach.appendMotion('左手先动', change: '左手先动');
      wire.emit('response.created', {
        'response': {'id': 'first'},
      });
      coach.appendMotion('右手跟上', change: '右手跟上');
      coach.appendMotion('双侧同步', change: '双侧同步');
      expect(wire.sentOf('response.create'), hasLength(1));
      final tool = {
        'response_id': 'first',
        'name': 'keep_watching',
        'call_id': 'quiet',
        'arguments': '{}',
      };
      wire.emit('response.function_call_arguments.done', tool);
      wire.emit('response.function_call_arguments.done', tool);
      wire.emit('response.done', {
        'response': {'id': 'first', 'status': 'completed'},
      });
      final items = wire
          .sentOf('conversation.item.create')
          .map((m) => m['item'] as Map)
          .toList();
      expect(items.where((i) => i['role'] == 'system'), hasLength(3));
      expect(
        items.where((i) => i['type'] == 'function_call_output'),
        hasLength(1),
      );
      expect(items.where((i) => i['role'] == 'user'), isEmpty);
      expect(wire.sentOf('input_audio_buffer.append'), hasLength(1));
      expect(
        (wire.sentOf('response.create').last['response']
            as Map)['instructions'],
        contains('双侧同步'),
      );
      expect(sink.written, 0);
      await tick();
      expect(events.whereType<CoachAudioStart>(), isEmpty);
    },
  );

  test(
    'SDK observations stop at rest, including queued playback after response.done',
    () async {
      final (:coach, :wire, :sink) = await open();
      coach.appendMotion('动作', change: '动作');
      wire.emit('response.created', {
        'response': {'id': 'a'},
      });
      wire.emit('response.audio.delta', {
        'response_id': 'a',
        'delta': base64Encode(signalPcm(4800)),
      });
      wire.emit('response.done', {
        'response': {'id': 'a', 'status': 'completed'},
      });
      final prior = sink.flushed;
      coach.setListenMode(ListenMode.muted);
      expect(sink.flushed, greaterThan(prior));
      final sent = wire.sent.length;
      coach.appendMotion('过时动作', change: '过时动作');
      coach.pushMicAudio(Uint8List(640));
      expect(wire.sent.length, sent);
      coach.sendObservation(
        '休息剩十秒',
        respond: true,
        priority: ObservationPriority.high,
      );
      expect(
        (wire.sentOf('response.create').last['response']
            as Map)['instructions'],
        '休息剩十秒',
      );
    },
  );

  test(
    'a model evaluation of sensor data cannot operate a workout control',
    () async {
      final (:coach, :wire, :sink) = await open();
      final seen = <BridgeEvent>[];
      final sub = coach.events.listen(seen.add);
      addTearDown(sub.cancel);
      coach.appendMotion('检测变化', change: '暂停过的动作已回位');
      wire.emit('response.created', {
        'response': {'id': 'r'},
      });
      wire.emit('response.function_call_arguments.done', {
        'response_id': 'r',
        'call_id': 'x',
        'name': 'pause',
        'arguments': '{}',
      });
      await tick();
      expect(seen.whereType<ToolCallEvent>(), isEmpty);
      expect(sink.written, 0);
      expect(
        (wire.sentOf('conversation.item.create').last['item'] as Map)['output'],
        jsonEncode({'ok': false}),
      );
    },
  );

  test(
    'side motion is observable at onset, a formal verdict bypasses the sampling interval',
    () {
      final motion = MotionObservation();
      ({String progress, String? result})? at(
        int ms,
        String phase,
        double left,
        double right, [
        List<String> verdicts = const [],
      ]) => motion.sample(
        row: {'valid': true, 'q_left': left, 'q_right': right},
        exercise: '推胸',
        set: 1,
        completed: 0,
        nowMs: ms,
        phase: phase,
        verdicts: verdicts,
      );
      expect(at(0, '尚未确定相位', 4, 4)!.result, isNull);
      expect(at(150, '发力', 4.2, 4)!.result, contains('右侧暂时没动'));
      expect(at(200, '发力', 4.3, 4), isNull);
      expect(at(205, '发力', 4.3, 4, ['双手不同步'])!.result, contains('双手不同步'));
      motion.reset();
      expect(at(250, '发力', 4.5, 4.5)!.result, isNot(contains('双手不同步')));
    },
  );
}
