import 'dart:convert';
import 'dart:typed_data';

import '../../tool/diagnostics/legacy_live/live_endpoint.dart';
import '../../tool/diagnostics/legacy_live/live_session.dart';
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

    test('unknown or missing effective voice is never accepted', () async {
      for (final voice in [null, 'other']) {
        final t = FakeTransport(autoReply: false);
        final s = sessionOf(t);
        final configured = expectLater(s.configure(instructions: 'p'), throwsStateError);
        final requested = t.sentOf('session.update').single['session'] as Map;
        expect(requested['voice'], 'qingyou');
        t.emit('session.updated', {'session': {...requested, 'voice': voice}});
        await configured;
        s.appendAudio(audio(640));
        expect(t.sentOf('session.input_audio.append'), isEmpty);
        await s.close();
      }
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
        s.configure(instructions: 'p'),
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

  group('训练控制回执与无污染提示前置条件', () {
    test('新连接仅在未发送上行音频且未发过提示前标记 canPromptCleanly', () async {
      final t1 = FakeTransport(), s1 = sessionOf(t1);
      await s1.configure(instructions: 'p');
      expect(s1.canPromptCleanly, isTrue);
      s1.prompt('第一句带教');
      expect(s1.canPromptCleanly, isFalse, reason: '同一连接不能再写第二条 message');
      await s1.close();

      final t2 = FakeTransport(), s2 = sessionOf(t2);
      await s2.configure(instructions: 'p');
      expect(s2.canPromptCleanly, isTrue);
      s2.appendAudio(audio(640));
      expect(s2.canPromptCleanly, isFalse, reason: '上行音频已开启后不可再直接写 message');
      await s2.close();
    });

    test('工具结果若收到报错，绝不追发无委派编号的孤儿 commentary.append', () async {
      final t = FakeTransport(), s = sessionOf(t);
      final calls = <FunctionCallRequested>[];
      s.events
          .where((e) => e is FunctionCallRequested)
          .cast<FunctionCallRequested>()
          .listen(calls.add);
      await s.configure(instructions: 'p');
      t.tool('f0:call_1', name: 'pause');
      s.liveToolResult('f0:call_1', {'ok': true}, respond: true);
      final id = t.sentOf('session.item.create').single['event_id'];
      t.emit('error', {
        'error': {
          'type': 'invalid_request_error',
          'code': 'invalid_value',
          'event_id': id,
        },
      });
      await Future<void>.delayed(Duration.zero);
      expect(t.sentOf('session.commentary.append'), isEmpty);
      expect(calls, hasLength(1));
      expect(t.toolOutputs, hasLength(1));
      expect(t.prompts, isEmpty);
      await s.close();
    });

    test('静默更新被拒时，旧计数单列为历史，本次计数在当前输入中', () async {
      final t = FakeTransport(), s = sessionOf(t);
      await s.configure(instructions: 'p');
      t.sessionError = {'type': 'invalid_request_error', 'code': 'invalid_value'};
      s.noteLiveBackground('第2次；已记录腕部变化');
      await Future<void>.delayed(Duration.zero);
      s.prompt('第3次');
      final blocks = t.prompts.single.split('\n本次输入：\n');
      expect(blocks, hasLength(2));
      expect(blocks.first, contains('第2次；已记录腕部变化'));
      expect(blocks.last, '第3次');
      s.prompt('第4次');
      expect(t.prompts.last, '第4次');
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
    test('前台请求被拒，不会误伤同时等待确认的背景更新', () async {
      final t = FakeTransport(autoReply: false);
      final s = sessionOf(t);
      final initial = s.configure(instructions: 'Lumi');
      final config = t.sentOf('session.update').single['session'] as Map;
      t.emit('session.updated', {'session': config});
      await initial;
      final updating = s.updateInstructions('本次训练');
      await Future<void>.value();
      s.prompt('新的动作观察');
      final foreground = t.sentOf('session.item.create').single['event_id'];
      final errors = <ServerError>[];
      final sub = s.events.where((e) => e is ServerError).cast<ServerError>().listen(errors.add);
      t.emit('error', {'error': {'type': 'invalid_request_error', 'event_id': foreground, 'message': 'bad item'}});
      t.emit('session.updated', {'session': t.sentOf('session.update').last['session']});
      await updating;
      expect(errors.single.clientEventId, foreground);
      await sub.cancel();
      await s.close();
    });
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
      expect(nextSession['instructions'], contains('新指令'));
      expect(nextSession['voice'], 'qingyou');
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
