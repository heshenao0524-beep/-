// Debug-only entry: run normal Lina, with a one-shot, synthetic check explicitly
// requested over USB. No mic, account data, playback or training state writes.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'duplex_device_check.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter_lina/call/call_session.dart';
import 'package:flutter_lina/main.dart' as app;
import 'package:flutter_lina/coach/ready_turn.dart';
import 'package:flutter_lina/voice/realtime/audio_sink.dart';
import 'package:flutter_lina/voice/realtime/qwen_realtime_bridge.dart';
import 'package:flutter_lina/voice/realtime/realtime_bridge.dart';
import 'package:flutter_lina/voice/realtime/live_endpoint.dart';
import 'package:flutter_lina/voice/realtime/realtime_session.dart';
import 'package:flutter_lina/voice/realtime/realtime_socket.dart';
import 'package:path_provider/path_provider.dart';

Future<void> main() async {
  await app.main();
  if (useLiveDeviceToken && Platform.isAndroid) unawaited(_probe());
}

Future<void> _probe() async {
  try {
    final dir = await getTemporaryDirectory();
    final overlap = File('${dir.path}/qianwen-duplex-synthetic.pcm');
    if (await overlap.exists()) {
      try {
        if (await overlap.length() <= 320000) {
          final clip = await overlap.readAsBytes();
          await overlap.delete();
          if (clip.isNotEmpty && clip.length.isEven) await checkDeviceDuplex(clip);
        }
      } finally { if (await overlap.exists()) await overlap.delete(); }
      return;
    }
    final timing = File('${dir.path}/qianwen-live-latency.once');
    if (await timing.exists()) {
      await timing.delete();
      final fixture = File('${dir.path}/qianwen-latency-synthetic.pcm');
      Uint8List? clip;
      if (await fixture.exists()) {
        if (await fixture.length() <= 320000) clip = await fixture.readAsBytes();
        await fixture.delete();
      }
      for (final call in [false, true]) {
        final verifier = ReadyTurnVerifier()..prime();
        try {
          await _opening(call);
          final watch = Stopwatch()..start();
          final d = await verifier.decide(
            call ? '我刚说可以，但是等一下，先别开始。' : '就位了，现在可以开始。',
            '准备开始这组了吗？',
          );
          debugPrint('[LinaLiveProbe] ready expected=${call ? "converse" : "confirm"} actual=${d.name} warmMs=${watch.elapsedMilliseconds}');
        } finally {
          verifier.reset();
        }
      }
      if (clip != null && clip.isNotEmpty && clip.length.isEven) {
        await _speechTurn(clip);
      }
      return;
    }
    final marker = File('${dir.path}/qianwen-live-probe.once');
    if (!await marker.exists()) return;
    await marker.delete();
    final sample = File('${dir.path}/qianwen-probe-synthetic.pcm');
    try {
      await _check(null);
    } finally {
      if (await sample.exists()) {
        final pcm = await sample.readAsBytes();
        await sample.delete();
        await _check(pcm);
      }
    }
    for (final (utterance, expected) in [
      ('我已就位，现在开始吧。', ReadyDecision.confirm),
      ('可以了，等等，先别开始。', ReadyDecision.converse),
    ]) {
      try {
        final verdict = await decideReadyWithQwen(utterance, '这组准备好了吗？');
        debugPrint(
          '[LinaLiveProbe] ready expected=${expected.name} actual=${verdict.name}',
        );
      } catch (e) {
        debugPrint(
          '[LinaLiveProbe] ready expected=${expected.name} failed=${e.runtimeType}',
        );
      }
    }
  } catch (e) {
    debugPrint('[LinaLiveProbe] failed ${e.runtimeType}');
  }
}

// Production bridge, but no call/session UI, no mic/recorder and no speaker.
class _Discard implements AudioSink {
  final first = Completer<void>();
  void Function()? onPcm;
  @override
  void write(Uint8List pcm16) {
    if (!first.isCompleted) first.complete();
    onPcm?.call();
  }
  @override
  Future<void> flush() async {}
}

