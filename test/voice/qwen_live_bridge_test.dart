import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_lina/voice/live/audio_sink.dart';
import 'package:flutter_lina/voice/live/leak_detector.dart';
import '../../tool/diagnostics/legacy_live/live_endpoint.dart';
import '../../tool/diagnostics/legacy_live/qwen_live_bridge.dart';
import 'package:flutter_lina/voice/live/live_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_transport.dart';

class FakeSink implements AudioSink {
  int written = 0;
  int flushed = 0;
  void Function(Uint8List)? onWrite;

  @override
  void write(Uint8List pcm16) {
    written++;
    onWrite?.call(pcm16);
  }

  @override
  Future<void> flush() async => flushed++;
}

/// 480 字节 = 24kHz 16bit 单声道的 10 毫秒（有效声学幅度）。
Uint8List frame() => signalPcm(480);

/// 500ms 的有效音频。
Uint8List halfSecond() => signalPcm(24000);

Future<void> pump() => Future<void>.delayed(Duration.zero);

Future<void> waitMs(int ms) =>
    Future<void>.delayed(Duration(milliseconds: ms));

Future<void> settleClose() => waitMs(10);

void main() {
  late FakeTransport transport;
  late FakeSink sink;
  late QwenLiveBridge bridge;
  late List<BridgeEvent> events;
  late int clock;

  setUp(() async {
    transport = FakeTransport();
    sink = FakeSink();
    clock = 0;
    bridge = QwenLiveBridge(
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
      final b = QwenLiveBridge(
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
      final session = Map<String, Object?>.from(
        slow.sentOf('session.update').single['session'] as Map,
      );
      slow.emit('session.updated', {'session': session});
      await connecting;
      expect(connected, isTrue);
      await b.close();
    });

    test('session.update：Live 模型、duplex 轮次、client 委派、默认青柚音色与扁平工具格式', () {
      final session =
          transport.sentOf('session.update').single['session'] as Map;
      expect(session['model'], liveVoiceModel);
      expect(session['turn_detection'], {'type': 'duplex'});
      expect(session['delegation'], {'type': 'client'});
      expect(session['instructions'], contains('p'));
      expect(session['voice'], linaLiveVoice);
      expect(session['tools'], [
        {
          'type': 'function',
          'name': 'start_set',
          'description': 'd',
          'parameters': {'type': 'object', 'properties': {}},
        },
      ]);
    });

    test('工具定义转 function 嵌套格式供 LiveSession 扁平化', () {
      const tools = [
        ToolDef(
          name: 'start_set',
          description: '开始一组',
          parameters: {
            'type': 'object',
            'properties': {
              'reps': {'type': 'integer'},
            },
          },
        ),
      ];
      final converted = QwenLiveBridge.toLiveTools(tools);
      expect(converted.single['type'], 'function');
      final fn = converted.single['function'] as Map;
      expect(fn['name'], 'start_set');
      expect(fn['description'], '开始一组');
      expect(fn['parameters'], tools.single.parameters);
    });

    test('青柚不可用：不换别的声音，不交付任何音频', () async {
      final rejected = FakeTransport()
        ..sessionError = {
          'type': 'invalid_request_error',
          'code': 'invalid_voice',
          'message': 'voice not found',
        };
      final ok = FakeTransport();
      final b = QwenLiveBridge(
        transportFactory: transportChain(rejected, ok),
        audioSink: FakeSink(),
        credentialFetch: stubCredential,
      );
      await expectLater(b.connect(systemPrompt: 'p', tools: const []), throwsStateError);
      expect((rejected.sentOf('session.update').single['session'] as Map)['voice'], linaLiveVoice);
      expect(ok.sentOf('session.update'), isEmpty);
      expect((b.audioSink as FakeSink).written, 0);
      await b.close();
    });

    test('握手遇千问瞬态 server_error：单次退避重试成功且不触发重连竞态作废', () async {
      final transient = FakeTransport()
        ..sessionError = {
          'type': 'server_error',
          'code': 'internal_error',
          'message': 'An internal error has occurred, please try again later.',
        };
      final ok = FakeTransport();
      final b = QwenLiveBridge(
        transportFactory: transportChain(transient, ok),
        audioSink: FakeSink(),
        credentialFetch: stubCredential,
      );
      addTearDown(b.close);
      await b.connect(systemPrompt: 'p', tools: const []);
      expect(transient.sentOf('session.update'), hasLength(1));
      expect(ok.sentOf('session.update'), hasLength(1));
    });

    test('建连过程中 close：晚到的通道也要关掉', () async {
      final gate = Completer<void>();
      final t = FakeTransport();
      final b = QwenLiveBridge(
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
      final b = QwenLiveBridge(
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
    test('新会话的页面背景可触发首句，标明应用发起而非用户发言', () {
      bridge.sendObservation('进入演示页', respond: true, fromPage: true);
      final text = transport.prompts.single;
      expect(text, startsWith('训练页面背景（非用户发言）：'));
      expect(text, contains('请现在用声音带领用户'));
      expect(text, isNot(contains('你的回合')));
      expect(transport.sentOf('response.create'), isEmpty);
    });

    test('用户已经开口时，页面背景不抢走他的回合', () async {
      transport.input('我想问一下', 100);
      await pump();
      bridge.sendObservation(
        '进入演示页',
        fromPage: true,
        respond: true,
        priority: ObservationPriority.high,
      );
      expect(transport.prompts, isEmpty);
    });

    test('空转写加音频不能关闭演示页重试，也不借下一轮字幕确认', () async {
      var ack = 0;
      bridge.sendObservation(
        '示范',
        fromPage: true,
        respond: true,
        onPlaybackStart: (_) => ack++,
      );
      transport.emit('session.output_audio.delta', {
        'delta': base64Encode(halfSecond()),
        'start_ms': 0,
        'end_ms': 500,
      });
      await waitMs(1100);
      expect(sink.written, greaterThan(0));
      expect(ack, 0);
      transport.subtitle('你好，欢迎开始', 1200);
      await pump();
      expect(ack, 0);
    });

    for (final audioFirst in [true, false]) {
      test('同轮音频与字幕都到才确认开场，一次回执 audioFirst=$audioFirst', () async {
        var ack = 0;
        bridge.sendObservation(
          '演示',
          fromPage: true,
          respond: true,
          onPlaybackStart: (_) => ack++,
        );
        void sendAudio() => transport.emit('session.output_audio.delta', {
          'delta': base64Encode(halfSecond()),
          'start_ms': 0,
          'end_ms': 500,
        });
        void sendWords() => transport.subtitle('先看一下示范', 0);
        (audioFirst ? sendAudio : sendWords)();
        await pump();
        expect(ack, 0);
        (audioFirst ? sendWords : sendAudio)();
        await pump();
        expect(ack, 1);
      });
    }

    test('不要求回应的观察只刷新静默背景指令，不发 session.item.create', () async {
      bridge.sendObservation('[观察] 他做完了第 1 次', respond: false);
      await pump();
      expect(transport.prompts, isEmpty);
      final instructions =
          (transport.sentOf('session.update').last['session']
                  as Map)['instructions']
              as String;
      expect(instructions, contains('他做完了第 1 次'));
      expect(instructions, isNot(contains('[观察]')));
    });

    test('安全提醒正在说时，报数只进背景指令不打断', () async {
      bridge.sendObservation(
        '停下',
        respond: true,
        priority: ObservationPriority.safety,
      );
      bridge.sendObservation('第 2 次', respond: true);
      await pump();
      expect(transport.prompts, hasLength(1));
      final instructions =
          (transport.sentOf('session.update').last['session']
                  as Map)['instructions']
              as String;
      expect(instructions, contains('第 2 次'));
    });

    test('高优先级顶掉普通回复：旧回复不播，结束后补触发', () async {
      bridge.sendObservation('第 1 次', respond: true);
      bridge.sendObservation(
        '他在跟你说话',
        respond: true,
        priority: ObservationPriority.high,
      );
      expect(transport.prompts, hasLength(1), reason: '旧回复没结束，先等着');
      transport.voice('旧的报数内容', 100);
      await pump();
      expect(sink.written, 0, reason: '被打断的旧回复从头到尾都不播');
      expect(events.whereType<CoachTranscript>(), isEmpty);
      await waitMs(650);
      expect(transport.prompts, hasLength(2));
    });

    test('过期观察的首包到达时作废不播', () async {
      bridge.sendObservation(
        '第 1 次',
        respond: true,
        expiresAt: DateTime.now().subtract(const Duration(seconds: 1)),
      );
      transport.voice('过期的提醒', 100);
      await pump();
      expect(sink.written, 0);
      expect(events.whereType<CoachAudioStart>(), isEmpty);
    });

    test('App 主动打断：清播放、丢弃后续增量', () async {
      transport.emit('session.output_audio.delta', {
        'delta': base64Encode(frame()),
        'start_ms': 0,
        'end_ms': 10,
      });
      await pump();
      bridge.cancelCurrentResponse();
      await pump();
      expect(sink.flushed, greaterThanOrEqualTo(1));
      transport.subtitle('旧回复文字', 10);
      transport.emit('session.output_audio.delta', {
        'delta': base64Encode(frame()),
        'start_ms': 10,
        'end_ms': 20,
      });
      await waitMs(650);
      expect(events.whereType<CoachTranscript>(), isEmpty);
      expect(events.whereType<CoachAudioEnd>(), isEmpty);
      expect(sink.written, 0);
    });

    test('收音模式：muted 不上传，full/intentOnly 按 20ms（640B）切片上传', () {
      final pcm = Uint8List(640);
      bridge.setListenMode(ListenMode.muted);
      bridge.pushMicAudio(pcm);
      expect(transport.sentOf('session.input_audio.append'), isEmpty);
      bridge.setListenMode(ListenMode.intentOnly);
      bridge.pushMicAudio(pcm);
      bridge.setListenMode(ListenMode.full);
      bridge.pushMicAudio(pcm);
      expect(transport.sentOf('session.input_audio.append'), hasLength(2));
    });

    test('收尾道别处于 muted 时：空闲不传音，在途道别语音仅推纯静音帧驱动双工时钟且屏蔽人声', () {
      final loudUserVoice = Uint8List(640)..fillRange(0, 640, 88);
      bridge.setListenMode(ListenMode.muted);
      bridge.pushMicAudio(loudUserVoice);
      expect(transport.sentOf('session.input_audio.append'), isEmpty);

      bridge.sendObservation(
        '训练结束道别',
        respond: true,
        priority: ObservationPriority.high,
      );
      bridge.pushMicAudio(loudUserVoice);
      final sent = transport.sentOf('session.input_audio.append');
      expect(sent, hasLength(1));
      final payload = base64Decode(sent.single['audio'] as String);
      expect(payload, hasLength(640));
      expect(payload.every((b) => b == 0), isTrue);
    });
  });

  group('事件映射', () {
    test('用户整句转写 → UserTranscript', () async {
      transport.input('今天', 100);
      transport.input('练什么 ', 140);
      await waitMs(650);
      expect(events.whereType<UserTranscript>().single.text, '今天练什么');
    });

    test('倒计时阶段用户开口：立刻停下教练、清播放，下次提示带上「只听到哪」', () async {
      bridge.setListenMode(ListenMode.countdown);
      bridge.sendObservation(
        '倒数',
        respond: true,
        priority: ObservationPriority.high,
      );
      transport.voice('好的，我们开始。先做第一组。然后休息。', 0, halfSecond());
      await waitMs(40);
      clock = 100; // 播了 100ms，本地还剩 400ms 未播完
      transport.input('等一下', 100);
      await pump();
      expect(events.whereType<UserSpeechStart>(), hasLength(1));
      expect(sink.flushed, greaterThanOrEqualTo(1));
      await waitMs(650);
      bridge.sendObservation(
        '回应他的暂停请求',
        respond: true,
        priority: ObservationPriority.high,
      );
      expect(transport.prompts.last, contains('「好的」'));
      expect(transport.prompts.last, contains('不要复述'));
    });

    test('教练字幕完成 → CoachTranscript（去掉舞台提示）', () async {
      transport.voice('[说话] 嗯，对……', 0, frame());
      await waitMs(650);
      expect(events.whereType<CoachTranscript>().single.text, '嗯，对……');
    });

    test('音频首包 → CoachAudioStart；播完 → CoachAudioEnd 带同一 responseId', () async {
      transport.voice('好的开始吧', 0, frame());
      await pump();
      final startRid = events.whereType<CoachAudioStart>().single.responseId;
      clock = 50;
      await waitMs(650);
      final end = events.whereType<CoachAudioEnd>().single;
      expect(end.responseId, startRid);
    });

    test('空音频回复（只有文字没有音频）不发音频起止事件', () async {
      transport.subtitle('好的。', 0);
      await waitMs(650);
      expect(sink.written, 0, reason: '字幕不是声音，不能在本地合成后送播');
      expect(events.whereType<CoachAudioStart>(), isEmpty);
      expect(events.whereType<CoachAudioEnd>(), isEmpty);
    });

    test('送给播放器的是 Live 音频帧原字节，按到达顺序，不是把字幕重新配音', () async {
      final output = <Uint8List>[];
      sink.onWrite = (pcm) => output.add(Uint8List.fromList(pcm));
      final a = signalPcm(1920)..[42] = 123;
      final b = signalPcm(960)..[8] = 71;
      transport.voice('准备问句字幕', 0, a);
      transport.voice('', 40, b);
      await waitMs(220);
      expect(output, [orderedEquals(a), orderedEquals(b)]);
    });

    test('工具调用 → ToolCallEvent，入参原样带回', () async {
      transport.tool('call_1', name: 'start_set', args: '{"reps":12}');
      await pump();
      final call = events.whereType<ToolCallEvent>().single.call;
      expect(call.callId, 'call_1');
      expect(call.name, 'start_set');
      expect(call.arguments, {'reps': 12});
    });
  });

  group('错误与重连', () {
    test('invalid_request_error 不断连接；被拒的请求释放发声槽', () async {
      transport.itemError = {
        'type': 'invalid_request_error',
        'code': 'bad_item',
        'message': 'invalid item',
      };
      bridge.sendObservation('第 1 次', respond: true);
      await pump();
      expect(events.whereType<Disconnected>(), isEmpty);
      bridge.sendObservation('第 2 次', respond: true);
      expect(transport.prompts, hasLength(2));
    });

    test('server_error：自动重连一次，最近对话写入重连背景指令，发 Reconnected', () async {
      final first = FakeTransport();
      final second = FakeTransport();
      final b = QwenLiveBridge(
        transportFactory: transportChain(first, second),
        audioSink: FakeSink(),
        credentialFetch: stubCredential,
      );
      final got = <BridgeEvent>[];
      b.events.listen(got.add);
      await b.connect(systemPrompt: 'p', tools: const []);
      first.input('今天练什么', 100);
      first.voice('练背', 200, frame());
      await waitMs(650);
      first.emit('error', {
        'error': {'type': 'server_error', 'code': 'internal', 'message': 'boom'},
      });
      await waitMs(40);
      expect(got.whereType<Reconnected>(), hasLength(1));
      expect(got.whereType<Disconnected>(), isEmpty);
      final instructions =
          (second.sentOf('session.update').single['session']
                  as Map)['instructions']
              as String;
      expect(instructions, contains('最近对话仅作背景'));
      expect(instructions, contains('今天练什么'));
      expect(instructions, contains('练背'));
      await b.close();
    });

    test('连接直接断开且重连失败：发 Disconnected', () async {
      final first = FakeTransport();
      final b = QwenLiveBridge(
        transportFactory: ({required credential, required model}) async =>
            first.closed ? throw StateError('network down') : first,
        audioSink: FakeSink(),
        credentialFetch: stubCredential,
      );
      final got = <BridgeEvent>[];
      b.events.listen(got.add);
      await b.connect(systemPrompt: 'p', tools: const []);
      first.drop();
      await waitMs(30);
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
      final b = QwenLiveBridge(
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
      first.drop();
      await pump();
      await b.rollover('新提示词');
      gate.complete();
      await waitMs(30);
      expect(second.closed, isTrue, reason: '过时的连接要关掉');
      expect(third.closed, isFalse);
      expect(got.whereType<Disconnected>(), isEmpty);
      await b.close();
    });
  });

  group('工具结果与泄露防护', () {
    test('记账型结果（respond=false）写回后压制紧随其后的工具自发续答音频', () async {
      transport.tool('call_1', name: 'start_set');
      await pump();
      bridge.sendToolResult('call_1', {'ok': true}, respond: false);
      expect(transport.toolOutputs.single['output'], '{"ok":true}');
      transport.voice('我已经帮你记下了', 100);
      await pump();
      expect(sink.written, 0);
    });

    test('教练转写出现系统内容：取消回复、发 LeakDetected、补发一次', () async {
      bridge.sendObservation(
        '他在跟你说话',
        respond: true,
        priority: ObservationPriority.high,
      );
      transport.subtitle('[观察] 系统日志如下', 0);
      transport.emit('session.output_audio.delta', {
        'delta': base64Encode(frame()),
        'start_ms': 0,
        'end_ms': 10,
      });
      await pump();
      expect(events.whereType<LeakDetected>().single.kind, 'marker');
      expect(events.whereType<CoachTranscript>(), isEmpty);
      expect(sink.written, 0, reason: '被拦的回复不播');
      await waitMs(650);
      expect(transport.prompts, hasLength(2), reason: '他的话要有人回，补发一次');
    });

    test('模型把训练工具写成文字：拦截，不得代用户发起操作', () async {
      transport.subtitle('[start_set', 0);
      await pump();
      expect(events.whereType<ToolCallEvent>(), isEmpty);
      expect(events.whereType<LeakDetected>().single.kind, 'tool');
      expect(transport.toolOutputs, isEmpty);
    });
  });

  group('rollover 与静音', () {
    test('rollover 首选热更新指令并清空旧静默背景', () async {
      bridge.sendObservation('第 1 次', respond: false);
      await pump();
      await bridge.rollover('新提示词');
      final instructions =
          (transport.sentOf('session.update').last['session']
                  as Map)['instructions']
              as String;
      expect(instructions, startsWith('新提示词'));
      expect(instructions, isNot(contains('第 1 次')));
      expect(transport.closed, isFalse);
    });

    test('热更新被拒：关闭旧连接，用新指令重建并带入对话背景', () async {
      final first = FakeTransport();
      final second = FakeTransport();
      final b = QwenLiveBridge(
        transportFactory: transportChain(first, second),
        audioSink: FakeSink(),
        credentialFetch: stubCredential,
      );
      await b.connect(systemPrompt: 'p', tools: const []);
      first.input('练胸', 100);
      await waitMs(650);
      first.sessionError = {
        'type': 'invalid_request_error',
        'message': 'not allowed',
      };
      await b.rollover('新提示词');
      await settleClose();
      expect(first.closed, isTrue);
      final instructions =
          (second.sentOf('session.update').single['session']
                  as Map)['instructions']
              as String;
      expect(instructions, startsWith('新提示词'));
      expect(instructions, contains('练胸'));
      await b.close();
    });

    test('教练静音：普通回复不出声，取消静音后恢复', () async {
      bridge.setOutputMuted(true);
      transport.emit('session.output_audio.delta', {
        'delta': base64Encode(frame()),
        'start_ms': 0,
        'end_ms': 10,
      });
      await pump();
      expect(sink.written, 0);
      bridge.setOutputMuted(false);
      transport.emit('session.output_audio.delta', {
        'delta': base64Encode(frame()),
        'start_ms': 10,
        'end_ms': 20,
      });
      await waitMs(180);
      expect(sink.written, 1);
    });

    test('静音不打断正在说的安全提醒', () async {
      bridge.sendObservation(
        '先停下休息',
        respond: true,
        priority: ObservationPriority.safety,
      );
      transport.emit('session.output_audio.delta', {
        'delta': base64Encode(frame()),
        'start_ms': 0,
        'end_ms': 10,
      });
      await pump();
      bridge.setOutputMuted(true);
      expect(sink.flushed, 0);
      transport.emit('session.output_audio.delta', {
        'delta': base64Encode(frame()),
        'start_ms': 10,
        'end_ms': 20,
      });
      await pump();
      expect(sink.written, 2, reason: '安全提醒照常播');
    });
  });

  group('排队、过期与防重复', () {
    const line = '第二组收工，整体节奏很稳，手腕也注意得不错。休息一会儿，准备下一组。';

    test('应用触发的回复在 45 秒内原样再说一遍：当场拦截不出声', () async {
      bridge.sendObservation('组末收尾', respond: true, priority: ObservationPriority.high);
      transport.voice(line, 0, frame());
      await waitMs(650);
      final played = sink.written;

      clock = 30000;
      bridge.sendObservation('重复触发', respond: true, priority: ObservationPriority.high);
      transport.voice(line, 1000, frame());
      await pump();
      expect(sink.written, played, reason: '重复的这句不出声');
      expect(events.whereType<LeakDetected>(), isEmpty, reason: '不是泄露，也不补发');
    });

    test('新一次教学即便用了相同长句，也不被上一句的文字冷却截断', () async {
      const cue = '手腕立住别往后弯，让手背跟小臂保持一条线。';
      for (final rep in [1, 2]) {
        bridge.sendObservation('第$rep次塌腕', respond: true, priority: ObservationPriority.coaching);
        transport.voice(cue, rep * 1000, frame());
        await waitMs(650);
        expect(sink.written, rep);
      }
    });

    test('过了 45 秒或短句（倒数）不拦截', () async {
      bridge.sendObservation('倒数1', respond: true, priority: ObservationPriority.high);
      transport.voice('3、2、1，开始', 0, frame());
      await waitMs(650);
      clock = 20000;
      bridge.sendObservation('倒数2', respond: true, priority: ObservationPriority.high);
      transport.voice('3、2、1，开始', 1000, frame());
      await pump();
      expect(sink.written, 2);
    });

    test('纠错在她说话时到：不切断，说完再合并补发；离开指导阶段清掉排队纠错', () async {
      bridge.sendObservation('上一句', respond: true);
      transport.voice('正在说上一句话', 0, frame());
      await pump();
      final expiresAt = DateTime.now().add(const Duration(seconds: 4));
      bridge.sendObservation(
        '右侧耸肩',
        respond: true,
        priority: ObservationPriority.coaching,
        expiresAt: expiresAt,
      );
      bridge.sendObservation(
        '手肘抬高',
        respond: true,
        priority: ObservationPriority.coaching,
        expiresAt: expiresAt,
      );
      expect(transport.prompts, hasLength(1), reason: '第一句没结束前不切断');
      await waitMs(650);
      expect(transport.prompts, hasLength(2));
      expect(transport.prompts.last, contains('右侧耸肩'));
      expect(transport.prompts.last, contains('手肘抬高'));

      // 新一轮中如果切到休息阶段，排队的纠错作废不补发。
      transport.voice('继续讲解', 1000, frame());
      await pump();
      bridge.sendObservation(
        '过时纠错',
        respond: true,
        priority: ObservationPriority.coaching,
        expiresAt: expiresAt,
      );
      bridge.setListenMode(ListenMode.intentOnly);
      await waitMs(650);
      expect(transport.prompts, hasLength(2));
    });

    test('纠错排队过了有效期：作废，不补发过时的提醒', () async {
      bridge.sendObservation('收尾', respond: true, priority: ObservationPriority.high);
      transport.voice('正在说收尾话', 0, frame());
      await pump();
      bridge.sendObservation(
        '错误 A',
        respond: true,
        priority: ObservationPriority.coaching,
        expiresAt: DateTime.now().add(const Duration(milliseconds: 30)),
      );
      await waitMs(650);
      expect(transport.prompts, hasLength(1), reason: '过期的不再补发');
    });
  });

  group('切页防串台与热更新隔离', () {
    test('演示页 15 秒长音频高速下发完毕后切页：立刻清空未播完的缓冲，不排队在演示语音后面', () async {
      // 模拟服务端在 1 秒内把 15 秒演示音频全部推完，_onResponseDone 已释放活跃槽，
      // 但本地播放器里还有 14 秒未播完的演示音频（_playingUntilMs > clock）。
      bridge.sendObservation(
        '介绍蝴蝶机夹胸',
        respond: true,
        fromPage: true,
        priority: ObservationPriority.high,
      );
      transport.voice('今天先练蝴蝶机夹胸，沉肩收腹慢慢夹拢。', 0, signalPcm(48000 * 15));
      await waitMs(650);
      expect(sink.written, 1);
      final flushedBefore = sink.flushed;

      // 仅过去 2 秒（播放器还剩 13 秒演示语音），用户进入机位引导页 / 准备确认。
      clock = 2000;
      bridge.discardStageSpeech();
      expect(sink.flushed, greaterThan(flushedBefore), reason: '未播完的演示缓冲当场清空');

      // 即使外部未先调 discardStageSpeech，下一条 high 级阶段观察也会主动清掉未播旧缓冲。
      clock = 3000;
      bridge.sendObservation(
        '再次演示语音',
        respond: true,
        fromPage: true,
        priority: ObservationPriority.high,
      );
      transport.voice('第二段很长的演示语音。', 20000, signalPcm(48000 * 10));
      await waitMs(650);
      clock = 4000;
      final flushedBeforeAsk = sink.flushed;
      bridge.sendObservation(
        '询问准备好了吗',
        respond: true,
        priority: ObservationPriority.high,
      );
      expect(sink.flushed, greaterThan(flushedBeforeAsk), reason: '新阶段不会排在旧缓冲后面');
    });

    test('取消多句演示语音后：跨过 550ms 停顿到达的后半句不会在训练中借尸还魂', () async {
      bridge.setListenMode(ListenMode.intentOnly);
      bridge.sendObservation(
        '演示开场',
        respond: true,
        fromPage: true,
        priority: ObservationPriority.high,
      );
      transport.voice('第一句演示介绍，', 0, halfSecond());
      await pump();
      expect(sink.written, 1);

      // 用户点击跳过演示进入训练（ListenMode.full），主动清掉演示阶段语音。
      bridge.discardStageSpeech();
      bridge.setListenMode(ListenMode.full);
      final writtenAfterCancel = sink.written;

      // 120ms 收口，无需等 3s 重建连接；随后 700ms 后服务端把演示的后半句推过来。
      await waitMs(700);
      transport.voice('这是跨过停顿后迟到的演示第二句！', 1200, halfSecond());
      await pump();
      expect(sink.written, writtenAfterCancel, reason: '旧演示残余后半句严禁在训练中出声');
      expect(
        events.whereType<CoachTranscript>().where((e) => e.text.contains('演示第二句')),
        isEmpty,
      );

      // 训练中真正的新回合正常发声，不受残余抑制影响。
      bridge.sendObservation(
        '做组纠错提醒',
        respond: true,
        priority: ObservationPriority.coaching,
      );
      transport.voice('肩膀沉下去一点。', 3000, frame());
      await pump();
      expect(sink.written, writtenAfterCancel + 1);
    });

    test('新阶段请求之后到达的旧演示首包不能冒充准备问句', () async {
      final old = FakeTransport(autoReply: false), next = FakeTransport();
      final sink = FakeSink();
      final b = QwenLiveBridge(audioSink: sink,
          credentialFetch: stubCredential, transportFactory: transportChain(old, next));
      addTearDown(b.close);
      final opening = b.connect(systemPrompt: 'coach', tools: []);
      await pump();
      old.emit('session.updated', {'session': old.sentOf('session.update').single['session']});
      await opening;
      b.sendObservation('demo', respond: true, fromPage: true,
          priority: ObservationPriority.high);
      // Even a cancelled turn that never produced a first packet can speak late.
      final handoff = b.leaveInstructionPage();
      expect(handoff, isNotNull);
      expect(identical(handoff, b.leaveInstructionPage()), isTrue);
      b.setListenMode(ListenMode.full);
      expect(await handoff!, true);
      var readyStarts = 0;
      b.sendObservation('ready', respond: true, priority: ObservationPriority.high,
          onPlaybackStart: (_) => readyStarts++);
      old.voice('old demo', 1000);
      // Old socket is still alive, waiting for its close acknowledgement.
      expect(old.closed, isFalse);
      await pump();
      old.voice('old demo part two', 2000);
      await waitMs(200);
      expect(sink.written, 0);
      expect(readyStarts, 0);
      expect(next.prompts.single, contains('ready'));
      next.voice('now ready?', 0);
      await waitMs(200);
      expect(readyStarts, 1);
      expect(sink.written, 1);
      b.discardStageSpeech();
      expect(next.closed, isFalse, reason: '准备、倒数和组中仍共用同一连接');
    });

    test('交接失败只通知一次掉线，不退回旧演示连接', () async {
      final old = FakeTransport();
      final b = QwenLiveBridge(
        audioSink: FakeSink(), credentialFetch: stubCredential,
        transportFactory: ({required credential, required model}) async {
          if (old.sent.isNotEmpty) throw StateError('offline');
          return old;
        },
      );
      final failures = <Disconnected>[];
      b.events.listen((e) { if (e is Disconnected) failures.add(e); });
      addTearDown(b.close);
      await b.connect(systemPrompt: 'coach', tools: []);
      b.sendObservation('demo', respond: true, fromPage: true);
      expect(await b.leaveInstructionPage(), false);
      await pump();
      expect(failures, hasLength(1));
      b.sendObservation('wrong socket', respond: true);
      expect(old.prompts, hasLength(1));
    });

    test('安全提醒播放期间离开引导页不切流、不清掉警示', () async {
      bridge.sendObservation('stop', respond: true, priority: ObservationPriority.safety);
      transport.voice('请先停下。', 0, halfSecond());
      await pump();
      final flushes = sink.flushed;
      expect(bridge.leaveInstructionPage(), isNull);
      expect(sink.flushed, flushes);
      expect(transport.closed, isFalse);
    });

    test('已结束的演示讲解不进入下一页的对话历史', () async {
      final old = FakeTransport(), next = FakeTransport();
      final b = QwenLiveBridge(audioSink: FakeSink(), credentialFetch: stubCredential,
          transportFactory: transportChain(old, next));
      addTearDown(b.close);
      await b.connect(systemPrompt: 'coach', tools: []);
      b.sendObservation('demo', respond: true, fromPage: true);
      old.voice('只在演示页介绍的内容');
      await waitMs(650);
      expect(await b.leaveInstructionPage(), true);
      final config = next.sentOf('session.update').single['session'] as Map;
      expect(config['instructions'], isNot(contains('只在演示页介绍的内容')));
    });

    test('静默背景热更新被网关拒绝时：不误杀在途开场观察的 onPlaybackStart，后续改走上下文捎带', () async {
      var demoStarted = 0;
      bridge.sendObservation(
        '介绍坐姿推胸',
        respond: true,
        fromPage: true,
        priority: ObservationPriority.high,
        onPlaybackStart: (_) => demoStarted++,
      );
      // 紧随其后的静默背景刷新（如音频路由或慢档案到达）触发 session.update 被网关拒绝。
      transport.sessionError = {
        'type': 'invalid_request_error',
        'code': 'invalid_state',
        'message': 'session.update not allowed while generating',
      };
      bridge.sendObservation('当前外放模式', respond: false);
      await waitMs(20);

      // 演示语音正常到达时，onPlaybackStart 照常触发，不会因背景报错在 8 秒后误判未播而重播。
      transport.voice('先看一遍坐姿推胸的动作轨迹。', 0, frame());
      await waitMs(650);
      expect(demoStarted, 1);

      final updatesAfterReject = transport.sentOf('session.update').length;
      bridge.sendObservation('今日状态：微累', respond: false);
      await waitMs(20);
      expect(
        transport.sentOf('session.update').length,
        updatesAfterReject,
        reason: '网关已拒绝热更新后不再反复刷失败的 session.update',
      );
      bridge.sendObservation('准备询问', respond: true, priority: ObservationPriority.high);
      expect(transport.prompts.last, contains('今日状态：微累'));
    });
  });
}
