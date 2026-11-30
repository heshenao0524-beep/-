import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_lina/models/qwen_realtime_credential.dart';
import 'package:flutter_lina/voice/realtime/realtime_chat_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_transport.dart';

Future<void> pump() => Future<void>.delayed(Duration.zero);

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 5));

/// 480 字节 = 24kHz 16bit 单声道的 10 毫秒。
Uint8List frame([int fill = 0]) => Uint8List(480)..fillRange(0, 480, fill);

/// 收到 response.create 就像真服务一样回一句“好的”。
class AutoReplyTransport extends FakeTransport {
  @override
  void send(String json) {
    super.send(json);
    if ((jsonDecode(json) as Map)['type'] != 'response.create') return;
    scheduleMicrotask(() => replyText('好的'));
  }
}

/// 第一次 response.create 回一个客户端错误事件（像密钥无效那样），之后正常。
class ErrorTransport extends FakeTransport {
  bool _failed = false;

  @override
  void send(String json) {
    super.send(json);
    if ((jsonDecode(json) as Map)['type'] != 'response.create' || _failed) {
      return;
    }
    _failed = true;
    scheduleMicrotask(
      () => emit('error', {
        'error': {
          'type': 'invalid_request_error',
          'code': 'invalid_api_key',
          'message': 'invalid api key',
        },
      }),
    );
  }
}

void toolCall(FakeTransport t, String callId, {Map<String, Object?>? args}) {
  t.emit('response.output_item.done', {
    'response_id': 'r1',
    'output_index': 0,
    'item': {
      'type': 'function_call',
      'call_id': callId,
      'name': 'save_preference',
      'arguments': jsonEncode(args ?? const {}),
    },
  });
}