Future<void> _speechTurn(Uint8List fixture) async {
  final sink = _Discard(), b = CallSession.realBridge(sink: sink, transportFactory: ({
    required credential, required model,
  }) async => _FixtureTimeline(await openQwenSocket(credential: credential, model: model)));
  final watch = Stopwatch()..start(), end = Completer<int>(), voice = Completer<int>();
  final inputSeen = Completer<void>();
  var offset = 0;
  final sub = b.events.listen((e) {
    if (e is UserSpeechStart && !inputSeen.isCompleted) inputSeen.complete();
    if (e is CoachAudioStart && end.isCompleted && !voice.isCompleted) {
      voice.complete(watch.elapsedMilliseconds);
    }
  });
  Timer? clock;
  try {
    await b.connect(systemPrompt: '你是中文教练 Lina，听对方说完后用一句话回答。', tools: []);
    final quiet = Uint8List(640);
    clock = Timer.periodic(const Duration(milliseconds: 20), (_) {
      if (offset >= fixture.length) {
        b.pushMicAudio(quiet);
        return;
      }
      final next = (offset + 640).clamp(0, fixture.length);
      final block = Uint8List(640)..setRange(0, next - offset, fixture, offset);
      b.pushMicAudio(block);
      offset = next;
      if (offset == fixture.length) end.complete(watch.elapsedMilliseconds);
    });
    final last = await end.future.timeout(const Duration(seconds: 14));
    final first = await voice.future.timeout(const Duration(seconds: 10));
    await inputSeen.future.timeout(const Duration(seconds: 5));
    // Keep receiving across the delayed transcript; make a false interruption observable.
    await Future<void>.delayed(const Duration(milliseconds: 600));
    debugPrint('[LinaLiveProbe] synthetic=call_speech lastInputToReplyStartMs=${first - last}');
  } finally {
    clock?.cancel();
    await sub.cancel();
    await b.close();
  }
}

// Synthetic-only diagnosis: timeline coordinates, never transcript content.
class _FixtureTimeline implements LiveWire {
  _FixtureTimeline(this.inner);
  final RealtimeTransport inner;
  @override
  Stream<String> get messages => inner.messages.map((raw) {
    final e = jsonDecode(raw) as Map;
    final type = e['type'];
    if (type == 'session.input_transcript.delta' || type == 'session.output_transcript.delta') {
      debugPrint('[LinaLiveProbe] wire=$type start=${e['start_ms']} end=${e['end_ms']}');
    }
    return raw;
  });
  @override
  void send(String json) => inner.send(json);
  @override
  Future<void> close() => inner.close();
}

Future<void> _opening(bool call) async {
  final sink = _Discard();
  final b = call ? CallSession.realBridge(sink: sink) : QwenRealtimeBridge(audioSink: sink);
  Timer? clock;
  final watch = Stopwatch()..start();
  try {
    await b.connect(systemPrompt: '你是中文教练 Lina，用一句话自然开场。', tools: []);
    final connected = watch.elapsedMilliseconds;
    final silence = Uint8List(640);
    clock = Timer.periodic(const Duration(milliseconds: 20), (_) => b.pushMicAudio(silence));
    final sent = watch.elapsedMilliseconds;
    b.sendObservation(call ? '[观察] 用户拨来的电话刚接通，请简短问好。' : '[观察] 用户刚打开动作示范，请用一句话开始带教。',
        fromPage: !call, respond: true, priority: ObservationPriority.high);
    await sink.first.future.timeout(const Duration(seconds: 10));
    debugPrint('[LinaLiveProbe] synthetic=${call ? "call" : "train"} connectMs=$connected promptToSinkMs=${watch.elapsedMilliseconds - sent}');
  } finally {
    clock?.cancel();
    await b.close();
  }
}

Future<void> _check(Uint8List? sample) async {
  final mode = sample == null ? 'typed' : 'synthetic_speech';
  final wire = await openQwenSocket(
    credential: await fetchRealtimeCredential(),
    model: liveVoiceModel,
  );
  final session = RealtimeSession(transport: wire, logArea: 'phone-probe');
  Timer? clock;
  try {
    await session.configure(
      instructions: '你是中文教练，用一句话自然回答。',
      turnDetection: null,
    );
    debugPrint('[LinaLiveProbe] $mode session.updated $liveVoiceModel client');
    final sub = session.events.listen((e) {
      if (e is CoachTextDelta && e.text.trim().isNotEmpty) {
        debugPrint('[LinaLiveProbe] $mode subtitle');
      }
    });
    try {
      final audio = session.events
          .where((e) => e is CoachAudioDelta && e.pcm.any((b) => b != 0))
          .first
          .timeout(const Duration(seconds: 15));
      final silence = Uint8List(640);
      int offset = 0;
      clock = Timer.periodic(const Duration(milliseconds: 20), (_) {
        if (sample != null && offset < sample.length) {
          final block = Uint8List(640);
          final n = (sample.length - offset).clamp(0, 640);
          block.setRange(0, n, sample, offset);
          offset += n;
          session.appendAudio(block);
        } else {
          session.appendAudio(silence);
        }
      });
      if (sample == null) session.responseCreate(liveInstruction: '请说一声你好。');
      final first = await audio as CoachAudioDelta;
      debugPrint(
        '[LinaLiveProbe] $mode received_pcm24k bytes=${first.pcm.length}',
      );
    } catch (e) {
      debugPrint('[LinaLiveProbe] $mode no_audio ${e.runtimeType}');
    } finally {
      clock?.cancel();
      await sub.cancel();
    }
  } finally {
    await session.close();
  }
}
