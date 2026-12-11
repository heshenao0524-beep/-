import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_lina/voice/live/pcm_player_sink.dart';
import 'package:flutter_lina/voice/live/voice_pcm_conditioner.dart';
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
  test('call and training keep their OS routing but produce byte-identical conditioned audio', () async {
    const ch = MethodChannel('flutter_pcm_sound/methods');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final output = <Uint8List>[], routes = <bool>[];
    messenger.setMockMethodCallHandler(ch, (c) async {
      if (c.method == 'setup') routes.add(c.arguments['voice_communication']);
      if (c.method == 'feed') output.add(c.arguments['buffer']);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(ch, null));
    final fixture = Uint8List.fromList(List.generate(2048, (i) => (i * 43) % 256));
    for (final call in [true, false]) {
      final sink = PcmPlayerSink(voiceCommunication: call);
      sink.write(fixture);
      await settle();
      await sink.dispose();
    }
    expect(routes, [true, false]);
    expect(output, hasLength(2));
    expect(output[0], orderedEquals(output[1]));
    expect(output[0], isNot(orderedEquals(fixture)));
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

  group('VoicePcmConditioner 声学柔化与防削顶调理', () {
    Uint8List sineWave(int sr, double hz, double amp, int samples) {
      final out = Uint8List(samples * 2);
      final bd = ByteData.sublistView(out);
      for (var i = 0; i < samples; i++) {
        final v = (amp * math.sin(2.0 * math.pi * hz * i / sr)).round().clamp(
          -32768,
          32767,
        );
        bd.setInt16(i * 2, v, Endian.little);
      }
      return out;
    }

    double rmsAfterWarmup(Uint8List pcm, {int skipSamples = 400}) {
      final bd = ByteData.sublistView(pcm);
      final total = pcm.length ~/ 2;
      var sum = 0.0;
      var count = 0;
      for (var i = skipSamples; i < total; i++) {
        final s = bd.getInt16(i * 2, Endian.little).toDouble();
        sum += s * s;
        count++;
      }
      return math.sqrt(sum / math.max(1, count));
    }

    test('句首阶跃起音施加 5ms 微淡入消除爆音，flush/reset 后重新生效', () {
      final cond = VoicePcmConditioner(sampleRate: 24000);
      final step = Uint8List(400);
      final inBd = ByteData.sublistView(step);
      for (var i = 0; i < 200; i++) {
        inBd.setInt16(i * 2, 10000, Endian.little);
      }
      final out = ByteData.sublistView(cond.process(step));
      // 首采样被余弦微淡入显著压低，避免 0 -> 10000 垂直阶跃咔哒声；5ms（120 采样）后恢复饱满幅度。
      expect(out.getInt16(0, Endian.little).abs(), lessThan(500));
      expect(out.getInt16(160 * 2, Endian.little).abs(), greaterThan(7000));

      cond.reset();
      final outAfterReset = ByteData.sublistView(cond.process(step));
      expect(outAfterReset.getInt16(0, Endian.little).abs(), lessThan(500));
    });

    test('保留 320Hz 人声基频饱满度，温和衰减 3.4kHz/6.5kHz 刺耳齿音且限制极端高幅峰值不削顶', () {
      final condWarm = VoicePcmConditioner(sampleRate: 24000);
      final warmIn = sineWave(24000, 320.0, 9000.0, 2400);
      final warmOut = condWarm.process(warmIn);

      final condHarsh = VoicePcmConditioner(sampleRate: 24000);
      final harshIn = sineWave(24000, 3400.0, 9000.0, 2400);
      final harshOut = condHarsh.process(harshIn);

      final condSibilant = VoicePcmConditioner(sampleRate: 24000);
      final sibIn = sineWave(24000, 6800.0, 9000.0, 2400);
      final sibOut = condSibilant.process(sibIn);

      final warmRms = rmsAfterWarmup(warmOut);
      final harshRms = rmsAfterWarmup(harshOut);
      final sibRms = rmsAfterWarmup(sibOut);
      // 3.4kHz 刺耳区与 6.8kHz 齿音区能量明显低于 320Hz 基频温暖区
      expect(harshRms, lessThan(warmRms * 0.78));
      expect(sibRms, lessThan(warmRms * 0.80));

      // 极端过热输入（峰值 30000，约 -0.8 dBFS）被软拐点平滑压在 18500 安全余量内，绝不触发扬声器饱和
      final condHot = VoicePcmConditioner(sampleRate: 24000);
      final hotOut = ByteData.sublistView(
        condHot.process(sineWave(24000, 400.0, 30000.0, 2400)),
      );
      var maxAbs = 0;
      for (var i = 0; i < hotOut.lengthInBytes; i += 2) {
        final v = hotOut.getInt16(i, Endian.little).abs();
        if (v > maxAbs) maxAbs = v;
      }
      expect(maxAbs, lessThanOrEqualTo(18500));
      expect(maxAbs, greaterThan(14000));
    });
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