void main() {
  late FakeTransport transport;

  setUp(() => transport = FakeTransport());

  RealtimeChatClient client({
    FakeTransport? t,
    Future<QwenRealtimeCredential> Function({bool forceRefresh})? fetch,
    Duration turnTimeout = const Duration(seconds: 60),
    Future<Map<String, Object?>> Function(String, Map<String, Object?>)?
    onToolCall,
    String? voice,
  }) {
    final c = RealtimeChatClient(
      instructions: '你是 Lina',
      tools: const [
        {
          'type': 'function',
          'name': 'save_preference',
          'description': '记下偏好',
          'parameters': {'type': 'object', 'properties': {}},
        },
      ],
      onToolCall: onToolCall ?? (name, args) async => {'ok': true},
      voice: voice,
      transportFactory: transportFor(t ?? transport),
      credentialFetch: fetch ?? stubCredential,
      turnTimeout: turnTimeout,
    );
    addTearDown(c.dispose);
    return c;
  }

  group('建连', () {
    test('手动轮次、中文转写、音色、工具转嵌套格式', () async {
      final c = client(voice: 'longanxiaoxin');
      final asking = c.askText('你好');
      await settle();
      final session = transport.sentOf('session.update').single['session'] as Map;
      expect(session['turn_detection'], isNull, reason: '按住说话：轮次由 App 决定');
      expect(session['input_audio_transcription'], {'language': 'zh'});
      expect(session['instructions'], '你是 Lina');
      expect(session['voice'], 'longanxiaoxin');
      final tools = session['tools'] as List;
      expect((tools.single as Map)['type'], 'function');
      expect(((tools.single as Map)['function'] as Map)['name'], 'save_preference');
      expect(c.isConnected, isTrue);
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio_transcript.done', {
        'response_id': 'r1',
        'transcript': '好的',
      });
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      expect(await asking, '好的');
    });

    test('会话确认后才发出提问', () async {
      final slow = FakeTransport(autoReply: false);
      final c = client(t: slow);
      final asking = c.askText('你好').catchError((Object _) => '');
      await settle();
      expect(slow.sentOf('conversation.item.create'), isEmpty, reason: '会话没建好前不发');
      expect(c.isConnected, isFalse);
      slow.emit('session.updated', {'session': {}});
      await settle();
      expect(c.isConnected, isTrue);
      expect(slow.sentOf('conversation.item.create'), hasLength(1));
      slow.replyText('好的');
      expect(await asking, '好的');
    });

    test('凭证被拒：强刷一次重试', () async {
      var fetches = 0;
      final ok = AutoReplyTransport();
      final c = RealtimeChatClient(
        instructions: 'p',
        tools: const [],
        onToolCall: (name, args) async => const {},
        transportFactory: ({required credential, required model}) async {
          // 第一次握手被拒（像缓存的凭证已失效那样），刷新凭证后放行。
          if (fetches == 1) {
            throw const WebSocketException('was not upgraded to websocket');
          }
          return ok;
        },
        credentialFetch: ({bool forceRefresh = false}) async {
          fetches++;
          expect(forceRefresh, fetches == 2, reason: '被拒后那一次要强制刷新');
          return stubCredential();
        },
      );
      addTearDown(c.dispose);
      expect(await c.askText('你好'), '好的');
      expect(fetches, 2);
    });

    test('没网：提问失败、连接失效，恢复后下一次提问重建会话', () async {
      var offline = true;
      Future<QwenRealtimeCredential> fetch({bool forceRefresh = false}) {
        if (offline) throw StateError('no network');
        return stubCredential();
      }

      final t = AutoReplyTransport();
      final c = client(t: t, fetch: fetch);
      await expectLater(c.askText('你好'), throwsStateError);
      expect(c.isConnected, isFalse);
      offline = false;
      expect(await c.askText('你好'), '好的');
      expect(c.isConnected, isTrue);
      expect(t.sentOf('session.update'), hasLength(1), reason: '第一次没建起来，第二次才建会话');
    });

    test('握手超时：迟到的会话关掉、不装上连接，下一次提问重建', () async {
      final gate = Completer<void>();
      final late = FakeTransport();
      final next = AutoReplyTransport();
      var opens = 0;
      final c = RealtimeChatClient(
        instructions: 'p',
        tools: const [],
        onToolCall: (name, args) async => const {},
        transportFactory: ({required credential, required model}) async {
          opens++;
          if (opens == 1) {
            await gate.future;
            return late;
          }
          return next;
        },
        credentialFetch: stubCredential,
        connectTimeout: const Duration(milliseconds: 30),
      );
      addTearDown(c.dispose);
      await expectLater(c.askText('你好'), throwsA(isA<TimeoutException>()));
      expect(c.isConnected, isFalse);
      gate.complete();
      await settle();
      expect(late.closed, isTrue, reason: '超时后迟到的会话要关掉，不能装上去');
      expect(await c.askText('再问'), '好的');
      expect(next.sentOf('session.update'), hasLength(1));
    });
  });

  group('文字问答', () {
    test('写入用户文字并触发，收集字幕到本轮结束', () async {
      final c = client();
      final asking = c.askText('今天练什么');
      await settle();
      final item = transport.sentOf('conversation.item.create').single['item'] as Map;
      expect(item['role'], 'user');
      expect((item['content'] as List).single['text'], '今天练什么');
      expect(transport.sentOf('response.create'), hasLength(1));
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio_transcript.delta', {
        'response_id': 'r1',
        'delta': '今天',
      });
      transport.emit('response.audio_transcript.delta', {
        'response_id': 'r1',
        'delta': '练胸',
      });
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      expect(await asking, '今天练胸');
    });

    test('字幕完成事件覆盖增量合并的结果', () async {
      final c = client();
      final asking = c.askText('你好');
      await settle();
      transport.emit('response.audio_transcript.delta', {
        'response_id': 'r1',
        'delta': '增量残缺',
      });
      transport.emit('response.audio_transcript.done', {
        'response_id': 'r1',
        'transcript': '好的',
      });
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      expect(await asking, '好的');
    });

    test('没有文字的回复算失败', () async {
      final c = client();
      final asking = c.askText('你好');
      await settle();
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      await expectLater(
        asking,
        throwsA(
          isA<FormatException>().having((e) => e.message, 'message', '教练没有返回内容'),
        ),
      );
    });

    test('舞台提示不进返回值', () async {
      final c = client();
      final asking = c.askText('你好');
      await settle();
      transport.emit('response.audio_transcript.done', {
        'response_id': 'r1',
        'transcript': '[说话] 好的',
      });
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      expect(await asking, '好的');
    });

    test('并发的提问串行执行，都能拿到回复', () async {
      final t = AutoReplyTransport();
      final c = client(t: t);
      final answers = await Future.wait([c.askText('一'), c.askText('二')]);
      expect(answers, ['好的', '好的']);
      final texts = t
          .sentOf('conversation.item.create')
          .map((m) => ((m['item'] as Map)['content'] as List).single['text'])
          .toList();
      expect(texts, ['一', '二']);
    });
  });

  group('语音问答', () {
    test('录音分帧上传、手动提交、触发回答，回复音频交给播放回调', () async {
      final c = client();
      final pcm = Uint8List(6400)..fillRange(0, 6400, 7);
      final spoken = <Uint8List>[];
      final asking = c.askAudio(pcm, speak: spoken.add);
      await settle();

      final sent = transport.sentOf('input_audio_buffer.append');
      expect(sent, hasLength(5), reason: '6400 字节 = 5 帧，每帧 1280 字节');
      expect(base64Decode(sent.first['audio'] as String), pcm.sublist(0, 1280));
      expect(transport.sentOf('input_audio_buffer.commit'), hasLength(1));
      final types = transport.sent.map((m) => m['type']).toList();
      expect(types.lastIndexOf('input_audio_buffer.append'), lessThan(types.indexOf('input_audio_buffer.commit')));
      expect(types.indexOf('input_audio_buffer.commit'), lessThan(types.indexOf('response.create')));

      final f1 = frame(1);
      final f2 = frame(2);
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio.delta', {
        'response_id': 'r1',
        'delta': base64Encode(f1),
      });
      transport.emit('response.audio.delta', {
        'response_id': 'r1',
        'delta': base64Encode(f2),
      });
      transport.emit('response.audio_transcript.done', {
        'response_id': 'r1',
        'transcript': '好的',
      });
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      expect(await asking, '好的');
      expect(spoken, [f1, f2], reason: '音频边收边交给播放回调');
    });

    test('空录音直接失败', () {
      final c = client();
      expect(
        () => c.askAudio(Uint8List(0), speak: (_) {}),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('工具往返', () {
    test('结果在回复结束前就绪：写回后等 done 再补触发', () async {
      final calls = <List<Object?>>[];
      final c = client(
        onToolCall: (name, args) async {
          calls.add([name, args]);
          return {'ok': true};
        },
      );
      final asking = c.askText('记住少说点');
      await settle();
      toolCall(transport, 'c1', args: {'text': '少说点'});
      await settle();
      expect(calls, [
        ['save_preference', {'text': '少说点'}],
      ]);
      final result = transport.sentOf('conversation.item.create').last['item'] as Map;
      expect(result['type'], 'function_call_output');
      expect(result['call_id'], 'c1');
      expect(result['output'], '{"ok":true}');
      expect(transport.sentOf('response.create'), hasLength(1), reason: '回复没结束前不触发');
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      await pump();
      expect(transport.sentOf('response.create'), hasLength(2), reason: '工具结果写回后要触发继续回答');
      transport.replyText('好的');
      expect(await asking, '好的');
    });

    test('结果在回复结束后才就绪：写回并直接触发', () async {
      final handler = Completer<Map<String, Object?>>();
      final c = client(onToolCall: (name, args) => handler.future);
      final asking = c.askText('记住少说点');
      await settle();
      toolCall(transport, 'c1');
      await settle();
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      await pump();
      final results = transport.sentOf('conversation.item.create').where(
        (m) => (m['item'] as Map)['type'] == 'function_call_output',
      );
      expect(results, isEmpty);
      handler.complete({'ok': true});
      await settle();
      // results 绑定的是 handler.complete 之前的旧快照，这里要重新查一次。
      expect(
        transport.sentOf('conversation.item.create').where(
          (m) => (m['item'] as Map)['type'] == 'function_call_output',
        ),
        hasLength(1),
      );
      expect(transport.sentOf('response.create'), hasLength(2));
      transport.replyText('好的');
      expect(await asking, '好的');
    });

    test('一轮问答可以多次工具往返，直到最终文字回复', () async {
      var round = 0;
      final c = client(onToolCall: (name, args) async => {'round': ++round});
      final asking = c.askText('看看计划再改');
      await settle();
      for (final id in ['c1', 'c2']) {
        toolCall(transport, id);
        await settle();
        transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
        await pump();
      }
      expect(transport.sentOf('response.create'), hasLength(3));
      transport.replyText('好的');
      expect(await asking, '好的');
    });

    test('工具处理器抛错：回传失败结果，问答不中断', () async {
      final c = client(onToolCall: (name, args) async => throw StateError('x'));
      final asking = c.askText('记住少说点');
      await settle();
      toolCall(transport, 'c1');
      await settle();
      final result = transport.sentOf('conversation.item.create').last['item'] as Map;
      expect(result['output'], '{"ok":false,"reason":"没有保存成功"}');
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      await pump();
      transport.replyText('好的');
      expect(await asking, '好的');
    });
  });

  group('超时与失效', () {
    test('单轮问答超时报 TimeoutException', () async {
      final c = client(turnTimeout: const Duration(milliseconds: 30));
      await expectLater(c.askText('你好'), throwsA(isA<TimeoutException>()));
    });

    test('客户端错误只失败当前提问，连接和会话保留', () async {
      final t = ErrorTransport();
      final c = client(t: t);
      await expectLater(c.askText('你好'), throwsException);
      expect(c.isConnected, isTrue, reason: '服务端报错不该把对话上下文一起丢掉');
      expect(t.closed, isFalse);
      // 连接还在：下一问沿用同一个会话，不再发 session.update。
      // ErrorTransport 第二次 response.create 不自动回复，要先发起提问再手动回。
      final asking2 = c.askText('再问');
      await settle();
      t.replyText('好的');
      expect(await asking2, '好的');
      expect(t.sentOf('session.update'), hasLength(1));
    });

    test('回复正在出内容时的报错不失败这一轮（重复触发被拒）', () async {
      final c = client();
      final asking = c.askText('你好');
      await settle();
      transport.emit('response.audio_transcript.delta', {
        'response_id': 'r1',
        'delta': '好',
      });
      transport.emit('error', {
        'error': {'type': 'invalid_request_error', 'code': 'x', 'message': 'x'},
      });
      transport.emit('response.audio_transcript.delta', {
        'response_id': 'r1',
        'delta': '的',
      });
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      expect(await asking, '好的');
    });

    test('server_error：提问失败，连接失效', () async {
      final c = client();
      final asking = c.askText('你好');
      await settle();
      transport.emit('error', {
        'error': {'type': 'server_error', 'code': 'internal', 'message': 'x'},
      });
      await expectLater(asking, throwsException);
      expect(c.isConnected, isFalse);
    });

    test('连接断开：提问失败，连接失效', () async {
      final c = client();
      final asking = c.askText('你好');
      await settle();
      final expectation = expectLater(asking, throwsException);
      transport.drop();
      await expectation;
      expect(c.isConnected, isFalse);
    });
  });

  group('释放', () {
    test('dispose：在途提问失败、连接关闭，之后不能再问', () async {
      final c = client();
      final asking = c.askText('你好');
      await settle();
      final expectation = expectLater(asking, throwsException);
      await c.dispose();
      await expectation;
      expect(transport.closed, isTrue);
      expect(c.isConnected, isFalse);
      await expectLater(c.askText('再问'), throwsStateError);
    });
  });

  group('超时的轮次边界', () {
    List<Map<String, Object?>> toolResults() => [
      for (final m in transport.sentOf('conversation.item.create'))
        if ((m['item'] as Map)['type'] == 'function_call_output')
          m['item'] as Map<String, Object?>,
    ];

    test('超时后晚到的音频不播进下一问', () async {
      final c = client(turnTimeout: const Duration(milliseconds: 60));
      final pcm = Uint8List(1280);
      final spoken1 = <Uint8List>[];
      final ask1 = c.askAudio(pcm, speak: spoken1.add);
      await settle();
      transport.emit('response.created', {'response': {'id': 'r1'}});
      await expectLater(ask1, throwsA(isA<TimeoutException>()));

      final spoken2 = <Uint8List>[];
      final ask2 = c.askAudio(pcm, speak: spoken2.add);
      await settle();
      transport.emit('response.audio.delta', {
        'response_id': 'r1',
        'delta': base64Encode(frame(1)),
      });
      await pump();
      expect(spoken1, isEmpty);
      expect(spoken2, isEmpty, reason: '旧回复的音频不能播进下一问');
      expect(transport.sentOf('response.create'), hasLength(1),
          reason: '旧回复没 settled 前不发下一问的 create');

      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'cancelled'}});
      await settle();
      expect(transport.sentOf('response.create'), hasLength(2));
      transport.emit('response.created', {'response': {'id': 'r2'}});
      transport.emit('response.audio.delta', {
        'response_id': 'r2',
        'delta': base64Encode(frame(2)),
      });
      transport.emit('response.audio_transcript.done', {
        'response_id': 'r2',
        'transcript': '好的',
      });
      transport.emit('response.done', {'response': {'id': 'r2', 'status': 'completed'}});
      expect(await ask2, '好的');
      expect(spoken2, [frame(2)]);
    });

    test('超时后晚到的工具结果不写回、不触发续答', () async {
      final handler = Completer<Map<String, Object?>>();
      final c = client(
        turnTimeout: const Duration(milliseconds: 40),
        onToolCall: (name, args) => handler.future,
      );
      final ask1 = c.askText('记住少说点');
      await settle();
      toolCall(transport, 'c1');
      await expectLater(ask1, throwsA(isA<TimeoutException>()));
      handler.complete({'ok': true});
      await settle();
      expect(toolResults(), isEmpty, reason: '超时的轮次不再写回工具结果');
      expect(transport.sentOf('response.create'), hasLength(1));
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'completed'}});
      await pump();
      expect(transport.sentOf('response.create'), hasLength(1),
          reason: '旧回复的 done 不再触发续答');
    });

    test('超时后下一问等旧回复 settled 才 create，超时只发一次 cancel', () async {
      final c = client(turnTimeout: const Duration(milliseconds: 60));
      final ask1 = c.askText('一');
      await settle();
      transport.emit('response.created', {'response': {'id': 'r1'}});
      await expectLater(ask1, throwsA(isA<TimeoutException>()));
      expect(transport.sentOf('response.cancel'), hasLength(1),
          reason: '超时属 App 主动丢弃，允许促服务端结束旧回复');

      final ask2 = c.askText('二');
      await settle();
      expect(transport.sentOf('response.create'), hasLength(1),
          reason: '旧回复没结束前不发第二条 create');
      expect(transport.sentOf('response.cancel'), hasLength(1));
      transport.emit('response.done', {'response': {'id': 'r1', 'status': 'cancelled'}});
      await settle();
      expect(transport.sentOf('response.create'), hasLength(2));
      final texts = transport
          .sentOf('conversation.item.create')
          .map((m) => ((m['item'] as Map)['content'] as List).single['text'])
          .toList();
      expect(texts, ['一', '二']);
      transport.replyText('好的', responseId: 'r2');
      expect(await ask2, '好的');
    });
  });
}