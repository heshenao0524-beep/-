import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_lina/voice/omni/coach_chat_client.dart';
import 'package:flutter_lina/voice/omni/coach_voice.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fake_transport.dart';

Future<void> tick() => Future<void>.delayed(Duration.zero);

void main() {
  late FakeTransport wire;
  late OmniChatClient client;
  late List<String> calls;

  void updated({String voice = coachRealtimeVoice}) =>
      wire.emit('session.updated', {
        'session': {'model': coachRealtimeModel, 'voice': voice},
      });
  Future<void> created() async {
    await tick();
    wire.emit('session.created', {
      'session': {'model': coachRealtimeModel},
    });
  }

  void response(String id) => wire.emit('response.created', {
    'response': {'id': id},
  });
  void done(String id) => wire.emit('response.done', {
    'response': {'id': id, 'status': 'completed'},
  });
  void delta(String id, String text) =>
      wire.emit('response.text.delta', {'response_id': id, 'delta': text});
  void tool(String id, String call) =>
      wire.emit('response.function_call_arguments.done', {
        'response_id': id,
        'call_id': call,
        'name': 'schedule_reminder_call',
        'arguments': '{"call_at":"2026-12-11 19:00"}',
      });

  setUp(() {
    calls = [];
    wire = FakeTransport(autoReply: false);
    client = OmniChatClient(
      instructions: '你是 Lumi',
      tools: const [
        {
          'type': 'function',
          'name': 'schedule_reminder_call',
          'description': '预约提醒',
        },
      ],
      credentialFetch: stubCredential,
      transportFactory: ({required credential, required model}) async {
        expect(model, coachRealtimeModel);
        return wire;
      },
      onToolCall: (name, args) async {
        calls.add(name);
        return {'ok': true, 'call_at': args['call_at']};
      },
    );
    addTearDown(client.dispose);
  });

  test(
    'typed turns use raw user text and wait for the real tool result before finishing',
    () async {
      final answer = client.askText('今晚七点给我打个电话');
      await created();
      final config = wire.sentOf('session.update').single['session'] as Map;
      expect(config['audio']['output']['voice'], coachRealtimeVoice);
      expect(config['modalities'], ['text']);
      expect(config['turn_detection'], null);
      expect(config.containsKey('enable_thinking'), isFalse);
      updated();
      await tick();
      final item =
          wire.sentOf('conversation.item.create').single['item'] as Map;
      expect(item['role'], 'user');
      expect(item['content'][0]['text'], '今晚七点给我打个电话');
      expect(wire.sentOf('input_audio_buffer.append'), isEmpty);
      response('r1');
      delta('r1', '我帮你看一下。');
      tool('r1', 'c');
      tool('r1', 'c');
      await tick();
      expect(calls, ['schedule_reminder_call']);
      expect(wire.sentOf('response.create'), hasLength(1));
      final output =
          wire.sentOf('conversation.item.create').last['item'] as Map;
      expect(output['call_id'], 'c');
      expect(jsonDecode(output['output'])['ok'], true);
      done('r1');
      await tick();
      expect(wire.sentOf('response.create'), hasLength(2));
      response('r2');
      delta('r2', '今晚七点给你打。');
      done('r2');
      expect(await answer, '今晚七点给你打。');
    },
  );

  test(
    'push-to-talk commits once after release, then switches back to text on the same wire',
    () async {
      final audio = <int>[];
      final turn = client.startAudioTurn(speak: audio.addAll)
        ..addAudio(Uint8List(640));
      await created();
      updated();
      await tick();
      expect(
        (wire.sentOf('session.update').last['session'] as Map)['modalities'],
        ['text', 'audio'],
      );
      updated();
      await tick();
      expect(wire.sentOf('input_audio_buffer.append'), hasLength(1));
      expect(wire.sentOf('response.create'), isEmpty);
      final reply = turn.finish();
      await tick();
      expect(wire.sentOf('input_audio_buffer.commit'), hasLength(1));
      response('v');
      wire.emit('response.audio.delta', {'response_id': 'v', 'delta': 'AQI='});
      wire.emit('response.audio_transcript.delta', {
        'response_id': 'v',
        'delta': '好',
      });
      done('v');
      expect(await reply, '好');
      expect(audio, [1, 2]);
      final typed = client.askText('明白');
      await tick();
      expect(
        (wire.sentOf('session.update').last['session'] as Map)['modalities'],
        ['text'],
      );
      updated();
      await tick();
      response('t');
      delta('t', '收到');
      done('t');
      expect(await typed, '收到');
      expect(audio, [1, 2]);
    },
  );

  test('a different negotiated speaker fails closed', () async {
    final init = expectLater(client.warmUp(), throwsStateError);
    await created();
    updated(voice: 'different');
    await init;
    expect(client.isConnected, isFalse);
    expect(wire.sentOf('response.create'), isEmpty);
  });
}
