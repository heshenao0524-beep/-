import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_lina/voice/live/live_endpoint.dart';
import 'package:flutter_lina/voice/live/live_session.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_transport.dart';

LiveSession sessionOf(FakeTransport t) =>
    LiveSession(transport: t, logArea: 'test');

Uint8List audio(int n) => Uint8List(n);

void main() {
  group('Live 事件解析', () {
    test('下行转写、音频、结构化工具调用与服务端错误映射为类型化事件', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      final events = <LiveEvent>[];
      s.events.listen(events.add);
      await s.configure(instructions: 'p');

      t.voice('你好', 100);
      t.tool('call_1', name: 'start_set', args: '{"reps":12}');
      t.emit('error', {
        'error': {
          'type': 'invalid_request_error',
          'code': 'bad_param',
          'message': 'invalid',
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 650));

      expect(events.whereType<ResponseCreated>(), isNotEmpty);
      expect(
        events.whereType<CoachTextDelta>().map((e) => e.text).join(),
        '你好',
      );
      expect(events.whereType<CoachAudioDelta>(), hasLength(1));
      expect(
        events.whereType<FunctionCallRequested>().single,
        isA<FunctionCallRequested>()
            .having((e) => e.callId, 'callId', 'call_1')
            .having((e) => e.name, 'name', 'start_set')
            .having((e) => e.arguments, 'args', {'reps': 12}),
      );
      expect(
        events.whereType<ResponseFinished>().single.status,
        'completed',
      );
      expect(
        events.whereType<ServerError>().single,
        isA<ServerError>()
            .having((e) => e.type, 'type', 'invalid_request_error')
            .having((e) => e.code, 'code', 'bad_param'),
      );
      await s.close();
    });

    test('坏 JSON 和未知事件不抛异常', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p');
      t.controller.add('not json');
      t.emit('session.some_future_event');
      await s.close();
    });
  });

  group('建会话', () {
    test('session.update：Live 模型、duplex 轮次、client 委派、扁平工具格式；等到确认后返回', () async {
      final t = FakeTransport(autoReply: false);
      final s = sessionOf(t);
      var ready = false;
      final configuring = s
          .configure(
            instructions: '你是教练',
            tools: [
              {
                'type': 'function',
                'function': {
                  'name': 'start_set',
                  'description': 'd',
                  'parameters': {'type': 'object'},
                },
              },
            ],
            voice: 'qingyou',
          )
          .then((_) => ready = true);
      await Future<void>.delayed(Duration.zero);
      expect(ready, isFalse, reason: '还没收到 session.updated');
      final msg = t.sentOf('session.update').single;
      final session = Map<String, Object?>.from(msg['session'] as Map);
      t.emit('session.updated', {'session': session});
      await configuring;
      expect(ready, isTrue);

      expect(session['model'], liveVoiceModel);
      expect(session['modalities'], ['text', 'audio']);
      expect(session['instructions'], contains('你是教练'));
      expect(session['turn_detection'], {'type': 'duplex'});
      expect(session['delegation'], {'type': 'client'});
      expect(session['voice'], 'qingyou');
      expect(session['tools'], [
        {
          'type': 'function',
          'name': 'start_set',
          'description': 'd',
          'parameters': {'type': 'object'},
        },
      ]);
      await s.close();
    });

    test('不指定音色时不带 voice 字段', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p');
      final raw = jsonEncode(t.sentOf('session.update').single);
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
        s.configure(instructions: 'p', voice: 'nope'),
        throwsA(isA<StateError>()),
      );
      await s.close();
    });
  });

  group('上行', () {
    test('音频按 20ms（640 字节）切片上传，零头留在缓冲里，flushAudio 补发', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p');
      s.appendAudio(audio(1500)); // 2 帧整 + 220 零头
      s.appendAudio(audio(500)); // 零头凑成 720：再 1 帧 + 80
      var appends = t.sentOf('session.input_audio.append');
      expect(
        appends.map((m) => base64Decode(m['audio'] as String).length),
        [640, 640, 640],
      );
      s.flushAudio();
      appends = t.sentOf('session.input_audio.append');
      expect(base64Decode(appends.last['audio'] as String).length, 80);
      await s.close();
    });

    test('createItem + prompt 合并发出 session.item.create，工具回执按 call_id 写回', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p');
      s.createItem(role: 'system', text: '用户只听到了前半句');
      s.prompt('今天练什么');
      t.tool('call_1', name: 'start_set');
      expect(s.liveToolResult('call_1', {'ok': true}, respond: true), isTrue);
      expect(t.prompts.single, '用户只听到了前半句\n今天练什么');
      expect(t.toolOutputs.single, {
        'type': 'function_call_output',
        'call_id': 'call_1',
        'output': '{"ok":true}',
      });
      await s.close();
    });
  });

  group('对话历史', () {
    test('记下用户转写、教练回复和标记为需记忆的条目，上限 20 条', () async {
      final t = FakeTransport();
      final s = sessionOf(t)..fullDuplexConversation = true;
      await s.configure(instructions: 'p');
      t.input('练背', 100);
      await Future<void>.delayed(const Duration(milliseconds: 650));
      s.recordAssistant('好，练背。');
      s.createItem(role: 'user', text: '仅当次带教', remember: false);
      for (var i = 0; i < 25; i++) {
        s.createItem(role: 'user', text: '$i');
      }
      expect(s.history, hasLength(20));
      expect((s.history.last['content'] as List).first['text'], '24');
      await s.close();
    });
  });

  group('指令热更新与断开', () {
    test('updateInstructions 等到 session.updated 才返回', () async {
      final t = FakeTransport(autoReply: false);
      final s = sessionOf(t);
      final configuring = s.configure(instructions: 'p');
      await Future<void>.delayed(Duration.zero);
      final initSession = Map<String, Object?>.from(
        t.sentOf('session.update').single['session'] as Map,
      );
      t.emit('session.updated', {'session': initSession});
      await configuring;

      var done = false;
      final updating = s.updateInstructions('新指令').then((_) => done = true);
      await Future<void>.delayed(Duration.zero);
      expect(done, isFalse);
      final nextSession = Map<String, Object?>.from(
        t.sentOf('session.update').last['session'] as Map,
      );
      t.emit('session.updated', {'session': nextSession});
      await updating;
      expect(done, isTrue);
      expect(nextSession['instructions'], '新指令');
      await s.close();
    });

    test('服务端拒绝热更新时抛错', () async {
      final t = FakeTransport();
      final s = sessionOf(t);
      await s.configure(instructions: 'p');
      t.sessionError = {
        'type': 'invalid_request_error',
        'message': 'not allowed',
      };
      await expectLater(
        s.updateInstructions('新指令'),
        throwsA(isA<StateError>()),
      );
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
      await b.configure(instructions: 'p');
      var bClosed = false;
      b.closed.then((_) => bClosed = true);
      await b.close();
      await Future<void>.delayed(Duration.zero);
      expect(bClosed, isFalse);
      expect(kept.closed, isTrue);
    });
  });
}
