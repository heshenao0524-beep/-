// Android diagnostic entry point only. Synthetic exercise facts; no microphone,
// camera, training record or memory access. Only this build saves model output.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_lina/app/app_session.dart';
import 'package:flutter_lina/app/cache.dart';
import 'package:flutter_lina/coach/coach_prompts.dart';
import 'package:flutter_lina/coach/coach_session.dart';
import 'package:flutter_lina/coach/coach_tools.dart';
import 'package:flutter_lina/coach/orchestrator.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/voice/realtime/pcm_player_sink.dart';
import 'package:flutter_lina/voice/realtime/qwen_realtime_bridge.dart';
import 'package:flutter_lina/voice/realtime/realtime_bridge.dart';
import 'package:flutter_lina/voice/realtime/realtime_socket.dart';
import 'package:path_provider/path_provider.dart';

import 'synthetic_source_asr.dart';

const _native = MethodChannel('flutter_pcm_sound/methods');

// Tap server PCM before any app gates, transcript processing or playback.
class _Tap implements RealtimeTransport {
  _Tap(this.inner, this.byReply);
  final RealtimeTransport inner;
  final Map<String, BytesBuilder> byReply;
  @override
  Stream<String> get messages => inner.messages.map((s) {
    final event = jsonDecode(s) as Map;
    if (event['type'] == 'session.output_audio.delta') {
      byReply
          .putIfAbsent('live-stream', BytesBuilder.new)
          .add(base64Decode(event['delta'] as String));
    }
    if (event['type'] == 'response.audio.delta') {
      byReply
          .putIfAbsent(event['response_id'] as String, BytesBuilder.new)
          .add(base64Decode(event['delta'] as String));
    }
    if (event['type'] == 'response.done') {
      final response = event['response'] as Map;
      debugPrint(
        '[DemoProbe] generation status=${response['status']} '
        'reason=${response['status_details']?['reason']} tokens=${response['usage']?['output_tokens']}',
      );
    }
    return s;
  });
  @override
  void send(String json) => inner.send(json);
  @override
  Future<void> close() => inner.close();
}

class _LiveTap extends _Tap implements LiveWire {
  _LiveTap(super.inner, super.byReply);
}

int _crc32(Uint8List bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    crc ^= byte;
    for (var j = 0; j < 8; j++) {
      crc = (crc >>> 1) ^ ((crc & 1) != 0 ? 0xedb88320 : 0);
    }
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}

Future<void> _saveWav(String label, Uint8List pcm) async {
  final h = ByteData(44);
  final out = h.buffer.asUint8List();
  void tag(int i, String t) => out.setRange(i, i + 4, ascii.encode(t));
  tag(0, 'RIFF');
  h.setUint32(4, pcm.length + 36, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  h.setUint32(16, 16, Endian.little);
  h.setUint16(20, 1, Endian.little);
  h.setUint16(22, 1, Endian.little);
  h.setUint32(24, 24000, Endian.little);
  h.setUint32(28, 48000, Endian.little);
  h.setUint16(32, 2, Endian.little);
  h.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  h.setUint32(40, pcm.length, Endian.little);
  final dir = await getTemporaryDirectory();
  await File('${dir.path}/lina-demo-$label.wav').writeAsBytes(
    (BytesBuilder()
          ..add(out)
          ..add(pcm))
        .takeBytes(),
    flush: true,
  );
}

Future<void> _sample(String label, {bool switching = false}) async {
  final raw = <String, BytesBuilder>{};
  final sink = PcmPlayerSink(voiceCommunication: true);
  final bridge = QwenRealtimeBridge(
    audioSink: sink,
    transportFactory: ({required credential, required model}) async {
      final wire = await openQwenSocket(credential: credential, model: model);
      return wire is LiveWire ? _LiveTap(wire, raw) : _Tap(wire, raw);
    },
  );
  final machine = TrainingStateMachine();
  final coach = CoachSession(
    machine: machine,
    bridge: bridge,
    orchestrator: Orchestrator(bridge: bridge, machine: machine),
  );
  const name = '蝴蝶机夹胸';
  late Uint8List pcm;
  try {
    await _native.invokeMethod('enablePlaybackProbe');
    await bridge.connect(
      systemPrompt: buildTrainingPrompt(
        const TrainingPromptInput(
          currentAction: name,
          stageHint: '正在看动作演示，未开始检测',
        ),
      ),
      tools: trainingTools,
    );
    final complete = bridge.events
        .where((e) => e is CoachReplyComplete)
        .cast<CoachReplyComplete>()
        .first
        .timeout(const Duration(seconds: 20));
    var acknowledged = false;
    coach.introduceDemo(
      exerciseName: name,
      switchingExercise: switching,
      firstSession: !switching,
      onPlaybackStart: () => acknowledged = true,
      keyPoints: const ['留意手腕的位置'],
    );
    final reply = await complete;
    pcm = (raw[reply.responseId] ?? raw['live-stream'])!.takeBytes();
    await _saveWav(label, pcm);
    final expected = _crc32(pcm), until = Stopwatch()..start();
    Map stats;
    do {
      stats = (await _native.invokeMapMethod<String, Object?>(
        'playbackProbe',
      ))!;
      if (stats['writeFailed'] == true ||
          (stats['playedFrames'] as int) * 2 >= pcm.length) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 80));
    } while (until.elapsedMilliseconds < 4000 + pcm.length ~/ 48);
    final pass =
        stats['writeFailed'] == false &&
        expected == stats['crc32'] &&
        pcm.length == stats['writtenBytes'] &&
        pcm.length == (stats['playedFrames'] as int) * 2;
    debugPrint(
      '[DemoProbe] $label reply=${reply.responseId} sourceBytes=${pcm.length} sourceCrc=$expected stats=$stats digitalMatch=$pass stageAcknowledged=$acknowledged transcript=${reply.text}',
    );
    if (!pass) throw StateError('Digital output mismatch');
  } finally {
    await coach.dispose();
    await bridge.close();
    await sink.dispose();
  }
  final heard = await listenToSyntheticSource(pcm);
  debugPrint('[DemoProbe] $label independentSourceASR=$heard');
  if (!heard.contains(name)) {
    throw StateError('Exercise name not independently recognized');
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    const MaterialApp(
      home: Scaffold(body: Center(child: Text('Lina 开场输出联调，不采集麦克风或摄像头'))),
    ),
  );
  final account = AppSession();
  try {
    await dotenv.load();
    await Cache.initialize();
    if (!await account.restore()) throw StateError('Login required');
    await _sample('first');
    await _sample('switch', switching: true);
    debugPrint('[DemoProbe] complete');
  } catch (e) {
    debugPrint('[DemoProbe] stopped: ${e.runtimeType} $e');
  } finally {
    account.dispose();
  }
}
