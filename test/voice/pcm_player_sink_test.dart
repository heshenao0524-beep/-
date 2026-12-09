import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_lina/voice/live/pcm_player_sink.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeEngine implements PcmEngine {
  final log = <String>[];
  Completer<void>? gate;

  @override
  Future<void> setup({required int sampleRate, required int channels}) async {
    log.add('setup:$sampleRate:$channels');
  }

  @override
  Future<void> feed(Uint8List pcm16) async {
    final g = gate;
    if (g != null) await g.future;
    log.add('feed:${pcm16.length}');
  }

  @override
  Future<void> clear() async => log.add('clear');

  @override
  Future<void> release() async => log.add('release');
}

Uint8List bytes(int n) => Uint8List(n);

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 10));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('native feed sends only the requested PCM slice, in little-endian order', () async {
    const channel = MethodChannel('flutter_pcm_sound/methods');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    Object? fed;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'feed') fed = call.arguments['buffer'];
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final buffer = Uint8List.fromList([77, 0x34, 0x12, 0x76, 0xff, 88]);
    final player = FlutterPcmEngine();
    await player.setup(sampleRate: 24000, channels: 1);
    await player.feed(Uint8List.sublistView(buffer, 1, 5));
    await player.release();
    expect(fed, [0x34, 0x12, 0x76, 0xff]);
  });
  test('all coach sinks use the same voice route; stale pages cannot feed, flush or release their successor', () async {
    const ch = MethodChannel('flutter_pcm_sound/methods');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(ch, (c) async { calls.add(c); return null; });
    addTearDown(() => messenger.setMockMethodCallHandler(ch, null));
    final old = PcmPlayerSink(), current = PcmPlayerSink();
    old.write(bytes(4));
    await settle();
    current.write(bytes(6));
    await settle();
    for (final c in calls.where((c) => c.method == 'setup')) {
      expect(c.arguments['voice_communication'], true);
      expect(c.arguments['ios_audio_category'], 'playAndRecord');
    }
    final before = calls.length;
    old.write(bytes(8));
    await old.flush();
    await old.dispose();
    current.write(bytes(10));
    await settle();
    expect(calls.skip(before).map((c) => c.method), ['feed']);
    expect(calls.last.arguments['buffer'], bytes(10));
    await current.dispose();
  });
  test('first write sets up 24k mono, then feeds in order', () async {
    final engine = FakeEngine();
    final sink = PcmPlayerSink(engine: engine);
    sink.write(bytes(4));
    sink.write(bytes(8));
    await settle();
    expect(engine.log, ['setup:24000:1', 'feed:4', 'feed:8']);
  });

  test('empty writes are ignored', () async {
    final engine = FakeEngine();
    final sink = PcmPlayerSink(engine: engine);
    sink.write(bytes(0));
    await settle();
    expect(engine.log, isEmpty);
  });

  test('flush drops audio that was queued but not yet fed', () async {
    final engine = FakeEngine()..gate = Completer<void>();
    final sink = PcmPlayerSink(engine: engine);
    sink.write(bytes(4)); // 卡在 feed 里
    sink.write(bytes(8)); // 排队中
    await settle();
    // flush 排在送入队列后面，先放行卡住的 feed 才能等到 flush。
    final flushing = sink.flush();
    engine.gate!.complete();
    await flushing;
    await settle();
    expect(engine.log, isNot(contains('feed:8')));
    expect(engine.log, contains('clear'));
  });

  test('flush clears the buffer and the next write plays without setup again',
      () async {
    final engine = FakeEngine();
    final sink = PcmPlayerSink(engine: engine);
    sink.write(bytes(4));
    await settle();
    await sink.flush();
    sink.write(bytes(6));
    await settle();
    // 清空后引擎还在：不用重新 setup。bytes(4) 全是 0，没有淡出过渡。
    expect(engine.log, ['setup:24000:1', 'feed:4', 'clear', 'feed:6']);
  });

  test('hard clear never replays the last submitted (not necessarily heard) sample', () async {
    final engine = FakeEngine();
    final sink = PcmPlayerSink(engine: engine);
    final loud = ByteData(4)..setInt16(2, -8000, Endian.little);
    sink.write(loud.buffer.asUint8List());
    await settle();
    await sink.flush();
    expect(engine.log, ['setup:24000:1', 'feed:4', 'clear']);
  });

  test('训练带练与文本对话页走媒体外放通道（非通话模式），语音电话走通话通道', () async {
    const ch = MethodChannel('flutter_pcm_sound/methods');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final setups = <Map<Object?, Object?>>[];
    messenger.setMockMethodCallHandler(ch, (c) async {
      if (c.method == 'setup') {
        setups.add(Map<Object?, Object?>.from(c.arguments as Map));
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(ch, null));

    // 1) 文本页语音播放：媒体外放通道 + iOS playback
    final chatSink = PcmPlayerSink(voiceCommunication: false);
    chatSink.write(bytes(4));
    await settle();
    await chatSink.dispose();

    // 2) 训练带练页语音播放：安卓媒体外放通道（USAGE_MEDIA，大音量外放）+ iOS playAndRecord（含 DefaultToSpeaker）
    final trainSink = PcmPlayerSink(
      voiceCommunication: false,
      iosPlayAndRecord: true,
    );
    trainSink.write(bytes(4));
    await settle();
    await trainSink.dispose();

    // 3) 语音电话：通话通道
    final callSink = PcmPlayerSink(voiceCommunication: true);
    callSink.write(bytes(4));
    await settle();
    await callSink.dispose();

    expect(setups, hasLength(3));
    expect(setups[0]['voice_communication'], isFalse);
    expect(setups[0]['ios_audio_category'], 'playback');
    expect(setups[1]['voice_communication'], isFalse);
    expect(setups[1]['ios_audio_category'], 'playAndRecord');
    expect(setups[2]['voice_communication'], isTrue);
    expect(setups[2]['ios_audio_category'], 'playAndRecord');
  });

  test('engine failure does not throw and next write retries setup', () async {
    final engine = _FailOnceEngine();
    final sink = PcmPlayerSink(engine: engine);
    sink.write(bytes(4));
    await settle();
    sink.write(bytes(6));
    await settle();
    expect(engine.log.where((e) => e.startsWith('setup')), hasLength(2));
    expect(engine.log, contains('feed:6'));
  });
}

class _FailOnceEngine extends FakeEngine {
  bool failed = false;

  @override
  Future<void> setup({required int sampleRate, required int channels}) async {
    log.add('setup:$sampleRate:$channels');
    if (!failed) {
      failed = true;
      throw StateError('boom');
    }
  }
}
