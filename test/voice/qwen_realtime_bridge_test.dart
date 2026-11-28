import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_lina/voice/realtime/audio_sink.dart';
import 'package:flutter_lina/voice/realtime/leak_detector.dart';
import 'package:flutter_lina/voice/realtime/qwen_realtime_bridge.dart';
import 'package:flutter_lina/voice/realtime/realtime_bridge.dart';
import 'package:flutter_lina/voice/realtime/realtime_transport.dart';
import 'package:flutter_lina/voice/realtime/voice_slot.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeTransport implements RealtimeTransport {
  final incoming = StreamController<String>();
  final sent = <Map<String, dynamic>>[];

  @override
  Stream<String> get messages => incoming.stream;

  @override
  void send(String json) => sent.add(jsonDecode(json) as Map<String, dynamic>);

  @override
  Future<void> close() async {}

  void push(Map<String, Object?> event) => incoming.add(jsonEncode(event));

  int count(String type) => sent.where((e) => e['type'] == type).length;
}

/// 写入时抛异常的通道：模拟 socket 已经关闭。
class ThrowingTransport extends FakeTransport {
  bool broken = false;
  int attempts = 0;

  @override
  void send(String json) {
    if (broken) {
      attempts++;
      throw StateError('socket closed');
    }
    super.send(json);
  }
}

class FakeSink implements AudioSink {
  int written = 0;
  int flushed = 0;

  @override
  void write(Uint8List pcm16) => written++;

  @override
  Future<void> flush() async => flushed++;
}

String pcm() => base64Encode(Uint8List.fromList([1, 2, 3, 4]));

Future<void> pump() => Future<void>.delayed(Duration.zero);

