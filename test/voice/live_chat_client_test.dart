import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_lina/models/qwen_live_credential.dart';
import '../../tool/diagnostics/legacy_live/live_endpoint.dart';
import '../../tool/diagnostics/legacy_live/live_chat_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_transport.dart';

Future<void> pump() => Future<void>.delayed(Duration.zero);

Future<void> settle([int ms = 15]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

/// 收到用户文字提问后像真 Live 服务一样返回“好的”。
class AutoReplyTransport extends FakeTransport {
  @override
  void send(String json) {
    super.send(json);
    final msg = jsonDecode(json) as Map;
    if (msg['type'] != 'session.item.create') return;
    final item = msg['item'] as Map?;
    if (item?['type'] != 'message') return;
    scheduleMicrotask(() => subtitle('好的'));
  }
}

/// 第一次收到用户提问回客户端错误事件，之后正常返回“好的”。
class ErrorTransport extends FakeTransport {
  bool _failed = false;

  @override
  void send(String json) {
    super.send(json);
    final msg = jsonDecode(json) as Map;
    if (msg['type'] != 'session.item.create' || _failed) return;
    final item = msg['item'] as Map?;
    if (item?['type'] != 'message') return;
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

void main() {
  late FakeTransport transport;

  setUp(() => transport = FakeTransport());

  LiveChatClient client({
    FakeTransport? t,
    Future<QwenLiveCredential> Function({bool forceRefresh})? fetch,
    Duration turnTimeout = const Duration(seconds: 60),
    Future<Map<String, Object?>> Function(String, Map<String, Object?>)?
    onToolCall,
  }) {
    final c = LiveChatClient(
      instructions: '你是 Lumi',
      tools: const [
        {
          'type': 'function',
          'name': 'save_preference',
          'description': '记下偏好',
          'parameters': {'type': 'object', 'properties': {}},
        },
      ],
      onToolCall: onToolCall ?? (name, args) async => {'ok': true},
      transportFactory: transportFor(t ?? transport),
      credentialFetch: fetch ?? stubCredential,
      turnTimeout: turnTimeout,
    );
    addTearDown(c.dispose);
    return c;
  }

  group('建连', () {
    test('Live duplex 配置、音色与扁平前台工具格式', () async {
      final c = client();
      final asking = c.askText('你好');
      await settle();
      final session =
          transport.sentOf('session.update').single['session'] as Map;
      expect(session['model'], liveVoiceModel);
      expect(session['turn_detection'], {'type': 'duplex'});
      expect(session['delegation'], {'type': 'client'});
      expect(session['instructions'], contains('你是 Lumi'));
      expect(session['voice'], 'qingyou');
      final tools = session['tools'] as List;
      expect((tools.single as Map)['type'], 'function');
      expect((tools.single as Map)['name'], 'save_preference');
      expect(c.isConnected, isTrue);
      transport.subtitle('好的');
      expect(await asking, '好的');
    });

    test('会话确认后才发出提问', () async {
      final slow = FakeTransport(autoReply: false);
      final c = client(t: slow);
      final asking = c.askText('你好').catchError((Object _) => '');
      await settle();
      expect(slow.sentOf('session.item.create'), isEmpty, reason: '会话没建好前不发');
      expect(c.isConnected, isFalse);
      final initSession = Map<String, Object?>.from(
        slow.sentOf('session.update').single['session'] as Map,
      );
      slow.emit('session.updated', {'session': initSession});
      await settle();
      expect(c.isConnected, isTrue);
      expect(slow.prompts, [LiveChatClient.formatLiveChatPrompt('你好')]);
      slow.subtitle('好的');
      expect(await asking, '好的');
    });

    test('凭证被拒：强刷一次重试', () async {
      var fetches = 0;
      final ok = AutoReplyTransport();
      final c = LiveChatClient(
        instructions: 'p',
        tools: const [],
        onToolCall: (name, args) async => const {},
        transportFactory: ({required credential, required model}) async {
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
      Future<QwenLiveCredential> fetch({bool forceRefresh = false}) {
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
      expect(t.sentOf('session.update'), hasLength(1));
    });

    test('握手超时：迟到的会话关掉、不装上连接，下一次提问重建', () async {
      final gate = Completer<void>();
      final late = FakeTransport();
      final next = AutoReplyTransport();
      var opens = 0;
      final c = LiveChatClient(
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
    test('写入用户文字并收集增量字幕到本轮结束，不发旧 response.create', () async {
      final c = client();
      final asking = c.askText('今天练什么');
      await settle();
      expect(
        transport.prompts,
        [LiveChatClient.formatLiveChatPrompt('今天练什么')],
      );
      expect(transport.sentOf('response.create'), isEmpty);
      transport.subtitle('今天');
      transport.subtitle('练胸');
      expect(await asking, '今天练胸');
    });

    test('只有舞台提示而没有实际文字的回复算失败', () async {
      final c = client();
      final asking = c.askText('你好');
      await settle();
      transport.subtitle('[说话]');
      await expectLater(
        asking,
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            '教练没有返回内容',
          ),
        ),
      );
    });

    test('舞台提示不进返回值', () async {
      final c = client();
      final asking = c.askText('你好');
      await settle();
      transport.subtitle('[说话] 好的');
      expect(await asking, '好的');
    });

    test('并发的提问串行执行，都能拿到回复', () async {
      final t = AutoReplyTransport();
      final c = client(t: t);
      final answers = await Future.wait([c.askText('一'), c.askText('二')]);
      expect(answers, ['好的', '好的']);
      expect(
        t.prompts,
        [
          LiveChatClient.formatLiveChatPrompt('一'),
          LiveChatClient.formatLiveChatPrompt('二'),
        ],
      );
    });
  });

  group('语音问答', () {
    test('录音按 20ms 实时帧上传，回复音频边收边交给播放回调', () async {
      final c = client();
      final pcm = Uint8List(1280)..fillRange(0, 1280, 7);
      final spoken = <Uint8List>[];
      final asking = c.askAudio(pcm, speak: spoken.add);
      await settle(70);

      final sent = transport.sentOf('session.input_audio.append');
      expect(sent.length, greaterThanOrEqualTo(2));
      expect(base64Decode(sent.first['audio'] as String), pcm.sublist(0, 640));
      expect(transport.sentOf('input_audio_buffer.commit'), isEmpty);

      final f1 = signalPcm(480);
      final f2 = signalPcm(480);
      transport.subtitle('好的', 100);
      transport.emit('session.output_audio.delta', {
        'delta': base64Encode(f1),
        'start_ms': 100,
        'end_ms': 110,
      });
      transport.emit('session.output_audio.delta', {
        'delta': base64Encode(f2),
        'start_ms': 110,
        'end_ms': 120,
      });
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
    test('前台工具写回 session.item.create 后等待模型基于结果继续回答', () async {
      final calls = <List<Object?>>[];
      final c = client(
        onToolCall: (name, args) async {
          calls.add([name, args]);
          return {'ok': true};
        },
      );
      final asking = c.askText('记住少说点');
      await settle();
      transport.tool('c1', name: 'save_preference', args: '{"text":"少说点"}');
      await settle();
      expect(calls, [
        [
          'save_preference',
          {'text': '少说点'},
        ],
      ]);
      expect(transport.toolOutputs.single, {
        'type': 'function_call_output',
        'call_id': 'c1',
        'output': '{"ok":true}',
      });
      expect(transport.sentOf('response.create'), isEmpty);
      await settle(650);
      transport.subtitle('好的');
      expect(await asking, '好的');
    });

    test('一轮问答可以连续多次工具往返，直到最终文字回复', () async {
      var round = 0;
      final c = client(onToolCall: (name, args) async => {'round': ++round});
      final asking = c.askText('看看计划再改');
      await settle();
      for (final id in ['c1', 'c2']) {
        transport.tool(id, name: 'save_preference');
        await settle(650);
      }
      expect(transport.toolOutputs, hasLength(2));
      transport.subtitle('好的');
      expect(await asking, '好的');
    });

    test('工具处理器抛错：回传失败结果，问答不中断', () async {
      final c = client(
        onToolCall: (name, args) async => throw StateError('x'),
      );
      final asking = c.askText('记住少说点');
      await settle();
      transport.tool('c1', name: 'save_preference');
      await settle(650);
      expect(
        transport.toolOutputs.single['output'],
        '{"ok":false,"reason":"没有保存成功"}',
      );
      transport.subtitle('好的');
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
      final asking2 = c.askText('再问');
      await settle();
      t.subtitle('好的');
      expect(await asking2, '好的');
      expect(t.sentOf('session.update'), hasLength(1));
    });

    test('回复正在出内容时的客户端报错不失败这一轮', () async {
      final c = client();
      final asking = c.askText('你好');
      await settle();
      transport.subtitle('好');
      transport.emit('error', {
        'error': {'type': 'invalid_request_error', 'code': 'x', 'message': 'x'},
      });
      transport.subtitle('的');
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

  group('释放与超时隔离', () {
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

    test('超时后重置连接：旧连接的迟到音频与工具结果均不会串入下一问', () async {
      final old = FakeTransport(), next = FakeTransport();
      var opens = 0;
      final handler = Completer<Map<String, Object?>>();
      final c = LiveChatClient(
        instructions: '你是 Lumi',
        tools: const [],
        onToolCall: (_, _) => handler.future,
        transportFactory: ({required credential, required model}) async =>
            ++opens == 1 ? old : next,
        credentialFetch: stubCredential,
        turnTimeout: const Duration(milliseconds: 800),
      );
      addTearDown(c.dispose);

      final ask1 = c.askText('记住少说点');
      await settle();
      old.tool('c1', name: 'save_preference');
      await expectLater(ask1, throwsA(isA<TimeoutException>()));
      await settle();
      expect(old.closed, isTrue);
      handler.complete({'ok': true});
      await settle();
      expect(old.toolOutputs, isEmpty, reason: '超时的轮次不再写回工具结果');

      final spoken2 = <Uint8List>[];
      final ask2 = c.askAudio(Uint8List(640), speak: spoken2.add);
      await settle();
      old.voice('旧回答', 100);
      final fresh = signalPcm(480);
      next.subtitle('新回答', 100);
      next.emit('session.output_audio.delta', {
        'delta': base64Encode(fresh),
        'start_ms': 100,
        'end_ms': 110,
      });
      expect(await ask2, '新回答');
      expect(spoken2, [fresh]);
    });
  });

  test('onTextDelta 实时推送去掉舞台提示后的累计字幕（含跨工具分段）', () async {
    final c = client(onToolCall: (_, _) async => {'ok': true});
    final previews = <String>[];
    final asking = c.askText('今天练什么', onTextDelta: previews.add);
    await settle();
    transport.subtitle('（微笑）');
    transport.subtitle('今天练');
    transport.tool('c1', name: 'get_plan');
    await settle(650);
    transport.subtitle('胸部和肩部');
    expect(previews, ['今天练', '今天练胸部和肩部']);
    expect(await asking, '今天练胸部和肩部');
  });

  test('startAudioTurn 边录边推：录音中暂存外放防回声，松手即放音并返回回复', () async {
    final c = client();
    final spoken = <Uint8List>[];
    final heardUser = <String>[];
    final turn = c.startAudioTurn(
      speak: spoken.add,
      onUserTranscript: heardUser.add,
    );
    turn.addAudio(Uint8List(6400));
    await settle();
    expect(transport.sentOf('session.input_audio.append'), isNotEmpty);

    transport.input('今天怎么热身', 100);
    await settle(650);
    expect(heardUser, ['今天怎么热身']);

    // 录音尚未松手时下行音频暂存不外放（杜绝默认通道无 AEC 回声）。
    final clip = signalPcm(480);
    transport.voice('先活动肩关节', 200, clip);
    expect(spoken, isEmpty);

    final reply = turn.finish();
    expect(spoken, [clip]);
    expect(await reply, '先活动肩关节');
  });

  test('idleTimeout 空闲自动关闭连接但保留上下文，下一问透明重连回放历史', () async {
    final first = FakeTransport(), second = FakeTransport();
    var opens = 0;
    final c = LiveChatClient(
      instructions: '你是 Lumi',
      tools: const [],
      onToolCall: (_, _) async => {'ok': true},
      transportFactory: ({required credential, required model}) async =>
          ++opens == 1 ? first : second,
      credentialFetch: stubCredential,
      idleTimeout: const Duration(milliseconds: 60),
    );
    addTearDown(c.dispose);

    final ask1 = c.askText('我今天练胸');
    await settle();
    first.voice('好的，先热身');
    expect(await ask1, '好的，先热身');
    expect(c.isConnected, isTrue);

    // 超过空闲阈值后自动断开底层 socket
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(c.isConnected, isFalse);
    expect(first.closed, isTrue);

    // 下一句透明重连，且把刚才的问答作为背景带进新会话
    final ask2 = c.askText('做几组合适');
    await settle();
    second.voice('做四组就够了');
    expect(await ask2, '做四组就够了');
    final newInstructions =
        (second.sentOf('session.update').single['session'] as Map)['instructions']
            as String;
    expect(newInstructions, contains('我今天练胸'));
    expect(newInstructions, contains('好的，先热身'));
    expect(newInstructions, isNot(contains('[观察]')));
  });

  test('工具调用期间前置垫话尾字与句首孤立标点：等工具结果后的新话轮完整收束且去掉前导逗号', () async {
    final calls = <String>[];
    final c = client(
      onToolCall: (name, args) async {
        calls.add(name);
        return {'ok': true, 'summary': '已改到12:10'};
      },
    );
    final partials = <String>[];
    final asking = c.askText('今天这一次', onTextDelta: partials.add);
    await settle();

    // 1) 模型先吐出带舞台标签+前导逗号的垫话前半段（start_ms=0），同时发出工具调用
    transport.subtitle('[说话]，好，我来看看', 0);
    transport.tool('call_change', name: 'save_preference', args: '{"text":"12:10"}');
    await settle();
    expect(calls, ['save_preference']);
    expect(transport.toolOutputs, hasLength(1));

    // 2) 工具回执发出后，服务端继续吐完同一前置话轮（start_ms=0）的尾字“怎么改。”并静默思考 700ms
    transport.subtitle('怎么改。', 0);
    await settle(700);
    var completedEarly = false;
    unawaited(asking.then((_) => completedEarly = true));
    await pump();
    expect(
      completedEarly,
      isFalse,
      reason: '前置垫话（start_ms=0）的尾字绝不能把本轮提前判为已完成而丢掉工具后的正式回答',
    );

    // 3) 服务端基于工具结果开启新话轮（start_ms=1600）播报完成结果
    transport.subtitle('已经帮你把今天的训练改到中午12点10分了。', 1600);
    final finalReply = await asking;
    expect(
      finalReply,
      '好，我来看看怎么改。已经帮你把今天的训练改到中午12点10分了。',
    );
    expect(partials.first.startsWith('，'), isFalse);
  });
}
