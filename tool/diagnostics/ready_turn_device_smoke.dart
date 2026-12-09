// Manual device-only entry point. Never the App's default main.
// Uses the device's normal app login; no mic/camera, training records, or memory writes.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_lina/app/app_session.dart';
import 'package:flutter_lina/app/cache.dart';
import 'package:flutter_lina/coach/coach_prompts.dart';
import 'package:flutter_lina/coach/coach_tools.dart';
import 'package:flutter_lina/coach/coach_session.dart';
import 'package:flutter_lina/coach/orchestrator.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/voice/live/audio_sink.dart';
import 'package:flutter_lina/voice/live/qwen_live_bridge.dart';
import 'package:flutter_lina/voice/live/live_bridge.dart';

import 'synthetic_source_asr.dart';

class _SilentSink implements AudioSink {
  BytesBuilder? capture;
  @override
  void write(Uint8List pcm16) => capture?.add(pcm16);
  @override
  Future<void> flush() async {}
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    const MaterialApp(
      home: Scaffold(body: Center(child: Text('准备确认联调 · 不使用摄像头或麦克风'))),
    ),
  );
  await dotenv.load();
  await Cache.initialize();
  final account = AppSession();
  final sink = _SilentSink();
  final primary = QwenLiveBridge(audioSink: sink);
  try {
    if (!await account.restore()) throw StateError('login required');
    await primary.connect(
      systemPrompt: buildTrainingPrompt(
        const TrainingPromptInput(currentAction: '蝴蝶机夹胸'),
      ),
      tools: trainingTools,
    );
    const pcm = String.fromEnvironment('READY_SMOKE_PCM');
    if (pcm.isEmpty) throw StateError('READY_SMOKE_PCM fixture required');
    await _checkVoice(primary, sink, base64Decode(pcm));
  } catch (e) {
    debugPrint('[ReadySmoke] stopped ${e.runtimeType}');
  } finally {
    await primary.close();
    account.dispose();
  }
}

/// Optional synthesized affirmative, 16 kHz mono PCM16; not a recording of the tester.
Future<void> _checkVoice(
  QwenLiveBridge bridge,
  _SilentSink sink,
  Uint8List sample,
) async {
  final machine = TrainingStateMachine(
    initial: TrainingState.prepareReadyCheck,
  );
  final coach = CoachSession(
    machine: machine,
    bridge: bridge,
    orchestrator: Orchestrator(bridge: bridge, machine: machine),
  );
  final asked = Completer<CoachReplyComplete>(),
      countdown = Completer<CoachReplyComplete>();
  final stopwatch = Stopwatch()..start();
  int? heardMs, verdictMs, firstPcmMs;
  String? countdownId;
  var speechStarts = 0, finalTranscripts = 0;
  final sub = bridge.events.listen((e) {
    if (e is CoachReplyComplete) {
      if (!asked.isCompleted) {
        asked.complete(e);
      } else if (!countdown.isCompleted && e.responseId == countdownId) {
        countdown.complete(e);
      }
    }
    if (e is UserSpeechStart) speechStarts++;
    if (e is UserTranscript) {
      heardMs = stopwatch.elapsedMilliseconds;
      finalTranscripts++;
    }
  });
  coach.onReadyConfirmed = () {
    if (!machine.tryGo(TrainingState.prepareCountdown)) return;
    verdictMs = stopwatch.elapsedMilliseconds;
    sink.capture = BytesBuilder();
    coach.beginCountdown(
      expiresAt: DateTime.now().add(const Duration(seconds: 5)),
      onPlaybackStart: (rid) {
        countdownId = rid;
        firstPcmMs = stopwatch.elapsedMilliseconds;
      },
    );
  };
  try {
    coach.askReady(
      exerciseName: '夹胸',
      firstExerciseOfDay: true,
      targetReps: 12,
      totalSets: 3,
    );
    final question = await asked.future.timeout(const Duration(seconds: 10));
    await Future<void>.delayed(Duration(milliseconds: question.audioMs));
    final audio =
        (BytesBuilder()
              ..add(Uint8List(12800))
              ..add(sample)
              ..add(Uint8List(64000)))
            .takeBytes();
    for (var i = 0; i + 1280 <= audio.length; i += 1280) {
      bridge.pushMicAudio(Uint8List.sublistView(audio, i, i + 1280));
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    final reply = await countdown.future.timeout(const Duration(seconds: 10));
    final pcm = sink.capture!.takeBytes();
    sink.capture = null;
    if (pcm.length ~/ 48 != reply.audioMs) throw StateError('mixed replies');
    final asr = await listenToSyntheticSource(pcm);
    debugPrint(
      '[ReadySmoke] confirmedAfterTranscriptMs=${verdictMs! - heardMs!} '
      'firstPcmAfterTranscriptMs=${firstPcmMs! - heardMs!} audioMs=${reply.audioMs} '
      'model=${reply.text} independentSourceASR=$asr',
    );
    // This is a test of coach OUTPUT, not the production user-intent gate.
    bool hasLeadAndCount(String t) =>
        RegExp(r'[\u4e00-\u9fff].*?[3三].*?[2二].*?[1一].*?开始').hasMatch(t);
    if (!hasLeadAndCount(reply.text) || !hasLeadAndCount(asr)) {
      throw StateError('acknowledgment and countdown not both verified');
    }
  } finally {
    debugPrint(
      '[ReadySmoke] syntheticAudio state=${machine.state.name} speechStarts=$speechStarts transcripts=$finalTranscripts',
    );
    await sub.cancel();
    await coach.dispose();
  }
}