void main() {
  late FakeTransport transport;
  late FakeSink sink;
  late QwenRealtimeBridge bridge;
  late List<BridgeEvent> events;

  setUp(() async {
    transport = FakeTransport();
    sink = FakeSink();
    bridge = QwenRealtimeBridge(
      transportFactory: () async => transport,
      audioSink: sink,
      leakDetector: LeakDetector(toolNames: ['start_set']),
    );
    events = [];
    bridge.events.listen(events.add);
    await bridge.connect(
      systemPrompt: 'p',
      tools: const [ToolDef(name: 'start_set', description: 'd')],
    );
  });

  test('no voice is named by default: the server voice is used', () {
    // 真机：qwen-audio-3.1-realtime-flash 不认 Tina（Unsupported voice）。
    final session = transport.sent.first['session'] as Map;
    expect(session.containsKey('voice'), isFalse);
  });

  test('"default" leaves the server default voice', () async {
    final t = FakeTransport();
    final b = QwenRealtimeBridge(
      transportFactory: () async => t,
      audioSink: FakeSink(),
      voice: 'default',
    );
    await b.connect(systemPrompt: 'p', tools: const []);
    expect((t.sent.first['session'] as Map).containsKey('voice'), isFalse);
    await b.close();
  });

  test('a voice the server rejects falls back to the default voice', () async {
    final t = FakeTransport();
    final b = QwenRealtimeBridge(
      transportFactory: () async => t,
      audioSink: FakeSink(),
      voice: 'NoSuchVoice',
    );
    await b.connect(systemPrompt: 'p', tools: const []);
    t.push({
      'type': 'error',
      'error': {'code': 'invalid_value', 'message': 'voice not supported'},
    });
    await pump();
    final updates = t.sent.where((e) => e['type'] == 'session.update').toList();
    expect(updates, hasLength(2), reason: '去掉音色再配一次');
    expect((updates.last['session'] as Map).containsKey('voice'), isFalse);
    expect(
      (updates.last['session'] as Map).containsKey('turn_detection'),
      isFalse,
      reason: '服务端开始处理音频后不让再改 turn_detection，重发时不带',
    );
    await b.close();
  });

  test(
    'an error after the session is set up does not touch the voice',
    () async {
      transport.push({'type': 'session.updated'});
      await pump();
      transport.push({
        'type': 'error',
        'error': {'message': 'Conversation has no active response.'},
      });
      await pump();
      final updates = transport.sent.where(
        (e) => e['type'] == 'session.update',
      );
      expect(updates, hasLength(1));
    },
  );

  test('after a rejection, a reconnect keeps the default voice', () async {
    final transports = [FakeTransport(), FakeTransport()];
    var n = 0;
    final b = QwenRealtimeBridge(
      transportFactory: () async => transports[n++],
      audioSink: FakeSink(),
      voice: 'NoSuchVoice',
    );
    await b.connect(systemPrompt: 'p', tools: const []);
    transports[0].push({
      'type': 'error',
      'error': {'message': 'bad voice'},
    });
    await pump();
    await b.rollover('p2');
    final session = transports[1].sent.first['session'] as Map;
    expect(session.containsKey('voice'), isFalse);
    await b.close();
  });

  test('a chosen voice goes into the session config', () async {
    final t = FakeTransport();
    final b = QwenRealtimeBridge(
      transportFactory: () async => t,
      audioSink: FakeSink(),
      voice: 'Cherry',
    );
    await b.connect(systemPrompt: 'p', tools: const []);
    expect((t.sent.first['session'] as Map)['voice'], 'Cherry');
    await b.close();
  });

  test('connect sends session.update with tools and VAD off', () {
    final update = transport.sent.first;
    expect(update['type'], 'session.update');
    expect(update['session']['turn_detection'], isNull);
    expect(update['session']['tools'], hasLength(1));
  });

  test('respond=true triggers response.create explicitly', () {
    bridge.sendObservation('[观察] x', respond: true);
    expect(transport.count('response.create'), 1);
  });

  test('respond=false only adds context', () {
    bridge.sendObservation('[观察] x', respond: false);
    expect(transport.count('response.create'), 0);
    expect(transport.count('conversation.item.create'), 1);
  });

  test(
    'what he says to her cancels the current response, and is sent after it ends',
    () async {
      bridge.sendObservation('a', respond: true);
      transport.push({
        'type': 'response.created',
        'response': {'id': 'r1'},
      });
      await pump();
      bridge.sendObservation(
        'b',
        respond: true,
        priority: ObservationPriority.high,
      );
      expect(transport.count('response.cancel'), 1);
      expect(
        transport.count('response.create'),
        1,
        reason: '取消的那条还没结束，现在再 create 服务端会拒绝',
      );
      expect(sink.flushed, 1);
      transport.push({
        'type': 'response.done',
        'response': {'status': 'cancelled'},
      });
      await pump();
      expect(transport.count('response.create'), 2);
    },
  );

  test('a plain rep while she is speaking is only added as context', () {
    bridge.sendObservation('手肘放低一点', respond: true);
    bridge.sendObservation('第8次', respond: true);
    expect(transport.count('response.cancel'), 0, reason: '不切断她正在说的话');
    expect(transport.count('response.create'), 1);
    final items = transport.sent
        .where((e) => e['type'] == 'conversation.item.create')
        .toList();
    expect(items, hasLength(2), reason: '这一下的事实还是进了上下文');
    expect(sink.flushed, 0);
  });

  test('safety speech is not interrupted by counting', () {
    bridge.sendObservation(
      '疼',
      respond: true,
      priority: ObservationPriority.safety,
    );
    bridge.sendObservation('七', respond: true);
    expect(transport.count('response.cancel'), 0);
    expect(transport.count('response.create'), 1);
  });

  test('audio is written and latency recorded', () async {
    bridge.sendObservation('七', respond: true);
    transport.push({'type': 'response.audio.delta', 'delta': pcm()});
    await pump();
    expect(sink.written, 1);
    expect(bridge.latency.records.last.t4, isNotNull);
    expect(events.whereType<CoachAudioStart>(), hasLength(1));
  });

  test('expired observation is cancelled and not played', () async {
    bridge.sendObservation(
      '七',
      respond: true,
      expiresAt: DateTime.now().subtract(const Duration(seconds: 1)),
    );
    transport.push({'type': 'response.audio.delta', 'delta': pcm()});
    await pump();
    expect(sink.written, 0);
    expect(transport.count('response.cancel'), 1);
    expect(bridge.latency.records.last.expired, isTrue);
  });

  test('leaked transcript cancels speech and is not forwarded', () async {
    bridge.sendObservation('七', respond: true);
    transport.push({'type': 'response.audio.delta', 'delta': pcm()});
    transport.push({
      'type': 'response.audio_transcript.delta',
      'delta': '[观察] 第7次',
    });
    await pump();
    transport.push({'type': 'response.audio.delta', 'delta': pcm()});
    transport.push({'type': 'response.done'});
    await pump();
    expect(events.whereType<LeakDetected>(), hasLength(1));
    expect(events.whereType<CoachTranscript>(), isEmpty);
    expect(transport.count('response.cancel'), 1);
    expect(sink.written, 1); // 泄露后的音频不再写入
  });

  test('tool call event is parsed', () async {
    transport.push({
      'type': 'response.function_call_arguments.done',
      'call_id': 'c1',
      'name': 'start_set',
      'arguments': '{"a":1}',
    });
    await pump();
    final call = events.whereType<ToolCallEvent>().single.call;
    expect(call.callId, 'c1');
    expect(call.name, 'start_set');
    expect(call.arguments['a'], 1);
  });

  test('cancelled response.done does not release the new request', () async {
    bridge.sendObservation('a', respond: true);
    bridge.sendObservation('b', respond: true); // 取消 a，占用槽
    transport.push({
      'type': 'response.done',
      'response': {'status': 'cancelled'},
    });
    await pump();
    // b 的音频仍然应该被播放。
    transport.push({'type': 'response.audio.delta', 'delta': pcm()});
    await pump();
    expect(sink.written, 1);
    expect(events.whereType<CoachAudioEnd>(), isEmpty);
  });

  group('the voice channel never wedges and never talks over itself', () {
    test('a reply the server refuses frees the slot at once', () async {
      bridge.sendObservation('第7次', respond: true);
      // 服务端没有开始生成就报错（已有回复在进行 / 限流）：这一条永远不会有 response.done。
      transport.push({
        'type': 'error',
        'error': {'code': 'invalid_value', 'message': 'busy'},
      });
      await pump();
      final before = transport.count('response.create');
      bridge.sendObservation('第8次', respond: true);
      expect(
        transport.count('response.create'),
        before + 1,
        reason: '槽已经放掉，下一下照常发，不用干等 8 秒',
      );
    });

    test(
      'an error while a reply is really being spoken keeps its slot',
      () async {
        bridge.sendObservation('第7次', respond: true);
        transport.push({
          'type': 'response.created',
          'response': {'id': 'r1'},
        });
        await pump();
        transport.push({
          'type': 'error',
          'error': {'message': 'Conversation has no active response.'},
        });
        await pump();
        final before = transport.count('response.create');
        bridge.sendObservation('第8次', respond: true);
        expect(transport.count('response.create'), before, reason: '她还在说，不抢');
      },
    );

    test(
      'a plain rep waits while earlier speech is still playing out',
      () async {
        final clock = [0];
        final t = FakeTransport();
        final b = QwenRealtimeBridge(
          transportFactory: () async => t,
          audioSink: FakeSink(),
          nowMs: () => clock[0],
        );
        await b.connect(systemPrompt: 'p', tools: const []);
        b.sendObservation('第5次', respond: true);
        t.push({
          'type': 'response.created',
          'response': {'id': 'r1'},
        });
        // 服务端几十倍实时地发来 3 秒的音频（24kHz 16 位：每毫秒 48 字节）。
        t.push({
          'type': 'response.audio.delta',
          'delta': base64Encode(Uint8List(3000 * 48)),
        });
        t.push({
          'type': 'response.done',
          'response': {'status': 'completed'},
        });
        await pump();
        final before = t.count('response.create');
        clock[0] = 1000; // 生成早结束了，手机上还有 2 秒要播
        b.sendObservation('第6次', respond: true);
        expect(t.count('response.create'), before, reason: '不排在她的话后面叠延迟');
        clock[0] = 3500; // 播完了
        b.sendObservation('第7次', respond: true);
        expect(t.count('response.create'), before + 1);
        await b.close();
      },
    );

    test(
      'a late first packet is cancelled without flushing earlier speech',
      () async {
        final sink5 = FakeSink();
        final t = FakeTransport();
        final b = QwenRealtimeBridge(
          transportFactory: () async => t,
          audioSink: sink5,
        );
        await b.connect(systemPrompt: 'p', tools: const []);
        b.sendObservation(
          '第7次',
          respond: true,
          expiresAt: DateTime.now().subtract(const Duration(seconds: 1)),
        );
        t.push({'type': 'response.audio.delta', 'delta': pcm()});
        await pump();
        expect(t.count('response.cancel'), 1);
        expect(sink5.flushed, 0, reason: '播放器里是上一句，不能连它一起掐断');
        await b.close();
      },
    );

    test(
      'a plain rep is sent at normal priority, the whole no-cut design rests on it',
      () async {
        final slot = VoiceSlot();
        // 平常的一下和他说话（high）的关系：前者不抢后者，后者抢前者。
        slot.acquire(
          SlotRequest(
            id: 1,
            priority: ObservationPriority.high,
            createdAt: DateTime(2026),
          ),
        );
        expect(
          slot.canPreempt(
            SlotRequest(
              id: 2,
              priority: ObservationPriority.normal,
              createdAt: DateTime(2026),
            ),
          ),
          isFalse,
        );
      },
    );
  });

  group('a tool result waits for the reply that asked for it', () {
    // 真机实测：调用工具的那条回复还没 response.done 时马上发 response.create，
    // 服务端报 “Cannot create response while another response is in progress”，
    // 这次回复丢了，发声槽还被占着。
    test(
      'while the reply is still going, the follow-up is held back',
      () async {
        bridge.sendObservation('他说暂停', respond: true);
        transport.push({
          'type': 'response.created',
          'response': {'id': 'r1'},
        });
        await pump();
        final before = transport.count('response.create');

        bridge.sendToolResult('c1', {'ok': true});
        expect(
          transport.count('response.create'),
          before,
          reason: '那条回复还没结束，不能再发 response.create',
        );
        expect(
          transport.sent.last['item']['type'],
          'function_call_output',
          reason: '但工具结果本身要先交给服务端',
        );

        transport.push({
          'type': 'response.done',
          'response': {'status': 'completed'},
        });
        await pump();
        expect(
          transport.count('response.create'),
          before + 1,
          reason: '结束以后才让教练接着说',
        );
      },
    );

    test('with nothing going on, it is sent at once', () {
      bridge.sendToolResult('c1', {'ok': true});
      expect(transport.count('response.create'), 1);
    });

    test('a silent result never asks for a reply, even later', () async {
      bridge.sendObservation('七', respond: true);
      transport.push({
        'type': 'response.created',
        'response': {'id': 'r1'},
      });
      await pump();
      final before = transport.count('response.create');
      bridge.sendToolResult('c1', {'ok': true}, respond: false);
      transport.push({
        'type': 'response.done',
        'response': {'status': 'completed'},
      });
      await pump();
      expect(transport.count('response.create'), before);
    });

    test('it is sent once, even if the old reply ends twice', () async {
      bridge.sendObservation('八', respond: true);
      transport.push({
        'type': 'response.created',
        'response': {'id': 'r1'},
      });
      await pump();
      final before = transport.count('response.create');
      bridge.sendToolResult('c1', {'ok': true});
      for (var i = 0; i < 2; i++) {
        transport.push({
          'type': 'response.done',
          'response': {'status': 'completed'},
        });
      }
      await pump();
      expect(transport.count('response.create'), before + 1);
    });

    test('the wait is forgotten after a reconnect', () async {
      final transports = [FakeTransport(), FakeTransport()];
      var n = 0;
      final b = QwenRealtimeBridge(
        transportFactory: () async => transports[n++],
        audioSink: FakeSink(),
      );
      await b.connect(systemPrompt: 'p', tools: const []);
      b.sendObservation('七', respond: true);
      transports[0].push({
        'type': 'response.created',
        'response': {'id': 'r1'},
      });
      await pump();
      b.sendToolResult('c1', {'ok': true});
      await b.rollover('p2');
      // 旧连接上的回复永远等不到结束了：新连接不能带着它的“等待”。
      b.sendToolResult('c2', {'ok': true});
      expect(
        transports[1].count('response.create'),
        1,
        reason: '新连接上没有进行中的回复，直接发',
      );
      await b.close();
    });
  });

  test('tool result is followed by response.create', () {
    bridge.sendToolResult('c1', {'ok': true});
    expect(transport.count('response.create'), 1);
    final output = transport.sent.firstWhere(
      (e) => e['type'] == 'conversation.item.create',
    );
    expect(output['item']['type'], 'function_call_output');
    expect(output['item']['call_id'], 'c1');
  });

  test(
    'the training bridge keeps server VAD off, the call bridge turns it on',
    () async {
      expect(transport.sent.first['session']['turn_detection'], isNull);

      final t2 = FakeTransport();
      final callBridge = QwenRealtimeBridge(
        transportFactory: () async => t2,
        audioSink: FakeSink(),
        serverVad: true,
      );
      await callBridge.connect(systemPrompt: 'p', tools: const []);
      final vad = t2.sent.first['session']['turn_detection'] as Map;
      expect(vad['type'], 'server_vad');
      expect(vad['silence_duration_ms'], greaterThan(0));
      await callBridge.close();
    },
  );

  test(
    'speech start from the server is surfaced so a call can track silence',
    () async {
      transport.push({'type': 'input_audio_buffer.speech_started'});
      await pump();
      expect(events.whereType<UserSpeechStart>(), hasLength(1));
    },
  );

  test('muted mode drops mic audio', () {
    bridge.setListenMode(ListenMode.muted);
    bridge.pushMicAudio(Uint8List(4));
    expect(transport.count('input_audio_buffer.append'), 0);
  });

  group('call mode (server VAD)', () {
    late FakeTransport t2;
    late FakeSink sink2;
    late QwenRealtimeBridge call;
    late List<BridgeEvent> ev;

    setUp(() async {
      t2 = FakeTransport();
      sink2 = FakeSink();
      call = QwenRealtimeBridge(
        transportFactory: () async => t2,
        audioSink: sink2,
        serverVad: true,
      );
      ev = [];
      call.events.listen(ev.add);
      await call.connect(systemPrompt: 'p', tools: const []);
    });

    void serverReplies([String id = 'r1']) {
      t2.push({
        'type': 'response.created',
        'response': {'id': id},
      });
      t2.push({
        'type': 'response.audio.delta',
        'response_id': id,
        'delta': pcm(),
      });
    }

    test('a reply the server starts by itself is played', () async {
      t2.push({'type': 'input_audio_buffer.speech_started'});
      serverReplies();
      await pump();
      expect(sink2.written, 1);
      expect(ev.whereType<CoachAudioStart>(), hasLength(1));
      t2.push({
        'type': 'response.done',
        'response': {'status': 'completed'},
      });
      await pump();
      expect(
        ev.whereType<CoachAudioEnd>(),
        hasLength(1),
        reason: '说完要发结束事件，否则静默计时不会重新开始',
      );
    });

    test('after it ends, the next server reply is played again', () async {
      serverReplies('r1');
      t2.push({
        'type': 'response.done',
        'response': {'status': 'completed'},
      });
      serverReplies('r2');
      await pump();
      expect(sink2.written, 2);
    });

    test('a reply we asked for is not adopted a second time', () async {
      call.sendObservation('x', respond: true);
      t2.push({
        'type': 'response.created',
        'response': {'id': 'r1'},
      });
      t2.push({'type': 'response.audio.delta', 'delta': pcm()});
      await pump();
      expect(sink2.written, 1);
      // 槽里的请求被正常释放，下一条服务端回复仍能播放。
      t2.push({
        'type': 'response.done',
        'response': {'status': 'completed'},
      });
      serverReplies('r2');
      await pump();
      expect(sink2.written, 2);
    });

    test(
      'the user speaking while the coach talks stops her and clears the queue',
      () async {
        serverReplies();
        await pump();
        expect(sink2.written, 1);
        final before = sink2.flushed;
        t2.push({'type': 'input_audio_buffer.speech_started'});
        await pump();
        expect(t2.count('response.cancel'), 1);
        expect(sink2.flushed, before + 1, reason: '手机端已经积压的音频必须清掉');
        // 服务端确认取消之前还会到的音频包，不能再播。
        t2.push({
          'type': 'response.audio.delta',
          'response_id': 'r1',
          'delta': pcm(),
        });
        await pump();
        expect(sink2.written, 1);
      },
    );

    test(
      'speaking while nothing is playing does not cancel anything',
      () async {
        t2.push({'type': 'input_audio_buffer.speech_started'});
        await pump();
        expect(t2.count('response.cancel'), 0);
        expect(sink2.flushed, 0);
      },
    );

    test('a safety reminder is not cut off when the user speaks', () async {
      call.sendObservation(
        '疼',
        respond: true,
        priority: ObservationPriority.safety,
      );
      t2.push({
        'type': 'response.created',
        'response': {'id': 'r1'},
      });
      t2.push({'type': 'response.audio.delta', 'delta': pcm()});
      await pump();
      t2.push({'type': 'input_audio_buffer.speech_started'});
      await pump();
      expect(t2.count('response.cancel'), 0);
    });

    test(
      'after being interrupted, the reply to what the user said is played',
      () async {
        serverReplies('r1');
        await pump();
        t2.push({'type': 'input_audio_buffer.speech_started'});
        t2.push({
          'type': 'response.done',
          'response': {'status': 'cancelled'},
        });
        serverReplies('r2');
        await pump();
        expect(sink2.written, 2);
      },
    );
  });

  group('training mode never takes over a reply it did not ask for', () {
    test(
      'a stray response is not played, and speech start does not cancel',
      () async {
        transport.push({
          'type': 'response.created',
          'response': {'id': 'x'},
        });
        transport.push({
          'type': 'response.audio.delta',
          'response_id': 'x',
          'delta': pcm(),
        });
        await pump();
        expect(sink.written, 0);
        transport.push({
          'type': 'response.done',
          'response': {'status': 'completed'},
        });
        await pump();

        bridge.sendObservation('七', respond: true);
        transport.push({'type': 'response.audio.delta', 'delta': pcm()});
        await pump();
        expect(sink.written, 1);
        transport.push({'type': 'input_audio_buffer.speech_started'});
        await pump();
        expect(transport.count('response.cancel'), 0, reason: '训练中用户出声不能打断报数');
      },
    );
  });

  group('call audio timing and echo', () {
    late FakeTransport t3;
    late FakeSink s3;
    var clock = 0;
    late List<BridgeEvent> ev;

    Future<QwenRealtimeBridge> callBridge({bool halfDuplex = false}) async {
      t3 = FakeTransport();
      s3 = FakeSink();
      clock = 0;
      ev = [];
      final b = QwenRealtimeBridge(
        transportFactory: () async => t3,
        audioSink: s3,
        serverVad: true,
        halfDuplex: halfDuplex,
        nowMs: () => clock,
      );
      b.events.listen(ev.add);
      await b.connect(systemPrompt: 'p', tools: const []);
      return b;
    }

    // 24kHz 16 位单声道：1 秒 = 48000 字节。
    String seconds(double s) => base64Encode(Uint8List((48000 * s).round()));

    test(
      '"finished speaking" waits until the audio has actually played',
      () async {
        final b = await callBridge();
        t3.push({'type': 'response.created'});
        t3.push({'type': 'response.audio.delta', 'delta': seconds(2)});
        t3.push({
          'type': 'response.done',
          'response': {'status': 'completed'},
        });
        await pump();
        expect(
          ev.whereType<CoachAudioEnd>(),
          isEmpty,
          reason: '服务端发完了，手机还要再播 2 秒',
        );
        await Future<void>.delayed(const Duration(milliseconds: 2100));
        expect(ev.whereType<CoachAudioEnd>(), hasLength(1));
        await b.close();
      },
    );

    test('the training bridge keeps the old timing', () async {
      transport.push({'type': 'response.audio.delta', 'delta': seconds(2)});
      bridge.sendObservation('七', respond: true);
      transport.push({'type': 'response.audio.delta', 'delta': seconds(2)});
      transport.push({'type': 'response.done'});
      await pump();
      expect(events.whereType<CoachAudioEnd>(), hasLength(1));
    });

    test(
      'by default the mic keeps flowing while she talks, so he can interrupt',
      () async {
        final b = await callBridge();
        t3.push({'type': 'response.created'});
        t3.push({'type': 'response.audio.delta', 'delta': seconds(3)});
        await pump();
        b.pushMicAudio(Uint8List(320));
        expect(t3.count('input_audio_buffer.append'), 1);
        await b.close();
      },
    );

    test(
      'half-duplex fallback holds the mic while she is audible, then resumes',
      () async {
        final b = await callBridge(halfDuplex: true);
        t3.push({'type': 'response.created'});
        t3.push({'type': 'response.audio.delta', 'delta': seconds(1)});
        await pump();
        b.pushMicAudio(Uint8List(320));
        expect(t3.count('input_audio_buffer.append'), 0, reason: '她的声音还在播');
        clock = 1300; // 播完 1 秒，再过 0.3 秒，还在余音里
        b.pushMicAudio(Uint8List(320));
        expect(t3.count('input_audio_buffer.append'), 0);
        clock = 1500; // 过了余音
        b.pushMicAudio(Uint8List(320));
        expect(t3.count('input_audio_buffer.append'), 1);
        await b.close();
      },
    );

    test('back-to-back chunks add up, they do not overlap', () async {
      final b = await callBridge(halfDuplex: true);
      t3.push({'type': 'response.created'});
      t3.push({'type': 'response.audio.delta', 'delta': seconds(1)});
      t3.push({'type': 'response.audio.delta', 'delta': seconds(1)});
      await pump();
      clock = 2300;
      b.pushMicAudio(Uint8List(320));
      expect(t3.count('input_audio_buffer.append'), 0, reason: '两段一共 2 秒');
      clock = 2500;
      b.pushMicAudio(Uint8List(320));
      expect(t3.count('input_audio_buffer.append'), 1);
      await b.close();
    });

    test('cancelling her reply reopens the mic at once', () async {
      final b = await callBridge(halfDuplex: true);
      t3.push({'type': 'response.created'});
      t3.push({'type': 'response.audio.delta', 'delta': seconds(5)});
      await pump();
      b.cancelCurrentResponse();
      b.pushMicAudio(Uint8List(320));
      expect(t3.count('input_audio_buffer.append'), 1);
      await b.close();
    });
  });

  group('stage cues the model makes up', () {
    test('bracketed cues are removed, normal text kept', () {
      expect(stripStageCues('[说话] 嗯，对，挂断后就会生效。'), '嗯，对，挂断后就会生效。');
      expect(stripStageCues('好嘞（笑）那待会儿见'), '好嘞那待会儿见');
      expect(stripStageCues('【停顿】拜拜'), '拜拜');
      expect(stripStageCues('今天练胸，大概 34 分钟'), '今天练胸，大概 34 分钟');
    });

    test('a long bracket is not treated as a cue', () {
      const long = '（这一段比较长的括号说明不是舞台提示）';
      expect(stripStageCues(long), long);
    });

    test(
      'a server-started reply that leaked is redone once per user turn',
      () async {
        final t2 = FakeTransport();
        final ev = <BridgeEvent>[];
        final b = QwenRealtimeBridge(
          transportFactory: () async => t2,
          audioSink: FakeSink(),
          serverVad: true,
        );
        b.events.listen(ev.add);
        await b.connect(systemPrompt: 'p', tools: const []);
        void leak() {
          t2.push({
            'type': 'response.created',
            'response': {'id': 'r'},
          });
          t2.push({
            'type': 'response.audio_transcript.delta',
            'delta': '[观察] 他刚',
          });
        }

        t2.push({'type': 'input_audio_buffer.speech_started'});
        leak();
        await pump();
        expect(ev.whereType<LeakDetected>(), hasLength(1));
        expect(t2.count('response.create'), 0, reason: '取消的这条还没结束，不能马上再要一条');
        t2.push({
          'type': 'response.done',
          'response': {'status': 'cancelled'},
        });
        await pump();
        expect(t2.count('response.create'), 1, reason: '他的话没人回，补一条');

        // 补的这条又泄露：同一句话不再补第二次。
        leak();
        await pump();
        t2.push({
          'type': 'response.done',
          'response': {'status': 'cancelled'},
        });
        await pump();
        expect(t2.count('response.create'), 1);

        // 他再开口说话，又有一次补的机会。
        t2.push({'type': 'input_audio_buffer.speech_started'});
        leak();
        await pump();
        t2.push({
          'type': 'response.done',
          'response': {'status': 'cancelled'},
        });
        await pump();
        expect(t2.count('response.create'), 2);
      },
    );

    test('the coach transcript never carries the cue', () async {
      final t4 = FakeTransport();
      final ev = <BridgeEvent>[];
      final b = QwenRealtimeBridge(
        transportFactory: () async => t4,
        audioSink: FakeSink(),
        serverVad: true,
      );
      b.events.listen(ev.add);
      await b.connect(systemPrompt: 'p', tools: const []);
      t4.push({'type': 'response.created'});
      t4.push({'type': 'response.audio.delta', 'delta': pcm()});
      t4.push({
        'type': 'response.audio_transcript.delta',
        'delta': '[说话] 嗯，好，拜拜！',
      });
      t4.push({
        'type': 'response.done',
        'response': {'status': 'completed'},
      });
      await pump();
      expect(ev.whereType<CoachTranscript>().single.text, '嗯，好，拜拜！');
      expect(ev.whereType<LeakDetected>(), isEmpty, reason: '不要因此掐掉她的结束语');
      await b.close();
    });
  });

  // 一段固定音量的 PCM16（100ms @16k）。
  Uint8List tone(int level) {
    final b = ByteData(3200);
    for (var i = 0; i < 1600; i++) {
      b.setInt16(i * 2, i.isEven ? level : -level, Endian.little);
    }
    return b.buffer.asUint8List();
  }

  group('training page hears him', () {
    // 训练页关了服务端 VAD，以前音频只追加不提交，他说什么教练都听不到。
    test(
      'a spoken sentence is committed for transcription, without asking her to reply',
      () async {
        var clock = 0;
        final t5 = FakeTransport();
        final b = QwenRealtimeBridge(
          transportFactory: () async => t5,
          audioSink: FakeSink(),
          nowMs: () => clock,
        );
        await b.connect(systemPrompt: 'p', tools: const []);
        for (var i = 0; i < 8; i++) {
          b.pushMicAudio(tone(3000));
          clock += 100;
        }
        for (var i = 0; i < 7; i++) {
          b.pushMicAudio(tone(0));
          clock += 100;
        }
        expect(t5.count('input_audio_buffer.commit'), 1);
        expect(t5.count('response.create'), 0, reason: '什么时候开口由教练会话决定');
        await b.close();
      },
    );

    test('a short bang is not speech', () async {
      var clock = 0;
      final t5 = FakeTransport();
      final b = QwenRealtimeBridge(
        transportFactory: () async => t5,
        audioSink: FakeSink(),
        nowMs: () => clock,
      );
      await b.connect(systemPrompt: 'p', tools: const []);
      b.pushMicAudio(tone(6000));
      clock += 100;
      for (var i = 0; i < 8; i++) {
        b.pushMicAudio(tone(0));
        clock += 100;
      }
      expect(t5.count('input_audio_buffer.commit'), 0);
      expect(t5.count('input_audio_buffer.clear'), 1);
      await b.close();
    });

    test('quiet background never commits', () async {
      var clock = 0;
      final t5 = FakeTransport();
      final b = QwenRealtimeBridge(
        transportFactory: () async => t5,
        audioSink: FakeSink(),
        nowMs: () => clock,
      );
      await b.connect(systemPrompt: 'p', tools: const []);
      for (var i = 0; i < 30; i++) {
        b.pushMicAudio(tone(400));
        clock += 100;
      }
      expect(t5.count('input_audio_buffer.commit'), 0);
      await b.close();
    });
  });

  group('a one-word complaint is still heard', () {
    test('a word of about 300 ms is committed, not thrown away', () async {
      var clock = 0;
      final t = FakeTransport();
      final b = QwenRealtimeBridge(
        transportFactory: () async => t,
        audioSink: FakeSink(),
        nowMs: () => clock,
      );
      await b.connect(systemPrompt: 'p', tools: const []);
      // 「疼」：三片 100ms 的响声，之后安静。
      for (var i = 0; i < 3; i++) {
        b.pushMicAudio(tone(3000));
        clock += 100;
      }
      for (var i = 0; i < 8; i++) {
        b.pushMicAudio(tone(0));
        clock += 100;
      }
      expect(t.count('input_audio_buffer.commit'), 1);
      expect(t.count('input_audio_buffer.clear'), 0);
      await b.close();
    });

    test('the duration does not depend on how long each chunk is', () async {
      // 真机上每片可能不是 100ms。20ms 一片，十三片响声（260ms）要算一句。
      // 旧算法少算一片，只有 240ms，会被当成一声响动扔掉。
      var clock = 0;
      final t = FakeTransport();
      final b = QwenRealtimeBridge(
        transportFactory: () async => t,
        audioSink: FakeSink(),
        nowMs: () => clock,
      );
      await b.connect(systemPrompt: 'p', tools: const []);
      Uint8List small(int level) {
        final d = ByteData(640); // 20ms
        for (var i = 0; i < 320; i++) {
          d.setInt16(i * 2, i.isEven ? level : -level, Endian.little);
        }
        return d.buffer.asUint8List();
      }

      for (var i = 0; i < 13; i++) {
        b.pushMicAudio(small(3000));
        clock += 20;
      }
      for (var i = 0; i < 40; i++) {
        b.pushMicAudio(small(0));
        clock += 20;
      }
      expect(t.count('input_audio_buffer.commit'), 1);
      await b.close();
    });
  });

  group('reconnecting', () {
    test(
      'a reply left hanging by the old connection no longer blocks new ones',
      () async {
        final transports = [FakeTransport(), FakeTransport()];
        var n = 0;
        final b = QwenRealtimeBridge(
          transportFactory: () async => transports[n++],
          audioSink: FakeSink(),
        );
        await b.connect(systemPrompt: 'p', tools: const []);
        // 安全回复说到一半断线，永远等不到 response.done。
        b.sendObservation(
          '疼',
          respond: true,
          priority: ObservationPriority.safety,
        );
        expect(transports[0].count('response.create'), 1);

        await b.rollover('p2');
        // 重连后的衔接和报数都要能开口。
        b.sendObservation(
          '刚才网络断了一下',
          respond: true,
          priority: ObservationPriority.high,
        );
        expect(transports[1].count('response.create'), 1);
        // 衔接说完以后，报数也能开口。
        transports[1].push({
          'type': 'response.done',
          'response': {'status': 'completed'},
        });
        await pump();
        b.sendObservation('七', respond: true);
        expect(transports[1].count('response.create'), 2);
        await b.close();
      },
    );

    test('a late end-of-response from the old connection is ignored', () async {
      final transports = [FakeTransport(), FakeTransport()];
      var n = 0;
      final b = QwenRealtimeBridge(
        transportFactory: () async => transports[n++],
        audioSink: FakeSink(),
      );
      await b.connect(systemPrompt: 'p', tools: const []);
      b.sendObservation('七', respond: true);
      await b.rollover('p2');
      b.sendObservation('八', respond: true, priority: ObservationPriority.high);

      // 旧连接迟到的结束事件不能释放新请求的发声槽。
      transports[0].push({
        'type': 'response.done',
        'response': {'status': 'completed'},
      });
      await pump();
      b.sendObservation('九', respond: true, priority: ObservationPriority.high);
      expect(
        transports[1].count('response.cancel'),
        1,
        reason: '新请求还在说，同级的新请求要先取消它，而不是以为槽是空的',
      );
      await b.close();
    });

    test(
      'mute survives a reconnect: the new connection stays silent',
      () async {
        final transports = [FakeTransport(), FakeTransport()];
        var n = 0;
        final sink3 = FakeSink();
        final b = QwenRealtimeBridge(
          transportFactory: () async => transports[n++],
          audioSink: sink3,
        );
        await b.connect(systemPrompt: 'p', tools: const []);
        b.setOutputMuted(true);
        await b.rollover('p2');
        b.sendObservation('七', respond: true);
        transports[1].push({'type': 'response.audio.delta', 'delta': pcm()});
        await pump();
        expect(sink3.written, 0);
        await b.close();
      },
    );
  });

  group('coach mute silences the voice, not the count', () {
    test('a normal reply is not played but still ends normally', () async {
      final t = FakeTransport();
      final sink4 = FakeSink();
      final b = QwenRealtimeBridge(
        transportFactory: () async => t,
        audioSink: sink4,
      );
      final ev = <BridgeEvent>[];
      b.events.listen(ev.add);
      await b.connect(systemPrompt: 'p', tools: const []);
      b.outputMuted = true;

      b.sendObservation('七', respond: true);
      t.push({'type': 'response.audio.delta', 'delta': pcm()});
      t.push({
        'type': 'response.done',
        'response': {'status': 'completed'},
      });
      await pump();
      expect(sink4.written, 0, reason: '静音时不播');
      expect(
        ev.whereType<CoachAudioEnd>(),
        hasLength(1),
        reason: '流程靠「说完」事件往下走，不能因为静音卡住',
      );
      await b.close();
    });

    test('a safety reply is still played while muted', () async {
      final t = FakeTransport();
      final sink4 = FakeSink();
      final b = QwenRealtimeBridge(
        transportFactory: () async => t,
        audioSink: sink4,
      );
      await b.connect(systemPrompt: 'p', tools: const []);
      b.outputMuted = true;

      b.sendObservation(
        '疼',
        respond: true,
        priority: ObservationPriority.safety,
      );
      t.push({'type': 'response.audio.delta', 'delta': pcm()});
      await pump();
      expect(sink4.written, 1);
      await b.close();
    });

    test('muting stops what is playing, unless it is a safety reply', () async {
      final t = FakeTransport();
      final sink4 = FakeSink();
      final b = QwenRealtimeBridge(
        transportFactory: () async => t,
        audioSink: sink4,
      );
      await b.connect(systemPrompt: 'p', tools: const []);

      b.sendObservation('七', respond: true);
      t.push({'type': 'response.audio.delta', 'delta': pcm()});
      await pump();
      b.setOutputMuted(true);
      await pump();
      expect(sink4.flushed, 1, reason: '静音要把正在播的报数停掉');

      b.setOutputMuted(false);
      b.sendObservation(
        '疼',
        respond: true,
        priority: ObservationPriority.safety,
      );
      // 报数那条取消后才会发安全提醒的 create。
      t.push({
        'type': 'response.done',
        'response': {'status': 'cancelled'},
      });
      await pump();
      t.push({'type': 'response.audio.delta', 'delta': pcm()});
      await pump();
      final flushedBefore = sink4.flushed;
      b.setOutputMuted(true);
      await pump();
      expect(sink4.flushed, flushedBefore, reason: '安全提醒正在说，按静音不能把它掐掉');
      await b.close();
    });

    test('unmuting plays again', () async {
      final t = FakeTransport();
      final sink4 = FakeSink();
      final b = QwenRealtimeBridge(
        transportFactory: () async => t,
        audioSink: sink4,
      );
      await b.connect(systemPrompt: 'p', tools: const []);
      b.outputMuted = true;
      b.outputMuted = false;
      b.sendObservation('七', respond: true);
      t.push({'type': 'response.audio.delta', 'delta': pcm()});
      await pump();
      expect(sink4.written, 1);
      await b.close();
    });
  });

  group('the server buffer never reaches its 30 second limit', () {
    Future<(QwenRealtimeBridge, FakeTransport, void Function(int))> quiet({
      bool serverVad = false,
    }) async {
      var clock = 0;
      final t7 = FakeTransport();
      final b = QwenRealtimeBridge(
        transportFactory: () async => t7,
        audioSink: FakeSink(),
        serverVad: serverVad,
        nowMs: () => clock,
      );
      await b.connect(systemPrompt: 'p', tools: const []);
      void silence(int ms) {
        for (var t = 0; t < ms; t += 100) {
          b.pushMicAudio(tone(0));
          clock += 100;
        }
      }

      return (b, t7, silence);
    }

    test('long silence clears the buffer every 10 seconds', () async {
      final (b, t7, silence) = await quiet();
      silence(35000);
      expect(t7.count('input_audio_buffer.clear'), 3);
      await b.close();
    });

    test(
      'nothing is cleared while he is in the middle of a sentence',
      () async {
        var clock = 0;
        final t8 = FakeTransport();
        final b = QwenRealtimeBridge(
          transportFactory: () async => t8,
          audioSink: FakeSink(),
          nowMs: () => clock,
        );
        await b.connect(systemPrompt: 'p', tools: const []);
        b.pushMicAudio(tone(0));
        clock += 9000;
        for (var i = 0; i < 40; i++) {
          b.pushMicAudio(tone(3000)); // 说话中，持续 4 秒，跨过 10 秒线
          clock += 100;
        }
        expect(t8.count('input_audio_buffer.clear'), 0);
        await b.close();
      },
    );

    test('a phone call (server side VAD) is left alone', () async {
      final (b, t7, silence) = await quiet(serverVad: true);
      silence(35000);
      expect(t7.count('input_audio_buffer.clear'), 0);
      await b.close();
    });
  });

  group('on speaker he can still cut in by speaking up', () {
    Future<(QwenRealtimeBridge, FakeTransport, FakeSink)> talking() async {
      final t6 = FakeTransport();
      final s6 = FakeSink();
      final b = QwenRealtimeBridge(
        transportFactory: () async => t6,
        audioSink: s6,
        serverVad: true,
        halfDuplex: true,
      );
      await b.connect(systemPrompt: 'p', tools: const []);
      t6.push({'type': 'response.created'});
      t6.push({
        'type': 'response.audio.delta',
        'delta': base64Encode(Uint8List(48000 * 5)),
      });
      await pump();
      return (b, t6, s6);
    }

    test('her echo (quiet) is held back and does not stop her', () async {
      final (b, t6, _) = await talking();
      for (var i = 0; i < 10; i++) {
        b.pushMicAudio(tone(900));
      }
      expect(t6.count('input_audio_buffer.append'), 0);
      expect(t6.count('response.cancel'), 0);
      await b.close();
    });

    test(
      'him speaking up stops her, and his first words are not lost',
      () async {
        final (b, t6, s6) = await talking();
        for (var i = 0; i < 3; i++) {
          b.pushMicAudio(tone(4000));
        }
        expect(t6.count('response.cancel'), 1);
        expect(s6.flushed, greaterThanOrEqualTo(1));
        expect(t6.count('input_audio_buffer.append'), 3, reason: '插话开头的几帧要补发');
        b.pushMicAudio(tone(4000));
        expect(t6.count('input_audio_buffer.append'), 4, reason: '之后正常收音');
        await b.close();
      },
    );

    test('a single loud bump is not an interruption', () async {
      final (b, t6, _) = await talking();
      b.pushMicAudio(tone(6000));
      b.pushMicAudio(tone(500));
      b.pushMicAudio(tone(6000));
      expect(t6.count('response.cancel'), 0);
      await b.close();
    });
  });

  group('observations in the session history carry no markers', () {
    // 取出写进会话历史的那条用户消息的文本。
    List<String> historyTexts(FakeTransport t) => [
      for (final e in t.sent)
        if (e['type'] == 'conversation.item.create' &&
            (e['item'] as Map)['type'] == 'message')
          (((e['item'] as Map)['content'] as List).first as Map)['text']
              as String,
    ];

    test('the observation marker is removed from the history text', () {
      bridge.sendObservation('[观察] 第7次，节奏稳', respond: false);
      final texts = historyTexts(transport);
      expect(texts, hasLength(1));
      expect(texts.single, '第7次，节奏稳');
      expect(texts.single, isNot(contains('[观察]')));
    });

    test('the respond marker becomes a plain "your turn" lead-in', () {
      bridge.sendObservation('[需要回应] 他说：开始吧', respond: true);
      final texts = historyTexts(transport);
      expect(texts.single, '你的回合：他说：开始吧');
      expect(texts.single, isNot(contains('[需要回应]')));
      expect(texts.single, isNot(contains('[')));
    });

    test('both markers in one text are handled', () {
      bridge.sendObservation('[观察] 他停了\n[需要回应] 该你开口了', respond: false);
      final text = historyTexts(transport).single;
      expect(text, isNot(contains('[观察]')));
      expect(text, isNot(contains('[需要回应]')));
      expect(text, contains('你的回合：该你开口了'));
    });
  });

  group('training: a leaked reply to him is redone, counting is not', () {
    const leakText = '[观察] 他刚说';

    // 让当前这条回复开口就念出系统标记，然后服务端把它报成已取消。
    Future<void> leakAndCancel() async {
      transport.push({
        'type': 'response.created',
        'response': {'id': 'r'},
      });
      transport.push({
        'type': 'response.audio_transcript.delta',
        'delta': leakText,
      });
      await pump();
    }

    Future<void> cancelledDone() async {
      transport.push({
        'type': 'response.done',
        'response': {'status': 'cancelled'},
      });
      await pump();
    }

    test('a high priority reply is redone once its cancel has ended', () async {
      bridge.sendObservation(
        '[需要回应] 他说：开始吧',
        respond: true,
        priority: ObservationPriority.high,
      );
      expect(transport.count('response.create'), 1);
      await leakAndCancel();
      expect(events.whereType<LeakDetected>(), hasLength(1));
      expect(
        transport.count('response.create'),
        1,
        reason: '取消的这条还没结束，不能马上再要一条',
      );
      await cancelledDone();
      expect(transport.count('response.create'), 2, reason: '他的话没人回，补一条');
    });

    test(
      'the redo keeps the length cap of the reply that was caught',
      () async {
        bridge.sendObservation(
          '[需要回应] 休息快结束了',
          respond: true,
          priority: ObservationPriority.high,
          maxOutputTokens: 40,
        );
        await leakAndCancel();
        await cancelledDone();
        final creates = transport.sent
            .where((m) => m['type'] == 'response.create')
            .toList();
        expect(creates, hasLength(2));
        expect(creates.last['response'], {'max_output_tokens': 40});
      },
    );

    test('a safety reply that leaked is redone as a safety reply', () async {
      bridge.sendObservation(
        '[需要回应] 他说疼',
        respond: true,
        priority: ObservationPriority.safety,
      );
      await leakAndCancel();
      await cancelledDone();
      expect(transport.count('response.create'), 2);
      // 补发的还是安全回复：静音时也要让他听到。
      bridge.setOutputMuted(true);
      transport.push({'type': 'response.audio.delta', 'delta': pcm()});
      await pump();
      expect(sink.written, 1);
    });

    test('a counting turn waits while the redo is pending', () async {
      bridge.sendObservation(
        '[需要回应] 他说：开始吧',
        respond: true,
        priority: ObservationPriority.high,
      );
      await leakAndCancel();
      // 取消的那条还没结束，补发在等：这时来的报数只进上下文，不再 create。
      bridge.sendObservation('[观察] 第7次', respond: true);
      expect(transport.count('response.create'), 1);
      await cancelledDone();
      expect(transport.count('response.create'), 2, reason: '只有补发的那一条');
    });

    test('a normal priority rep that leaked is not redone', () async {
      bridge.sendObservation('[观察] 第7次', respond: true);
      expect(transport.count('response.create'), 1);
      await leakAndCancel();
      await cancelledDone();
      expect(events.whereType<LeakDetected>(), hasLength(1));
      expect(transport.count('response.create'), 1, reason: '报数过期就过期，不补');
    });

    test('the same user turn gets at most one redo', () async {
      bridge.sendObservation(
        '[需要回应] 他说：开始吧',
        respond: true,
        priority: ObservationPriority.high,
      );
      await leakAndCancel();
      await cancelledDone();
      expect(transport.count('response.create'), 2);

      // 补的这条又泄露：同一句话不再补第二次。
      await leakAndCancel();
      await cancelledDone();
      expect(events.whereType<LeakDetected>(), hasLength(2));
      expect(transport.count('response.create'), 2);
    });

    test('a new user transcript allows another redo', () async {
      bridge.sendObservation(
        '[需要回应] 他说：开始吧',
        respond: true,
        priority: ObservationPriority.high,
      );
      await leakAndCancel();
      await cancelledDone();
      await leakAndCancel();
      await cancelledDone();
      expect(transport.count('response.create'), 2);

      // 他又说了一句，要一个新的高优先级回合。
      transport.push({
        'type': 'conversation.item.input_audio_transcription.completed',
        'transcript': '开始吧',
      });
      await pump();
      bridge.sendObservation(
        '[需要回应] 他说：开始吧',
        respond: true,
        priority: ObservationPriority.high,
      );
      expect(transport.count('response.create'), 3);
      await leakAndCancel();
      await cancelledDone();
      expect(transport.count('response.create'), 4, reason: '新的一句话，又有一次补的机会');
    });

    test(
      'a new request that wants an answer gets its own redo chance',
      () async {
        bridge.sendObservation(
          '[需要回应] 他说：开始吧',
          respond: true,
          priority: ObservationPriority.high,
        );
        await leakAndCancel();
        await cancelledDone();
        await leakAndCancel();
        await cancelledDone();
        expect(transport.count('response.create'), 2);

        transport.push({
          'type': 'conversation.item.input_audio_transcription.completed',
          'transcript': '  ',
        });
        await pump();
        bridge.sendObservation(
          '[需要回应] 他没出声',
          respond: true,
          priority: ObservationPriority.high,
        );
        await leakAndCancel();
        await cancelledDone();
        expect(
          transport.count('response.create'),
          4,
          reason: '休息提醒、收尾这类回合之间没有用户转写，新请求自己重新算补发机会',
        );
      },
    );
  });

  group('server errors, cancel and replacing a reply', () {
    void created() => transport.push({
      'type': 'response.created',
      'response': {'id': 'r1'},
    });
    void done(String status) => transport.push({
      'type': 'response.done',
      'response': {'status': status},
    });

    test('cancel is only sent while a reply is in progress', () async {
      bridge.cancelCurrentResponse();
      expect(transport.count('response.cancel'), 0, reason: '没有回复在进行');
      bridge.sendObservation('七', respond: true);
      created();
      await pump();
      bridge.cancelCurrentResponse();
      expect(transport.count('response.cancel'), 1);
      done('cancelled');
      await pump();
      bridge.cancelCurrentResponse();
      expect(transport.count('response.cancel'), 1, reason: '已经结束，不再发');
    });

    test(
      'a late error about the cancel does not free the new request',
      () async {
        bridge.sendObservation('a', respond: true);
        created();
        await pump();
        bridge.sendObservation(
          'b',
          respond: true,
          priority: ObservationPriority.high,
        );
        done('cancelled');
        await pump();
        expect(transport.count('response.create'), 2);
        // 迟到的 “没有进行中的回复” 报错：不是这条新请求被拒绝。
        transport.push({
          'type': 'error',
          'error': {'message': 'Conversation has no active response.'},
        });
        await pump();
        transport.push({'type': 'response.audio.delta', 'delta': pcm()});
        await pump();
        expect(sink.written, 1, reason: '新请求的槽还在，声音照常播');
      },
    );

    test('an error with no create in flight frees nothing', () async {
      bridge.sendObservation('a', respond: true);
      created();
      await pump();
      transport.push({
        'type': 'error',
        'error': {'message': 'Audio buffer is too small'},
      });
      await pump();
      transport.push({'type': 'response.audio.delta', 'delta': pcm()});
      await pump();
      expect(sink.written, 1);
    });

    test('a replacing request waits for the cancelled reply to end', () async {
      bridge.sendObservation('a', respond: true);
      created();
      await pump();
      bridge.sendObservation(
        'b',
        respond: true,
        priority: ObservationPriority.high,
      );
      expect(transport.count('response.create'), 1);
      done('cancelled');
      await pump();
      expect(transport.count('response.create'), 2);
      // 补发的回复自己占着槽。
      transport.push({'type': 'response.audio.delta', 'delta': pcm()});
      await pump();
      expect(sink.written, 1);
    });

    test(
      'safety replaces a reply that is not finished, and is not displaced',
      () async {
        bridge.sendObservation('a', respond: true);
        created();
        await pump();
        bridge.sendObservation(
          '疼',
          respond: true,
          priority: ObservationPriority.safety,
        );
        expect(transport.count('response.cancel'), 1);
        // 等取消结束期间来了一条回应他的请求：不能把安全提醒顶掉。
        bridge.sendObservation(
          '他说话了',
          respond: true,
          priority: ObservationPriority.high,
        );
        done('cancelled');
        await pump();
        expect(transport.count('response.create'), 2, reason: '只补发安全提醒');
      },
    );

    test(
      'a cancelled reply that never ends does not block safety for ever',
      () async {
        final t = FakeTransport();
        final b = QwenRealtimeBridge(
          transportFactory: () async => t,
          audioSink: FakeSink(),
          cancelWait: const Duration(milliseconds: 20),
        );
        await b.connect(systemPrompt: 'p', tools: const []);
        b.sendObservation('a', respond: true);
        t.push({
          'type': 'response.created',
          'response': {'id': 'r1'},
        });
        await pump();
        b.sendObservation(
          '疼',
          respond: true,
          priority: ObservationPriority.safety,
        );
        expect(t.count('response.create'), 1);
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(t.count('response.create'), 2);
        await b.close();
      },
    );

    test('a refused create lets the waiting reply go', () async {
      bridge.sendObservation('a', respond: true);
      bridge.sendObservation(
        'b',
        respond: true,
        priority: ObservationPriority.high,
      );
      expect(transport.count('response.create'), 1, reason: '第一条还没被确认');
      transport.push({
        'type': 'error',
        'error': {'message': 'Cannot create response'},
      });
      await pump();
      expect(transport.count('response.create'), 2);
    });

    test('a tool reply never displaces a safety request', () async {
      bridge.sendObservation(
        '疼',
        respond: true,
        priority: ObservationPriority.safety,
      );
      // 安全提醒的 create 还没被确认：工具结果的回复要等它结束，而不是直接 create。
      bridge.sendToolResult('c1', {'ok': true});
      expect(transport.count('response.create'), 1);
      created();
      done('completed');
      await pump();
      expect(transport.count('response.create'), 2);
    });
  });

  group('a broken socket', () {
    test('mic audio does not throw and disconnect is reported once', () async {
      final t = ThrowingTransport();
      final b = QwenRealtimeBridge(
        transportFactory: () async => t,
        audioSink: FakeSink(),
      );
      final ev = <BridgeEvent>[];
      b.events.listen(ev.add);
      await b.connect(systemPrompt: 'p', tools: const []);
      t.broken = true;
      for (var i = 0; i < 5; i++) {
        b.pushMicAudio(Uint8List(3200));
      }
      await pump();
      expect(t.attempts, 1, reason: '失败后不再往死通道写');
      expect(ev.whereType<Disconnected>(), hasLength(1));
      await b.close();
    });

    test('a closed connection stops further writes', () async {
      final t = FakeTransport();
      final b = QwenRealtimeBridge(
        transportFactory: () async => t,
        audioSink: FakeSink(),
      );
      final ev = <BridgeEvent>[];
      b.events.listen(ev.add);
      await b.connect(systemPrompt: 'p', tools: const []);
      await t.incoming.close();
      await pump();
      b.pushMicAudio(Uint8List(3200));
      expect(t.count('input_audio_buffer.append'), 0);
      expect(ev.whereType<Disconnected>(), hasLength(1));
      await b.close();
    });

    test('rollover with a failing factory keeps the old connection', () async {
      final t = FakeTransport();
      var n = 0;
      final b = QwenRealtimeBridge(
        transportFactory: () async {
          if (n++ == 0) return t;
          throw StateError('no network');
        },
        audioSink: FakeSink(),
      );
      await b.connect(systemPrompt: 'p', tools: const []);
      await expectLater(b.rollover('p2'), throwsStateError);
      b.sendObservation('x', respond: true);
      expect(t.count('response.create'), 1, reason: '旧连接还能用');
      // 旧连接的事件仍然被处理。
      t.push({'type': 'response.audio.delta', 'delta': pcm()});
      await pump();
      await b.close();
    });
  });
}
