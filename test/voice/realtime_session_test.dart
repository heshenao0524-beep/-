import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_lina/voice/realtime/realtime_session.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_transport.dart';

RealtimeSession sessionOf(FakeTransport t) =>
    RealtimeSession(transport: t, logArea: 'test');

Uint8List audio(int n) => Uint8List(n);

void main() {
  group('事件解析', () {
    RealtimeEvent parse(Map<String, Object?> fields) =>
        parseRealtimeEvent(jsonEncode(fields));

    test('每种服务端事件解析成对应的类型化事件', () {
      expect(parse({'type': 'input_audio_buffer.speech_started'}), isA<SpeechStarted>());
      expect(
        parse({'type': 'input_audio_buffer.speech_stopped', 'reason': 'turn_invalid'}),
        isA<SpeechStopped>().having((e) => e.reason, 'reason', 'turn_invalid'),
      );
      expect(
        parse({'type': 'conversation.item.input_audio_transcription.completed', 'transcript': ' 今天练什么 '}),
        isA<UserHeard>().having((e) => e.text, 'text', '今天练什么'),
      );
      expect(
        parse({'type': 'conversation.item.ambient_audio_transcription.delta', 'text': '嗯'}),
        isA<AmbientTranscript>().having((e) => e.text, 'text', '嗯'),
      );
      expect(
        parse({'type': 'response.created', 'response': {'id': 'r9'}}),
        isA<ResponseCreated>().having((e) => e.responseId, 'id', 'r9'),
      );
      expect(
        parse({'type': 'response.audio_transcript.delta', 'response_id': 'r9', 'delta': '你好'}),
        isA<CoachTextDelta>().having((e) => e.text, 'text', '你好'),
      );
      expect(
        parse({'type': 'response.audio_transcript.done', 'response_id': 'r9', 'transcript': '你好。'}),
        isA<CoachTextDone>().having((e) => e.text, 'text', '你好。'),
      );
      expect(
        parse({'type': 'response.audio.delta', 'response_id': 'r9', 'delta': base64Encode([1, 2, 3])}),
        isA<CoachAudioDelta>().having((e) => e.pcm, 'pcm', [1, 2, 3]),
      );
      expect(
        parse({
          'type': 'response.output_item.done',
          'response_id': 'r9',
          'item': {
            'type': 'function_call',
            'call_id': 'call_1',
            'name': 'start_set',
            'arguments': '{"reps":12}',
          },
        }),
        isA<FunctionCallRequested>()
            .having((e) => e.callId, 'callId', 'call_1')
            .having((e) => e.name, 'name', 'start_set')
            .having((e) => e.arguments, 'args', {'reps': 12}),
      );
      expect(
        parse({'type': 'response.done', 'response': {'id': 'r9', 'status': 'cancelled'}}),
        isA<ResponseFinished>()
            .having((e) => e.responseId, 'id', 'r9')
            .having((e) => e.status, 'status', 'cancelled'),
      );
      expect(
        parse({
          'type': 'error',
          'error': {'type': 'invalid_request_error', 'code': 'response_in_progress', 'message': 'Cannot create response while another response is in progress.'},
        }),
        isA<ServerError>()
            .having((e) => e.type, 'type', 'invalid_request_error')
            .having((e) => e.code, 'code', 'response_in_progress')
            .having((e) => e.message, 'message', contains('Cannot create')),
      );
    });

    test('未知类型和坏 JSON 不抛异常，归为 unknown', () {
      expect(parse({'type': 'rate_limits.updated'}), isA<UnknownEvent>());
      expect(parseRealtimeEvent('not json'), isA<UnknownEvent>());
      expect(
        parse({'type': 'response.output_item.done', 'item': {'type': 'message'}}),
        isA<UnknownEvent>(),
      );
    });
  });

  group('建会话', () {
    test('session.update：音频+文字、中文转写、指令、工具、轮次模式；等到 session.updated', () async {
      final t = FakeTransport(autoReply: false);
      final s = sessionOf(t);
      var ready = false;
      final configuring = s
          .configure(
            instructions: '你是教练',
            tools: [
              {
                'type': 'function',
                'function': {'name': 'start_set', 'description': 'd', 'parameters': {'type': 'object'}},
              },
            ],
            turnDetection: const {'type': 'smart_turn_v2'},
            voice: 'longanqian_v3.1',
          )
          .then((_) => ready = true);
      await Future<void>.delayed(Duration.zero);
      expect(ready, isFalse, reason: '还没收到 session.updated');
      t.emit('session.updated', {'session': {}});
      await configuring;
      expect(ready, isTrue);

      final msg = t.sentOf('session.update').single;
      final session = msg['session'] as Map;
      expect(session['modalities'], ['audio', 'text']);
      expect(session['input_audio_format'], 'pcm');
      expect(session['output_audio_format'], 'pcm');
      expect(session['instructions'], '你是教练');
      expect(session['input_audio_transcription'], {'language': 'zh'});
      expect(session['turn_detection'], {'type': 'smart_turn_v2'});
      expect(session['voice'], 'longanqian_v3.1');
      expect(session['tools'], [
        {
          'type': 'function',
          'function': {'name': 'start_set', 'description': 'd', 'parameters': {'type': 'object'}},
        },
      ]);
      await s.close();
    });

    test('不指定音色时不带 voice；按住说话用 turn_detection = null', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p', turnDetection: null);
      final raw = jsonEncode(t.sentOf('session.update').single);
      expect(raw, contains('"turn_detection":null'));
      expect(raw, isNot(contains('"voice"')));
      await s.close();
    });

    test('建会话时服务端报错：configure 抛错', () async {
      final t = FakeTransport()
        ..sessionError = {
          'type': 'invalid_request_error',
          'code': 'invalid_voice',
          'message': 'voice not found',
        };
      final s = sessionOf(t);
      await expectLater(
        s.configure(instructions: 'p', turnDetection: null, voice: 'nope'),
        throwsA(isA<StateError>()),
      );
      await s.close();
    });
  });

  group('上行', () {
    test('音频按 40ms（1280 字节）切片上传，零头留在缓冲里', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p', turnDetection: null);
      s.appendAudio(audio(3000)); // 2 帧整 + 440 零头
      s.appendAudio(audio(1000)); // 零头凑成 1440：再 1 帧 + 160
      var appends = t.sentOf('input_audio_buffer.append');
      expect(appends.map((m) => base64Decode(m['audio'] as String).length), [1280, 1280, 1280]);
      s.flushAudio();
      appends = t.sentOf('input_audio_buffer.append');
      expect(base64Decode(appends.last['audio'] as String).length, 160);
      await s.close();
    });

    test('commit：先补发零头，再发 input_audio_buffer.commit', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p', turnDetection: null);
      s.appendAudio(audio(100));
      s.commitAudio();
      final types = t.sent.skip(1).map((m) => m['type']).toList();
      expect(types, ['input_audio_buffer.append', 'input_audio_buffer.commit']);
      await s.close();
    });

    test('触发与取消', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p', turnDetection: null);
      s.responseCreate(maxOutputTokens: 40);
      s.responseCreate();
      s.responseCancel();
      expect(t.sentOf('response.create').map((m) => m['response']), [
        {'max_output_tokens': 40},
        null,
      ]);
      expect(t.sentOf('response.cancel'), hasLength(1));
      await s.close();
    });

    test('文字条目与工具结果', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p', turnDetection: null);
      s.createItem(role: 'user', text: '今天练什么');
      s.createItem(role: 'system', text: '用户打断了你');
      s.createItem(role: 'assistant', text: '我们练深蹲');
      s.createItem(type: 'function_call_output', callId: 'call_1', output: {'ok': true});
      final items = t.sentOf('conversation.item.create').map((m) => m['item']).toList();
      expect(items, [
        {
          'type': 'message',
          'role': 'user',
          'content': [
            {'type': 'input_text', 'text': '今天练什么'},
          ],
        },
        {
          'type': 'message',
          'role': 'system',
          'content': [
            {'type': 'input_text', 'text': '用户打断了你'},
          ],
        },
        {
          'type': 'message',
          'role': 'assistant',
          'content': [
            {'type': 'output_text', 'text': '我们练深蹲'},
          ],
        },
        {'type': 'function_call_output', 'call_id': 'call_1', 'output': '{"ok":true}'},
      ]);
      await s.close();
    });
  });

  group('对话历史', () {
    test('记下用户转写、教练回复和写入的文字条目；回放时按顺序重发', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p', turnDetection: null);
      t.emit('conversation.item.input_audio_transcription.completed', {'transcript': '练背'});
      s.recordAssistant('好，练背。');
      s.createItem(role: 'user', text: '仅当前页面的带教', remember: false);
      s.createItem(role: 'user', text: '第 3 次');
      expect(s.history.map((i) => [i['role'], (i['content'] as List).first['text']]), [
        ['user', '练背'],
        ['assistant', '好，练背。'],
        ['user', '第 3 次'],
      ]);
      t.sent.clear();
      s.replay();
      expect(t.sentOf('conversation.item.create').map((m) => m['item']), s.history);
      await s.close();
    });

    test('最多留 20 条（约 10 轮）', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p', turnDetection: null);
      for (var i = 0; i < 25; i++) {
        s.createItem(role: 'user', text: '$i');
      }
      expect(s.history, hasLength(20));
      expect((s.history.first['content'] as List).first['text'], '5');
      await s.close();
    });
  });

  group('指令热更新与断开', () {
    test('updateInstructions 等到 session.updated 才返回', () async {
      final t = FakeTransport(autoReply: false);
      final s = sessionOf(t);
      final configuring = s.configure(instructions: 'p', turnDetection: null);
      await Future<void>.delayed(Duration.zero);
      t.emit('session.updated', {'session': {}});
      await configuring;
      var done = false;
      final updating = s.updateInstructions('新指令').then((_) => done = true);
      await Future<void>.delayed(Duration.zero);
      expect(done, isFalse);
      t.emit('session.updated', {'session': {}});
      await updating;
      expect(t.sentOf('session.update').last['session'], {'instructions': '新指令'});
      await s.close();
    });

    test('服务端拒绝热更新时抛错', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p', turnDetection: null);
      t.sessionError = {'type': 'invalid_request_error', 'message': 'not allowed'};
      await expectLater(s.updateInstructions('新指令'), throwsA(isA<StateError>()));
      await s.close();
    });

    test('回复生成中的报错不算热更新被拒', () async {
      final t = FakeTransport(autoReply: false);
      final s = sessionOf(t);
      final configuring = s.configure(instructions: 'p', turnDetection: null);
      await Future<void>.delayed(Duration.zero);
      t.emit('session.updated', {'session': {}});
      await configuring;
      t.emit('response.created', {'response': {'id': 'r1'}});
      final updating = s.updateInstructions('新指令');
      await Future<void>.delayed(Duration.zero);
      t.emit('error', {
        'error': {'type': 'invalid_request_error', 'message': 'response in progress'},
      });
      await Future<void>.delayed(Duration.zero);
      t.emit('session.updated', {'session': {}});
      await updating;
      await s.close();
    });

    test('连接断开：closed 完成；自己 close 不触发', () async {
      final dropped = FakeTransport();
      final a = sessionOf(dropped);
      var closed = false;
      a.closed.then((_) => closed = true);
      dropped.drop();
      await Future<void>.delayed(Duration.zero);
      expect(closed, isTrue);

      final kept = FakeTransport();
      final b = sessionOf(kept);
      var bClosed = false;
      b.closed.then((_) => bClosed = true);
      await b.close();
      await Future<void>.delayed(Duration.zero);
      expect(bClosed, isFalse);
      expect(kept.closed, isTrue);
    });
  });
}