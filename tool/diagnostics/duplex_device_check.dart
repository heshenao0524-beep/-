// USB debug-only. Input must be a synthetic 16 kHz fixture asking about water.
// No microphone, camera, speaker audio, training mutations or transcript logs.
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lina/call/call_session.dart';
import 'package:flutter_lina/voice/realtime/audio_sink.dart';
import 'package:flutter_lina/voice/realtime/pcm_player_sink.dart';
import 'package:flutter_lina/voice/realtime/qwen_realtime_bridge.dart';
import 'package:flutter_lina/voice/realtime/realtime_bridge.dart';

class _Meter implements AudioSink {
  final watch = Stopwatch()..start();
  int? first, lastVoice, injected, quietAfterOverlap;
  int clears = 0, quietBytes = 0;
  @override
  void write(Uint8List bytes) {
    final data = ByteData.sublistView(bytes);
    final now = watch.elapsedMilliseconds;
    for (int i = 0, n = 0; i + 1 < bytes.length; i += 2) {
      if (data.getInt16(i, Endian.little).abs() > 500 && ++n >= 8) {
        first ??= now;
        lastVoice = now;
        quietBytes = 0;
        return;
      }
    }
    if (injected != null && lastVoice != null) {
      quietBytes += bytes.length;
      if (quietBytes >= 320 * 48) quietAfterOverlap ??= now - injected!;
    }
  }

  @override
  Future<void> flush() async {
    clears++;
  }
}

Future<void> _hardwareClear() async {
  const native = MethodChannel('flutter_pcm_sound/methods');
  final engine = FlutterPcmEngine(voiceCommunication: true);
  Future<int> head() async =>
      (await native.invokeMapMethod<String, Object?>(
            'playbackProbe',
          ))!['playedFrames']
          as int;
  try {
    await engine.setup(sampleRate: 24000, channels: 1);
    await engine.feed(Uint8List(96000)); // Two seconds of *digital silence*.
    int before = 0;
    for (int i = 0; i < 20 && before == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
      before = await head();
    }
    final clear = Stopwatch()..start();
    await engine.clear();
    clear.stop();
    final atClear = await head();
    await Future<void>.delayed(const Duration(milliseconds: 180));
    final idle = await head();
    await engine.feed(Uint8List(24000));
    await Future<void>.delayed(const Duration(milliseconds: 340));
    final resumed = await head();
    final ok =
        before > 0 && before < 48000 && idle == atClear && resumed > idle;
    debugPrint(
      '[LinaDuplex] nativeClear=$ok ackMs=${clear.elapsedMilliseconds} head=$before/$atClear/$idle/$resumed',
    );
    if (!ok) throw StateError('nativeClear');
  } finally {
    await engine.release();
  }
}

Future<void> checkDeviceDuplex(Uint8List clip) async {
  await _hardwareClear();
  for (final call in [true, false]) {
    final sink = _Meter();
    final b = call
        ? CallSession.realBridge(sink: sink)
        : QwenRealtimeBridge(audioSink: sink);
    int? firstInput, answered;
    var offset = 0;
    final sub = b.events.listen((e) {
      if (sink.injected == null) return;
      if (e is UserSpeechStart) {
        firstInput ??= sink.watch.elapsedMilliseconds - sink.injected!;
      }
      // Test oracle for this fixture only; no matching logic in the product.
      if (e is CoachTranscript && e.text.contains('水')) {
        answered ??= sink.watch.elapsedMilliseconds - sink.injected!;
      }
    });
    Timer? clock;
    try {
      if (!call) b.setListenMode(ListenMode.intentOnly);
      await b.connect(systemPrompt: '你是教练Lina。用户换话题时优先回答他的新问题。', tools: []);
      final quiet = Uint8List(640);
      clock = Timer.periodic(const Duration(milliseconds: 20), (_) {
        final now = sink.watch.elapsedMilliseconds;
        if (sink.injected == null &&
            sink.first != null &&
            now - sink.first! >= 900 &&
            now - sink.lastVoice! < 180) {
          sink.injected = now;
        }
        if (sink.injected == null || offset >= clip.length) {
          b.pushMicAudio(quiet);
          return;
        }
        final n = (clip.length - offset).clamp(0, 640);
        b.pushMicAudio(Uint8List(640)..setRange(0, n, clip, offset));
        offset += n;
      });
      void opening() => b.sendObservation(
        '请开始详细讲解热身的动作步骤，现在从第一步开始。',
        respond: true, fromPage: !call, priority: ObservationPriority.high,
      );
      opening();
      var openings = 1;
      final openingAt = sink.watch.elapsedMilliseconds;
      final until = DateTime.now().add(const Duration(seconds: 22));
      while (DateTime.now().isBefore(until) && answered == null) {
        // The real demo page allows one retry after 8s without a start. Never
        // retry an active exchange; surface the count rather than hiding a miss.
        if (!call && openings == 1 && sink.first == null &&
            sink.watch.elapsedMilliseconds - openingAt >= 8000) {
          openings++; opening();
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      debugPrint(
        '[LinaDuplex] mode=${call ? "call" : "demo"} openings=$openings injected=${offset == clip.length} asrMs=$firstInput firstQuiet320Ms=${sink.quietAfterOverlap} answeredWater=${answered != null} flushes=${sink.clears}',
      );
    } finally {
      clock?.cancel();
      await sub.cancel();
      await b.close();
    }
  }
}
