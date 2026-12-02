import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_lina/voice/realtime/audio_sink.dart';
import 'package:flutter_lina/voice/realtime/leak_detector.dart';
import 'package:flutter_lina/voice/realtime/qwen_realtime_bridge.dart';
import 'package:flutter_lina/voice/realtime/realtime_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_transport.dart';

class FakeSink implements AudioSink {
  int written = 0;
  int flushed = 0;

  @override
  void write(Uint8List pcm16) => written++;

  @override
  Future<void> flush() async => flushed++;
}

/// 480 字节 = 24kHz 16bit 单声道的 10 毫秒。
Uint8List frame() => Uint8List(480);

/// 500ms 的音频。
Uint8List halfSecond() => Uint8List(24000);

Future<void> pump() => Future<void>.delayed(Duration.zero);

Future<void> waitMs(int ms) =>
    Future<void>.delayed(Duration(milliseconds: ms));

Map<String, Object?> audioDelta(Uint8List pcm, {String rid = 'r1'}) => {
  'response_id': rid,
  'delta': base64Encode(pcm),
};

const replyDone = {'response': {'id': 'r1', 'status': 'completed'}};
const replyCancelled = {'response': {'id': 'r1', 'status': 'cancelled'}};

List<Map<String, Object?>> systemNotes(FakeTransport t) => [
  for (final m in t.sentOf('conversation.item.create'))
    if ((m['item'] as Map)['role'] == 'system') m['item'] as Map<String, Object?>,
];

