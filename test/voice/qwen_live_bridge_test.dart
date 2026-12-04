import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_lina/voice/live/audio_sink.dart';
import 'package:flutter_lina/voice/live/leak_detector.dart';
import 'package:flutter_lina/voice/live/live_endpoint.dart';
import 'package:flutter_lina/voice/live/qwen_live_bridge.dart';
import 'package:flutter_lina/voice/live/live_bridge.dart';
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

    test('音色在首次建会话时被拒：去掉音色重连一次', () async {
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
      expect(events.whereType<CoachAudioStart>(), isEmpty);
      expect(events.whereType<CoachAudioEnd>(), isEmpty);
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
}