void main() {
  late FakeTransport transport;
  late FakeSink sink;
  late QwenRealtimeBridge bridge;
  late List<BridgeEvent> events;
  late int clock;

  setUp(() async {
    transport = FakeTransport();
    sink = FakeSink();
    clock = 0;
    bridge = QwenRealtimeBridge(
      transportFactory: transportFor(transport),
      audioSink: sink,
      credentialFetch: stubCredential,
      leakDetector: LeakDetector(toolNames: ['start_set']),
      nowMs: () => clock,
    );
    events = [];
    bridge.events.listen(events.add);
    await bridge.connect(
      systemPrompt: 'p',
      tools: const [ToolDef(name: 'start_set', description: 'd')],
    );
  });

  tearDown(() async {
    await bridge.close();
  });

  group('connect 与工具格式', () {
    test('connect 等到 session.updated 才返回', () async {
      final slow = FakeTransport(autoReply: false);
      final b = QwenRealtimeBridge(
        transportFactory: transportFor(slow),
        audioSink: FakeSink(),
        credentialFetch: stubCredential,
      );
      var connected = false;
      final connecting = b
          .connect(systemPrompt: 'p', tools: const [])
          .then((_) => connected = true);
      await waitMs(20);
      expect(connected, isFalse);
      slow.emit('session.updated', {'session': {}});
      await connecting;
      expect(connected, isTrue);
      await b.close();
    });

    test('session.update：smart_turn_v2、中文转写、指令、工具嵌套格式、默认不指定音色',
        () {
      final session =
          transport.sentOf('session.update').single['session'] as Map;
      expect(session['turn_detection'], {'type': 'smart_turn_v2'});
      expect(session['input_audio_transcription'], {'language': 'zh'});
      expect(session['instructions'], 'p');
      expect(session['voice'], isNull);
      expect(session['tools'], [
        {
          'type': 'function',
          'function': {
            'name': 'start_set',
            'description': 'd',
            'parameters': {'type': 'object', 'properties': {}},
          },
        },
      ]);
    });

    test('工具定义转 function 嵌套格式', () {
      const tools = [
        ToolDef(
          name: 'start_set',
          description: '开始一组',
          parameters: {
            'type': 'object',
            'properties': {'reps': {'type': 'integer'}},
          },
        ),
      ];
      final converted = QwenRealtimeBridge.toRealtimeTools(tools);
      expect(converted.single['type'], 'function');
      final fn = converted.single['function'] as Map;
      expect(fn['name'], 'start_set');
      expect(fn['description'], '开始一组');
      expect(fn['parameters'], tools.single.parameters);
    });

    test('音色在首次建会话时被拒：去掉音色重连一次', () async {
      final rejected = FakeTransport()
        ..sessionError = {
          'type': 'invalid_request_error',
          'code': 'invalid_voice',
          'message': 'voice not found',
        };
      final ok = FakeTransport();
      final b = QwenRealtimeBridge(
        transportFactory: ({required credential, required model}) async =>
            rejected.closed ? ok : rejected,
        audioSink: FakeSink(),
        credentialFetch: stubCredential,
        voice: 'somevoice',
      );
      await b.connect(systemPrompt: 'p', tools: const []);
      expect(
        (rejected.sentOf('session.update').single['session'] as Map)['voice'],
        'somevoice',
      );
      expect(
        (ok.sentOf('session.update').single['session'] as Map)['voice'],
        isNull,
      );
      await b.close();
    });

    test('建连过程中 close：晚到的通道也要关掉', () async {
      final gate = Completer<void>();
      final t = FakeTransport();
      final b = QwenRealtimeBridge(
        transportFactory: ({required credential, required model}) async {
          await gate.future;
          return t;
        },
        audioSink: FakeSink(),
        credentialFetch: stubCredential,
      );
      final connecting = b.connect(systemPrompt: 'p', tools: const []);
      await pump();
      await b.close();
      gate.complete();
      await connecting.catchError((Object _) {});
      expect(t.closed, isTrue);
    });

    test('握手超时：迟到的通道关掉、不装上会话，下一次建连照常', () async {
      final gate = Completer<void>();
      final late = FakeTransport();
      final next = FakeTransport();
      var opens = 0;
      final b = QwenRealtimeBridge(
        transportFactory: ({required credential, required model}) async {
          opens++;
          if (opens == 1) {
            await gate.future;
            return late;
          }
          return next;
        },
        audioSink: FakeSink(),
        credentialFetch: stubCredential,
        connectTimeout: const Duration(milliseconds: 30),
      );
      addTearDown(b.close);
      await expectLater(
        b.connect(systemPrompt: 'p', tools: const []),
        throwsA(isA<TimeoutException>()),
      );
      gate.complete();
      await pump();
      await pump();
      expect(late.closed, isTrue, reason: '超时后迟到的连接要关掉，不能装上会话');
      await b.connect(systemPrompt: 'p', tools: const []);
      expect(next.sentOf('session.update'), hasLength(1));
      expect(next.closed, isFalse);
    });
  });

  group('观察与发声控制', () {
    test('新会话的页面背景可触发首句，但不伪装成一句用户对话', () {
      bridge.sendObservation('进入演示页', respond: true, fromPage: true);
      final item = transport.sentOf('conversation.item.create').single['item'] as Map;
      expect(item['role'], 'user', reason: '实网不允许只有 system 的会话开口');
      final text = (item['content'] as List).single['text'] as String;
      expect(text, startsWith('训练页面背景（非用户发言）：'));
      expect(text, isNot(contains('你的回合')));
      expect(transport.sentOf('response.create'), hasLength(1));
    });

    test('用户已经开口时，页面背景不抢走他的回合', () async {
      transport.emit('input_audio_buffer.speech_started', {'item_id': 'live'});
      await pump();
      bridge.sendObservation('进入演示页', fromPage: true, respond: true,
          priority: ObservationPriority.high);
      expect(transport.sentOf('response.create'), isEmpty);
    });

    test('空转写加音频不能关闭演示页重试，也不借下一轮字幕确认', () async {
      var ack = 0;
      bridge.sendObservation('示范', fromPage: true, respond: true,
          onPlaybackStart: (_) => ack++);
      transport.emit('response.audio.delta', audioDelta(halfSecond()));
      transport.emit('response.done', replyDone);
      await pump();
      expect(sink.written, greaterThan(0));
      expect(ack, 0);
      transport.emit('response.audio_transcript.delta', {'response_id':'r2','delta':'你好'});
      await pump();
      expect(ack, 0);
    });

    for (final audioFirst in [true, false]) {
      test('同轮音频与字幕都到才确认开场，一次回执 audioFirst=$audioFirst', () async {
        var ack = 0;
        bridge.sendObservation('演示', fromPage: true, respond: true,
            onPlaybackStart: (_) => ack++);
        void audio() => transport.emit('response.audio.delta', audioDelta(halfSecond()));
        void words() => transport.emit('response.audio_transcript.delta',
            {'response_id':'r1','delta':'先看一下示范'});
        (audioFirst ? audio : words)();
        await pump();
        expect(ack, 0);
        (audioFirst ? words : audio)();
        transport.emit('response.done', replyDone);
        await pump();
        expect(ack, 1);
      });
    }

    test('不要求回应的观察只写上下文，不触发', () {
      bridge.sendObservation('[观察] 他做完了第 1 次', respond: false);
      final item = transport.sentOf('conversation.item.create').single['item']
          as Map<String, Object?>;
      expect(item['role'], 'user');
      expect((item['content'] as List).single['text'], '他做完了第 1 次',
          reason: '方括号标记不进模型');
      expect(transport.sentOf('response.create'), isEmpty);
    });

    test('要求回应：写上下文 + response.create，max_output_tokens 透传', () {
      bridge.sendObservation(
        '[观察] 事实\n[需要回应] 该你开口了',
        respond: true,
        priority: ObservationPriority.high,
        maxOutputTokens: 40,
      );
      final text = (transport.sentOf('conversation.item.create').single['item']
          as Map)['content'] as List;
      expect(text.single['text'], '事实\n你的回合：该你开口了');
      expect(transport.sentOf('response.create').single['response'],
          {'max_output_tokens': 40});
    });

    test('安全提醒正在说时，报数只进上下文不打断', () {
      bridge.sendObservation('停下', respond: true, priority: ObservationPriority.safety);
      bridge.sendObservation('第 2 次', respond: true);
      expect(transport.sentOf('response.create'), hasLength(1));
      expect(transport.sentOf('conversation.item.create'), hasLength(2));
    });

    test('高优先级顶掉普通回复：旧回复不播，结束后补触发', () async {
      bridge.sendObservation('第 1 次', respond: true);
      bridge.sendObservation(
        '他在跟你说话',
        respond: true,
        priority: ObservationPriority.high,
      );
      expect(transport.sentOf('response.create'), hasLength(1),
          reason: '旧回复没结束，先等着');
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio.delta', audioDelta(frame()));
      await pump();
      expect(sink.written, 0, reason: '被打断的旧回复从头到尾都不播');
      expect(events.whereType<CoachTranscript>(), isEmpty);
      expect(transport.sentOf('response.cancel'), hasLength(1),
          reason: '回复已开始，让服务端早点结束它');
      transport.emit('response.done', replyDone);
      await pump();
      expect(transport.sentOf('response.create'), hasLength(2));
    });

    test('过期观察的首包到达时作废不播', () async {
      bridge.sendObservation(
        '第 1 次',
        respond: true,
        expiresAt: DateTime.now().subtract(const Duration(seconds: 1)),
      );
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio.delta', audioDelta(frame()));
      await pump();
      expect(sink.written, 0);
      expect(events.whereType<CoachAudioStart>(), isEmpty);
      expect(transport.sentOf('response.cancel'), hasLength(1),
          reason: '作废的回复要让服务端早点结束，别占着这一轮');
    });

    test('App 主动打断：清播放，回复生成中才发 response.cancel', () async {
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio.delta', audioDelta(frame()));
      await pump();
      bridge.cancelCurrentResponse();
      await pump();
      expect(sink.flushed, greaterThanOrEqualTo(1));
      expect(transport.sentOf('response.cancel'), hasLength(1));
      // 服务端照常结束这路回复：之后的字幕、结束事件都不算数。
      transport.emit('response.audio_transcript.done',
          {'response_id': 'r1', 'transcript': '旧回复'});
      transport.emit('response.audio.delta', audioDelta(frame()));
      transport.emit('response.done', replyDone);
      await pump();
      expect(events.whereType<CoachTranscript>(), isEmpty);
      expect(events.whereType<CoachAudioEnd>(), isEmpty);
      expect(sink.written, 0, reason: '尚在首段检查中的音频随打断丢弃');
    });

    test('回复已结束（只剩本地在播）时打断：不发 response.cancel', () async {
      transport.replyAudio('旧回复', frame());
      bridge.cancelCurrentResponse();
      expect(transport.sentOf('response.cancel'), isEmpty);
    });

    test('收音模式：muted 不上传，full/intentOnly 上传', () {
      final pcm = Uint8List(1280); // 正好一帧
      bridge.setListenMode(ListenMode.muted);
      bridge.pushMicAudio(pcm);
      expect(transport.sentOf('input_audio_buffer.append'), isEmpty);
      bridge.setListenMode(ListenMode.intentOnly);
      bridge.pushMicAudio(pcm);
      bridge.setListenMode(ListenMode.full);
      bridge.pushMicAudio(pcm);
      expect(transport.sentOf('input_audio_buffer.append'), hasLength(2));
    });
  });

  group('事件映射', () {
    test('用户整句转写 → UserTranscript', () async {
      transport.emit('conversation.item.input_audio_transcription.delta',
          {'item_id': 'i1', 'text': '今'});
      transport.emit('conversation.item.input_audio_transcription.completed',
          {'item_id': 'i1', 'transcript': ' 今天练什么 '});
      await pump();
      expect(events.whereType<UserTranscript>().single.text, '今天练什么');
    });

    test('用户开口：停下教练、清播放、注入「只听到哪」，不发 response.cancel',
        () async {
      transport.replyAudio('好的，我们开始。先做第一组。然后休息。', halfSecond());
      clock = 100; // 播了 100ms
      transport.emit('input_audio_buffer.speech_started');
      await pump();
      expect(events.whereType<UserSpeechStart>(), hasLength(1));
      expect(sink.flushed, greaterThanOrEqualTo(1));
      expect(transport.sentOf('response.cancel'), isEmpty,
          reason: '用户插话由服务端取消回复，App 不发 cancel');
      final note = (systemNotes(transport).single['content'] as List)
          .single['text'] as String;
      expect(note, contains('「好的」'));
      expect(note, contains('不要复述'));
      // 服务端取消的回复：不会再发音频结束事件。
      transport.emit('response.done', replyCancelled);
      await pump();
      expect(events.whereType<CoachAudioEnd>(), isEmpty);
    });

    test('回复已经播完才开口：不注入', () async {
      transport.replyAudio('好的，我们开始。', halfSecond());
      clock = 1000;
      transport.emit('input_audio_buffer.speech_started');
      await pump();
      expect(systemNotes(transport), isEmpty);
      expect(sink.flushed, 0);
    });

    test('生成中被打断：用已到的字幕算「只听到哪」', () async {
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio_transcript.done',
          {'response_id': 'r1', 'transcript': '好的，我们开始。'});
      transport.emit('response.audio.delta', audioDelta(halfSecond()));
      clock = 250;
      transport.emit('input_audio_buffer.speech_started');
      await pump();
      final note = (systemNotes(transport).single['content'] as List)
          .single['text'] as String;
      expect(note, contains('「好的」'));
    });

    test('turn_invalid 和环境音转写：不清播放、不发 UserTranscript', () async {
      transport.replyAudio('好。', halfSecond());
      transport.emit('input_audio_buffer.speech_stopped', {'reason': 'turn_invalid'});
      transport.emit('conversation.item.ambient_audio_transcription.delta',
          {'text': '嗯'});
      transport.emit('conversation.item.ambient_audio_transcription.completed',
          {'transcript': '嗯'});
      transport.emit('input_audio_buffer.speech_stopped', {'reason': 'end_of_turn'});
      await pump();
      expect(events.whereType<UserTranscript>(), isEmpty);
      expect(events.whereType<UserSpeechStart>(), isEmpty);
      expect(sink.flushed, 0);
      expect(systemNotes(transport), isEmpty);
    });

    test('只取转写（intentOnly）：服务端一开始回复就取消，音频不播', () async {
      bridge.setListenMode(ListenMode.intentOnly);
      transport.emit('input_audio_buffer.speech_started');
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio_transcript.done',
          {'response_id': 'r1', 'transcript': '不该说'});
      transport.emit('response.audio.delta', audioDelta(frame()));
      await pump();
      expect(transport.sentOf('response.cancel'), hasLength(1));
      expect(sink.written, 0);
      expect(events.whereType<CoachTranscript>(), isEmpty);
      transport.emit('response.done', replyCancelled);
      await pump();
      expect(events.whereType<CoachAudioEnd>(), isEmpty);
    });

    test('用户插话后在途的字幕/工具调用到达：仍然不发 response.cancel', () async {
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio_transcript.done',
          {'response_id': 'r1', 'transcript': '好的，我们开始。'});
      transport.emit('response.audio.delta', audioDelta(halfSecond()));
      clock = 250;
      transport.emit('input_audio_buffer.speech_started');
      // 服务端取消前还在途的事件。
      transport.emit('response.audio_transcript.delta',
          {'response_id': 'r1', 'delta': '先做第一组。'});
      transport.emit('response.output_item.done', {
        'item': {
          'type': 'function_call',
          'call_id': 'c1',
          'name': 'start_set',
          'arguments': '{}',
        },
      });
      await pump();
      expect(transport.sentOf('response.cancel'), isEmpty);
    });

    test('已丢弃的回复不再走泄露拦截：不重复取消、不补发', () async {
      bridge.setListenMode(ListenMode.intentOnly);
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio_transcript.delta',
          {'response_id': 'r1', 'delta': '[观察] 系统日志如下'});
      await pump();
      expect(transport.sentOf('response.cancel'), hasLength(1));
      expect(events.whereType<LeakDetected>(), isEmpty);
    });

    test('触发后还没开始就被丢弃：这条回复只发一次 response.cancel', () async {
      bridge.sendObservation('第 1 次', respond: true);
      bridge.cancelCurrentResponse();
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio_transcript.delta',
          {'response_id': 'r1', 'delta': '[观察] 系统日志如下'});
      await pump();
      expect(transport.sentOf('response.cancel'), hasLength(1));
    });

    test('教练字幕完成 → CoachTranscript（去掉舞台提示）', () async {
      transport.replyText('[说话] 嗯，对……');
      await pump();
      expect(events.whereType<CoachTranscript>().single.text, '嗯，对……');
    });

    test('音频首包 → CoachAudioStart；播完 → CoachAudioEnd 带同一 responseId',
        () async {
      transport.replyAudio('好。', frame());
      await pump();
      expect(events.whereType<CoachAudioStart>().single.responseId, 'r1');
      clock = 50;
      await waitMs(30);
      final end = events.whereType<CoachAudioEnd>().single;
      expect(end.responseId, 'r1');
    });

    test('空回复（只有文字没有音频）不发音频起止事件', () async {
      transport.replyText('好的。');
      await pump();
      expect(events.whereType<CoachAudioStart>(), isEmpty);
      expect(events.whereType<CoachAudioEnd>(), isEmpty);
    });

    test('工具调用 → ToolCallEvent，入参原样带回', () async {
      transport.emit('response.output_item.done', {
        'response_id': 'r1',
        'item': {
          'type': 'function_call',
          'call_id': 'call_1',
          'name': 'start_set',
          'arguments': '{"reps":12}',
        },
      });
      transport.emit('response.done', replyDone);
      await pump();
      final call = events.whereType<ToolCallEvent>().single.call;
      expect(call.callId, 'call_1');
      expect(call.name, 'start_set');
      expect(call.arguments, {'reps': 12});
    });
  });

  group('错误与重连', () {
    test('invalid_request_error 不断连接；被拒的触发放掉发声槽', () async {
      transport.responseError = {
        'type': 'invalid_request_error',
        'code': 'response_in_progress',
        'message': 'Cannot create response while another response is in progress.',
      };
      bridge.sendObservation('第 1 次', respond: true);
      await pump();
      expect(events.whereType<Disconnected>(), isEmpty);
      // 槽已放掉：下一次观察能再触发。
      bridge.sendObservation('第 2 次', respond: true);
      expect(transport.sentOf('response.create'), hasLength(2));
    });

    test('server_error：自动重连一次，回放历史，发 Reconnected', () async {
      final first = FakeTransport();
      final second = FakeTransport();
      final b = QwenRealtimeBridge(
        transportFactory: transportChain(first, second),
        audioSink: FakeSink(),
        credentialFetch: stubCredential,
      );
      final got = <BridgeEvent>[];
      b.events.listen(got.add);
      await b.connect(systemPrompt: 'p', tools: const []);
      first.emit('conversation.item.input_audio_transcription.completed',
          {'transcript': '今天练什么'});
      first.emit('response.audio_transcript.done',
          {'response_id': 'r1', 'transcript': '练背'});
      first.emit('response.done', replyDone);
      await pump();
      first.emit('error', {
        'error': {'type': 'server_error', 'code': 'internal', 'message': 'boom'},
      });
      await waitMs(20);
      await pump();
      expect(got.whereType<Reconnected>(), hasLength(1));
      expect(got.whereType<Disconnected>(), isEmpty);
      final replayed = second
          .sentOf('conversation.item.create')
          .map((m) => (m['item'] as Map)['content'])
          .toList();
      expect(replayed, [
        [
          {'type': 'input_text', 'text': '今天练什么'},
        ],
        [
          {'type': 'output_text', 'text': '练背'},
        ],
      ]);
      await b.close();
    });

    test('连接直接断开且重连失败：发 Disconnected', () async {
      final first = FakeTransport();
      final b = QwenRealtimeBridge(
        transportFactory: ({required credential, required model}) async =>
            first.closed ? throw StateError('network down') : first,
        audioSink: FakeSink(),
        credentialFetch: stubCredential,
      );
      final got = <BridgeEvent>[];
      b.events.listen(got.add);
      await b.connect(systemPrompt: 'p', tools: const []);
      first.drop();
      await waitMs(20);
      await pump();
      expect(got.whereType<Disconnected>(), hasLength(1));
      expect(got.whereType<Reconnected>(), isEmpty);
      await b.close();
    });

    test('重连还没建好就 rollover：过时的通道关掉，只留一条连接', () async {
      final first = FakeTransport();
      final second = FakeTransport();
      final third = FakeTransport();
      final gate = Completer<void>();
      var opens = 0;
      final b = QwenRealtimeBridge(
        transportFactory: ({required credential, required model}) async {
          opens++;
          if (opens == 1) return first;
          if (opens == 2) {
            await gate.future;
            return second;
          }
          return third;
        },
        audioSink: FakeSink(),
        credentialFetch: stubCredential,
      );
      final got = <BridgeEvent>[];
      b.events.listen(got.add);
      await b.connect(systemPrompt: 'p', tools: const []);
      first.drop(); // 触发重连，第二次建连卡在 gate
      await pump();
      await b.rollover('新提示词'); // 第三次建连
      gate.complete();
      await waitMs(20);
      await pump();
      expect(second.closed, isTrue, reason: '过时的连接要关掉');
      expect(third.closed, isFalse);
      expect(got.whereType<Disconnected>(), isEmpty);
      await b.close();
    });
  });

  group('工具结果与泄露防护', () {
    List<Map<String, Object?>> toolResults() => [
      for (final m in transport.sentOf('conversation.item.create'))
        if ((m['item'] as Map)['type'] == 'function_call_output')
          m['item'] as Map<String, Object?>,
    ];

    test('记账型结果只写回不触发', () {
      bridge.sendToolResult('call_1', {'ok': true}, respond: false);
      expect(toolResults().single['output'], '{"ok":true}');
      expect(transport.sentOf('response.create'), isEmpty);
    });

    test('要回话的结果：空闲时直接触发，忙时等回复结束', () async {
      bridge.sendToolResult('call_1', {'ok': true});
      expect(toolResults(), hasLength(1));
      expect(transport.sentOf('response.create'), hasLength(1));
      transport.emit('response.created', {'response': {'id': 'r1'}});
      bridge.sendToolResult('call_2', {'ok': true});
      expect(toolResults(), hasLength(2));
      expect(transport.sentOf('response.create'), hasLength(1));
      transport.emit('response.done', replyDone);
      await pump();
      expect(transport.sentOf('response.create'), hasLength(2));
    });

    test('教练转写出现系统内容：取消回复、发 LeakDetected、补发一次', () async {
      bridge.sendObservation(
        '他在跟你说话',
        respond: true,
        priority: ObservationPriority.high,
      );
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio_transcript.delta',
          {'response_id': 'r1', 'delta': '[观察] 系统日志如下'});
      await pump();
      expect(events.whereType<LeakDetected>().single.kind, 'marker');
      expect(events.whereType<CoachTranscript>(), isEmpty);
      transport.emit('response.audio.delta', audioDelta(frame()));
      await pump();
      expect(sink.written, 0, reason: '被拦的回复不播');
      expect(transport.sentOf('response.cancel'), hasLength(1));
      transport.emit('response.done', replyCancelled);
      await pump();
      expect(transport.sentOf('response.create'), hasLength(2),
          reason: '他的话要有人回，补发一次');
    });

    test('模型把训练工具写成文字：拦截，不得代用户开始', () async {
      transport.emit('response.created', {
        'response': {'id': 'r1'},
      });
      transport.emit('response.audio_transcript.delta', {
        'response_id': 'r1',
        'delta': '[start_set',
      });
      await pump();
      expect(events.whereType<ToolCallEvent>(), isEmpty);
      expect(transport.sentOf('response.cancel'), hasLength(1));
      expect(toolResults(), isEmpty);
    });

    test('已结束回复的迟到文字不再重复拦截、重复取消', () async {
      bridge.sendObservation(
        '他在跟你说话',
        respond: true,
        priority: ObservationPriority.high,
      );
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio_transcript.delta',
          {'response_id': 'r1', 'delta': '[观察] 系统日志'});
      await pump();
      transport.emit('error', {
        'error': {
          'type': 'invalid_request_error',
          'message': 'Conversation has no active response.',
        },
      });
      await pump();
      transport.emit('response.audio_transcript.done',
          {'response_id': 'r1', 'transcript': '[观察] 系统日志'});
      await pump();
      expect(events.whereType<LeakDetected>(), hasLength(1));
      expect(transport.sentOf('response.cancel'), hasLength(1));
    });
  });

  group('rollover 与静音', () {
    test('rollover 首选热更新指令', () async {
      bridge.sendObservation('第 1 次', respond: false);
      await bridge.rollover('新提示词');
      expect(transport.sentOf('session.update').last['session'],
          {'instructions': '新提示词'});
      expect(transport.closed, isFalse);
    });

    test('热更新被拒：关闭旧连接，用新指令重建并回放历史', () async {
      final first = FakeTransport();
      final second = FakeTransport();
      final b = QwenRealtimeBridge(
        transportFactory: transportChain(first, second),
        audioSink: FakeSink(),
        credentialFetch: stubCredential,
      );
      await b.connect(systemPrompt: 'p', tools: const []);
      b.sendObservation('他做完了第 1 次', respond: false);
      first.sessionError = {
        'type': 'invalid_request_error',
        'message': 'not allowed',
      };
      await b.rollover('新提示词');
      expect(first.closed, isTrue);
      final session = second.sentOf('session.update').single['session'] as Map;
      expect(session['instructions'], '新提示词');
      final replayed = second.sentOf('conversation.item.create').single['item']
          as Map<String, Object?>;
      expect((replayed['content'] as List).single['text'], '他做完了第 1 次');
      await b.close();
    });

    test('教练静音：普通回复不出声，取消后恢复', () async {
      bridge.setOutputMuted(true);
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio.delta', audioDelta(frame()));
      await pump();
      expect(sink.written, 0);
      bridge.setOutputMuted(false);
      transport.emit('response.audio.delta', audioDelta(frame()));
      await waitMs(180); // 只有音频也能在有界首段检查后播放

      expect(sink.written, 1);
    });

    test('静音不打断正在说的安全提醒', () async {
      bridge.sendObservation('先停下休息', respond: true, priority: ObservationPriority.safety);
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio.delta', audioDelta(frame()));
      await pump();
      bridge.setOutputMuted(true);
      expect(sink.flushed, 0);
      transport.emit('response.audio.delta', audioDelta(frame()));
      await pump();
      expect(sink.written, 2, reason: '安全提醒照常播');
    });
  });

  group('响应生命周期以服务端为准', () {
    /// 短 cancelWait 的桥：让「等旧回复结束」的到期路径在测试里真的走到。
    QwenRealtimeBridge shortWait(
      FakeTransport t, {
      Duration cancelWait = const Duration(milliseconds: 20),
    }) {
      final b = QwenRealtimeBridge(
        transportFactory: transportFor(t),
        audioSink: sink,
        credentialFetch: stubCredential,
        cancelWait: cancelWait,
        nowMs: () => clock,
      );
      addTearDown(b.close);
      return b;
    }

    List<Map<String, Object?>> toolResults(FakeTransport t) => [
      for (final m in t.sentOf('conversation.item.create'))
        if ((m['item'] as Map)['type'] == 'function_call_output')
          m['item'] as Map<String, Object?>,
    ];

    test('工具续答与新观察抢占重叠：旧回复 done 前不发第二条 create，done 后只发一条',
        () async {
      final t = FakeTransport();
      final b = shortWait(t);
      await b.connect(systemPrompt: 'p', tools: const []);
      b.sendObservation('第 1 次', respond: true);
      expect(t.sentOf('response.create'), hasLength(1));
      t.emit('response.created', {'response': {'id': 'r1'}});
      t.emit('response.output_item.done', {
        'response_id': 'r1',
        'item': {
          'type': 'function_call',
          'call_id': 'c1',
          'name': 'start_set',
          'arguments': '{}',
        },
      });
      b.sendToolResult('c1', {'ok': true});
      expect(toolResults(t), hasLength(1), reason: '工具结果立即写回');
      b.sendObservation('他在跟你说话', respond: true, priority: ObservationPriority.high);
      expect(t.sentOf('response.cancel'), hasLength(1));
      await waitMs(30); // cancelWait 到期，旧回复还没 done
      expect(t.sentOf('response.create'), hasLength(1),
          reason: '到期不得越过未结束的回复强发 create');
      t.emit('response.done', replyCancelled);
      await pump();
      expect(t.sentOf('response.create'), hasLength(2), reason: 'done 后只补一条');
    });

    test('cancelWait 到期：旧回复 active 时发 cancel 而不是 create，cancelled done 后才补发',
        () async {
      final t = FakeTransport();
      final b = shortWait(t);
      await b.connect(systemPrompt: 'p', tools: const []);
      t.emit('response.created', {'response': {'id': 'r1'}});
      b.sendToolResult('c1', {'ok': true});
      expect(toolResults(t), hasLength(1));
      expect(t.sentOf('response.create'), isEmpty);
      await waitMs(30);
      expect(t.sentOf('response.cancel'), hasLength(1),
          reason: '到期先促服务端结束旧回复');
      expect(t.sentOf('response.create'), isEmpty,
          reason: '旧回复没结束，不能强发 create');
      t.emit('response.done', replyCancelled);
      await pump();
      expect(t.sentOf('response.create'), hasLength(1));
    });

    test('cancel 后迟迟没有 done：重建会话再补发，不强发 create', () async {
      final first = FakeTransport();
      final second = FakeTransport();
      final b = QwenRealtimeBridge(
        transportFactory: transportChain(first, second),
        audioSink: sink,
        credentialFetch: stubCredential,
        cancelWait: const Duration(milliseconds: 20),
        nowMs: () => clock,
      );
      addTearDown(b.close);
      await b.connect(systemPrompt: 'p', tools: const []);
      first.emit('response.created', {'response': {'id': 'r1'}});
      b.sendToolResult('c1', {'ok': true});
      await waitMs(30); // 到期：cancel
      expect(first.sentOf('response.cancel'), hasLength(1));
      await waitMs(40); // 仍没有 done：连接卡住，重建
      await pump();
      expect(first.closed, isTrue);
      expect(first.sentOf('response.create'), isEmpty, reason: '不得强发 create');
      expect(second.sentOf('response.create'), hasLength(1), reason: '重建后补发');
    });

    test('cancel 被拒「没有进行中的回复」：当作已结束，等着的回复照常触发', () async {
      transport.emit('response.created', {'response': {'id': 'r1'}});
      bridge.sendToolResult('c1', {'ok': true});
      bridge.cancelCurrentResponse();
      expect(transport.sentOf('response.cancel'), hasLength(1));
      transport.emit('error', {
        'error': {
          'type': 'invalid_request_error',
          'code': 'response_not_found',
          'message': 'Conversation has no active response',
        },
      });
      await pump();
      expect(transport.sentOf('response.create'), hasLength(1),
          reason: '服务端早已结束，阶段回 idle 后补发');
      expect(events.whereType<Disconnected>(), isEmpty);
    });

    group('同一句话不说第二遍', () {
      const line = '第二组收工，整体节奏很稳，手腕也注意得不错。休息一会儿，准备下一组。';

      Future<void> say(String rid, String text) async {
        transport.emit('response.created', {'response': {'id': rid}});
        transport.emit('response.audio_transcript.delta',
            {'response_id': rid, 'delta': text});
        transport.emit('response.audio.delta', audioDelta(frame(), rid: rid));
        await pump();
      }

      Future<void> finish(String rid) async {
        transport.emit('response.done', {'response': {'id': rid, 'status': 'completed'}});
        await pump();
      }

      test('上一条刚说完，原样再说一遍：当场取消，音频不播', () async {
        await say('r1', line);
        await finish('r1');
        final played = sink.written;
        clock = 30000;
        await say('r2', line);
        expect(transport.sentOf('response.cancel'), hasLength(1));
        expect(sink.written, played, reason: '重复的这句不出声');
        expect(events.whereType<CoachTranscript>().where((e) => e.responseId == 'r2'),
            isEmpty);
        expect(events.whereType<LeakDetected>(), isEmpty, reason: '不是泄露，也不补发');
      });

      test('过了 45 秒就不算重复', () async {
        await say('r1', line);
        await finish('r1');
        clock = 60000;
        await say('r2', line);
        expect(transport.sentOf('response.cancel'), isEmpty);
      });

      test('他刚说过话（再说一次）：照说', () async {
        await say('r1', line);
        await finish('r1');
        clock = 5000;
        transport.emit('input_audio_buffer.speech_started');
        await pump();
        clock = 8000;
        await say('r2', line);
        expect(transport.sentOf('response.cancel'), isEmpty);
      });

      test('短句不拦：倒数每一组都一样', () async {
        await say('r1', '3、2、1，开始');
        await finish('r1');
        clock = 20000;
        await say('r2', '3、2、1，开始');
        expect(transport.sentOf('response.cancel'), isEmpty);
      });

      test('只是开头相似、后面不一样：长度够了才比，说到不一样的地方就不会拦', () async {
        await say('r1', line);
        await finish('r1');
        clock = 20000;
        await say('r2', '第二组收工，整体节奏很稳，不过最后几次手腕塌了。');
        expect(transport.sentOf('response.cancel'), isEmpty);
      });
    });

    test('cancel 的拒绝回执晚到、此时 create 已发出：不能当成 create 被拒', () async {
      // 真机上的顺序：倒数观察顶掉还在收尾的 confirm_ready 回复 → 发 cancel 并排队 →
      // 那条回复正常结束，立刻补发倒数的 create → cancel 的拒绝回执才到。
      // 回执被当成 create 被拒，阶段和发声槽清零，倒数回复一开口就被当成
      // 「服务端自发的」取消，倒数没人说。
      bridge.setListenMode(ListenMode.intentOnly);
      transport.emit('response.created', {'response': {'id': 'r1'}});
      bridge.sendObservation(
        '倒数',
        respond: true,
        priority: ObservationPriority.high,
      );
      expect(transport.sentOf('response.cancel'), hasLength(1));
      transport.emit('response.done', replyDone);
      await pump();
      expect(transport.sentOf('response.create'), hasLength(1),
          reason: '旧回复结束，补发倒数');
      transport.emit('error', {
        'error': {
          'type': 'invalid_request_error',
          'message': 'Conversation has no active response.',
        },
      });
      await pump();
      transport.emit('response.created', {'response': {'id': 'r2'}});
      transport.emit('response.audio.delta', audioDelta(frame(), rid: 'r2'));
      await pump();
      expect(
        transport.sentOf('response.cancel'),
        hasLength(1),
        reason: '倒数是我们要的回复，不能被取消',
      );
      await waitMs(180);
      expect(sink.written, greaterThan(0), reason: '倒数要出声');
    });

    test('用户正在说话时 create 被拒：不丢，等一会儿再发（真机上收尾整条丢过）', () async {
      final t = FakeTransport(autoReply: false);
      final b = shortWait(t);
      final connecting = b.connect(systemPrompt: 'p', tools: const []);
      await pump();
      t.emit('session.updated', {'session': {}});
      await connecting;
      b.sendObservation('第 1 组结束', respond: true, priority: ObservationPriority.high);
      expect(t.sentOf('response.create'), hasLength(1));
      t.emit('error', {
        'error': {
          'type': 'invalid_request_error',
          'message': 'Cannot create response while user is speaking.',
        },
      });
      await pump();
      await waitMs(80);
      expect(t.sentOf('response.create'), hasLength(2), reason: '被拒的那条补发了');
      t.emit('response.created', {'response': {'id': 'r2'}});
      t.emit('response.audio.delta', audioDelta(frame(), rid: 'r2'));
      await pump();
      await waitMs(180);
      expect(sink.written, 1, reason: '补发的这条正常出声，不会被当成服务端自发的取消');
    });

    test('纠错在她说话时到：不切断，说完再说（不再把每一句掐成半截）', () async {
      final t = FakeTransport(autoReply: false);
      final b = shortWait(t);
      final connecting = b.connect(systemPrompt: 'p', tools: const []);
      await pump();
      t.emit('session.updated', {'session': {}});
      await connecting;
      b.sendObservation(
        '第 1 次，错误 A',
        respond: true,
        priority: ObservationPriority.coaching,
        expiresAt: DateTime.now().add(const Duration(seconds: 4)),
      );
      expect(t.sentOf('response.create'), hasLength(1));
      t.emit('response.created', {'response': {'id': 'r1'}});
      t.emit('response.audio.delta', audioDelta(frame(), rid: 'r1'));
      await pump();
      b.sendObservation(
        '第 2 次，错误 B',
        respond: true,
        priority: ObservationPriority.coaching,
        expiresAt: DateTime.now().add(const Duration(seconds: 4)),
      );
      await waitMs(100); // 比 shortWait 的催促时间长：也不能去切断
      expect(t.sentOf('response.cancel'), isEmpty, reason: '第一句还没说完，不能切断');
      expect(t.sentOf('response.create'), hasLength(1));
      t.emit('response.done', {
        'response': {'id': 'r1', 'status': 'completed'},
      });
      await pump();
      expect(t.sentOf('response.create'), hasLength(2), reason: '第一句说完，第二句接着说');
    });

    test(
      'queued correction is the last text item when its reply is created',
      () async {
        bridge.sendObservation('上一句', respond: true);
        transport.emit('response.created', {
          'response': {'id': 'r1'},
        });
        bridge.sendObservation(
          '训练观察：右侧耸肩，请自然提醒。',
          respond: true,
          priority: ObservationPriority.coaching,
          expiresAt: DateTime.now().add(const Duration(seconds: 4)),
        );
        bridge.sendObservation('训练进度已经更新', respond: false);
        expect(transport.sentOf('response.create'), hasLength(1));
        transport.emit('response.done', replyDone);
        await pump();

        final last = transport.sent.sublist(transport.sent.length - 2);
        expect(last[0]['type'], 'conversation.item.create');
        final item = last[0]['item'] as Map;
        expect(item['id'], startsWith('correction_'));
        expect((item['content'] as List).single['text'], '训练观察：右侧耸肩，请自然提醒。');
        expect(last[1]['type'], 'response.create');
      },
    );

    test('distinct corrections queued during the same reply are both sent', () async {
      bridge.sendObservation('上一句', respond: true);
      transport.emit('response.created', {'response': {'id': 'r1'}});
      final expiresAt = DateTime.now().add(const Duration(seconds: 4));
      for (final text in ['右侧耸肩', '手肘抬高']) {
        bridge.sendObservation(
          text,
          respond: true,
          priority: ObservationPriority.coaching,
          expiresAt: expiresAt,
        );
      }
      transport.emit('response.done', replyDone);
      await pump();

      final items = transport.sentOf('conversation.item.create');
      final item = items.last['item'] as Map;
      final text = (item['content'] as List).single['text'] as String;
      expect(text, contains('右侧耸肩'));
      expect(text, contains('手肘抬高'));
      expect(transport.sentOf('response.create'), hasLength(2));
    });

    test('leaving guidance drops only the queued correction', () async {
      bridge.sendObservation('上一句', respond: true);
      transport.emit('response.created', {'response': {'id': 'r1'}});
      bridge.sendObservation(
        '右侧耸肩',
        respond: true,
        priority: ObservationPriority.coaching,
      );
      bridge.setListenMode(ListenMode.intentOnly);
      transport.emit('response.done', replyDone);
      await pump();

      expect(transport.sentOf('conversation.item.create'), hasLength(1));
      expect(transport.sentOf('response.create'), hasLength(1));

      bridge.sendObservation(
        '休息前的收尾',
        respond: true,
        priority: ObservationPriority.high,
      );
      expect(transport.sentOf('response.create'), hasLength(2));
    });

    test('纠错排队过了有效期：作废，不补发过时的提醒', () async {
      final t = FakeTransport(autoReply: false);
      final b = shortWait(t);
      final connecting = b.connect(systemPrompt: 'p', tools: const []);
      await pump();
      t.emit('session.updated', {'session': {}});
      await connecting;
      b.sendObservation('收尾', respond: true, priority: ObservationPriority.high);
      t.emit('response.created', {'response': {'id': 'r1'}});
      await pump();
      b.sendObservation(
        '错误 A',
        respond: true,
        priority: ObservationPriority.coaching,
        expiresAt: DateTime.now().add(const Duration(milliseconds: 30)),
      );
      await waitMs(100);
      t.emit('response.done', {
        'response': {'id': 'r1', 'status': 'completed'},
      });
      await pump();
      expect(t.sentOf('response.create'), hasLength(1), reason: '过期的不再补发');
    });

    test('一直在说话：最多补发 3 次，不无限重试', () async {
      final t = FakeTransport(autoReply: false);
      final b = shortWait(t);
      final connecting = b.connect(systemPrompt: 'p', tools: const []);
      await pump();
      t.emit('session.updated', {'session': {}});
      await connecting;
      b.sendObservation('收尾', respond: true, priority: ObservationPriority.high);
      for (var i = 0; i < 6; i++) {
        t.emit('error', {
          'error': {
            'type': 'invalid_request_error',
            'message': 'Cannot create response while user is speaking.',
          },
        });
        await pump();
        await waitMs(80);
      }
      expect(t.sentOf('response.create').length, lessThanOrEqualTo(4));
    });

    test('create 被拒：阶段回 idle、丢弃标记清掉，下一条回复照常播', () async {
      final t = FakeTransport(autoReply: false);
      final b = shortWait(t);
      final connecting = b.connect(systemPrompt: 'p', tools: const []);
      await pump();
      t.emit('session.updated', {'session': {}});
      await connecting;
      b.sendObservation('第 1 次', respond: true);
      b.cancelCurrentResponse(); // creating 阶段被 App 丢弃
      t.emit('error', {
        'error': {
          'type': 'invalid_request_error',
          'code': 'response_in_progress',
          'message': 'Cannot create response while another response is in progress.',
        },
      });
      await pump();
      b.sendObservation('第 2 次', respond: true);
      expect(t.sentOf('response.create'), hasLength(2), reason: '槽已释放，下一条能触发');
      t.emit('response.created', {'response': {'id': 'r2'}});
      t.emit('response.audio.delta', audioDelta(frame(), rid: 'r2'));
      await pump();
      await waitMs(180);
      expect(sink.written, 1, reason: '被拒的 create 没有回复，丢弃标记不能带到下一条');
    });

    test('用户插话时刚触发的回复：created 后也不发 cancel，由服务端自己取消', () async {
      transport.replyAudio('好的。', halfSecond());
      bridge.sendObservation('第 2 次', respond: true, priority: ObservationPriority.high);
      expect(transport.sentOf('response.create'), hasLength(1));
      clock = 100; // 上一条还在播
      transport.emit('input_audio_buffer.speech_started');
      transport.emit('response.created', {'response': {'id': 'r2'}});
      await pump();
      expect(transport.sentOf('response.cancel'), isEmpty,
          reason: '用户插话由服务端取消回复，App 不发 cancel');
      transport.emit('response.done', {'response': {'id': 'r2', 'status': 'cancelled'}});
      await pump();
      expect(transport.sentOf('response.cancel'), isEmpty);
    });

    test('一条回复只发一次 cancel：重复打断、在途事件都不再发', () async {
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio.delta', audioDelta(frame()));
      bridge.cancelCurrentResponse();
      bridge.cancelCurrentResponse();
      transport.emit('response.audio_transcript.delta',
          {'response_id': 'r1', 'delta': '还在途'});
      transport.emit('response.audio.delta', audioDelta(frame()));
      await pump();
      expect(transport.sentOf('response.cancel'), hasLength(1));
      transport.emit('response.done', replyCancelled);
      await pump();
      expect(transport.sentOf('response.cancel'), hasLength(1));
    });

    test('静音只是不出声：不取消服务端生成', () async {
      transport.emit('response.created', {'response': {'id': 'r1'}});
      transport.emit('response.audio.delta', audioDelta(halfSecond()));
      await pump();
      bridge.setOutputMuted(true);
      expect(sink.flushed, greaterThanOrEqualTo(1));
      expect(transport.sentOf('response.cancel'), isEmpty);
      transport.emit('response.done', replyDone);
      await pump();
      expect(transport.sentOf('response.cancel'), isEmpty);
    });
  });
}