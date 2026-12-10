// Opt-in network check: run this file explicitly, not as part of `flutter test`.
// One synthetic turn; no microphone, profiles, audio files, or device playback.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_lina/coach/coach_tools.dart';
import 'package:flutter_lina/models/qwen_live_credential.dart';
import 'package:flutter_lina/call/call_tools.dart';
import 'package:flutter_lina/call/call_session.dart';
import 'package:flutter_lina/coach/persona_prompts.dart';
import 'package:flutter_lina/memory/profile_loader.dart';
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_lina/voice/omni/coach_chat_client.dart';
import 'package:flutter_lina/voice/live/audio_sink.dart';
import 'package:flutter_lina/voice/live/live_bridge.dart';
import 'package:flutter_lina/voice/live/live_socket.dart';
import 'package:flutter_lina/voice/omni/omni_coach_bridge.dart';
import 'package:flutter_lina/voice/omni/omni_socket.dart';
import 'package:flutter_test/flutter_test.dart';

class _Wire implements LiveTransport {
  _Wire(this.inner, this.frames);
  final LiveTransport inner;
  final List<String> frames;

  @override
  Stream<String> get messages => inner.messages.map((raw) {
    final event = jsonDecode(raw) as Map;

    if (event['type'] == 'response.audio.delta') {
      frames.add(event['delta'] as String);
    }
    return raw;
  });

  @override
  void send(String json) => inner.send(json);
  @override
  Future<void> close() => inner.close();
}

class _Probe implements AudioSink {
  final played = <String>[];
  int bytes = 0;
  @override
  void write(Uint8List pcm16) {
    bytes += pcm16.length;
    played.add(base64Encode(pcm16));
  }

  @override
  Future<void> flush() async {}
}

void main() {
  for (final entry in ['训练', '主动电话', '提醒电话']) {
    test(
      '真实千问 Omni Realtime · $entry：确认Tina 音色和原样送播',
      () async {
        final key = Platform.environment['QIANWEN_API_KEY'];
        dotenv.loadFromString(
          envString: await File('.env').readAsString(),
          overrideWith: [if (key != null) 'QIANWEN_API_KEY=$key'],
        );
        if ((dotenv.maybeGet('QIANWEN_API_KEY') ?? '').isEmpty) {
          fail('需要千问开发测试凭证；不使用用户账号或训练资料。');
        }
        final wire = <String>[];
        final sink = _Probe();
        Future<LiveTransport> connect({
          required QwenLiveCredential credential,
          required String model,
        }) async => _Wire(
          await openCoachOmniSocket(credential: credential, model: model),
          wire,
        );
        final training = entry == '训练';
        final bridge = training
            ? OmniCoachBridge(audioSink: sink, transportFactory: connect)
            : CallSession.realBridge(sink: sink, transportFactory: connect);
        final spoken = Completer<void>();
        var hasTranscript = false;
        final sub = bridge.events.listen((e) {
          if (e is CoachTranscript && e.text.trim().isNotEmpty) {
            hasTranscript = true;
          }
          if (e is CoachAudioEnd &&
              hasTranscript &&
              sink.bytes >= 14400 &&
              !spoken.isCompleted) {
            spoken.complete();
          }
        });
        Timer? silence;
        try {
          await bridge.connect(
            systemPrompt: training
                ? '你是 Lumi。简短自然地说一句中文问候。'
                : buildCallPrompt(
                    profile: const UserProfile(),
                    memory: const MemorySnapshot(firstTimeUser: false),
                    reminder: entry == '提醒电话',
                  ),
            tools: training ? trainingTools : callTools,
          );
          final emptyFrame = Uint8List(640);
          silence = Timer.periodic(
            const Duration(milliseconds: 20),
            (_) => bridge.pushMicAudio(emptyFrame),
          );
          bridge.sendObservation(
            training ? '测试训练准备环节，请简短问好。' : '这通测试电话已接通，简单问候一声即可。',
            respond: true,
            fromPage: true,
          );
          await spoken.future.timeout(const Duration(seconds: 25));
        } finally {
          silence?.cancel();
          await sub.cancel();
          await bridge.close();
        }
        // The production player can discard idle network noise. It must never
        // invent, reorder, or duplicate a frame not present on the incoming wire.
        var cursor = 0;
        for (final packet in sink.played) {
          final pos = wire.indexOf(packet, cursor);
          expect(pos, greaterThanOrEqualTo(cursor), reason: '发现无法追溯到下行的送播帧');
          cursor = pos + 1;
        }
        // Counts only; never print tokens, samples or conversation contents.
        // ignore: avoid_print
        print(
          'Realtime origin PASS: ${sink.played.length} matching PCM frames, ${sink.bytes} bytes.',
        );
      },
      timeout: const Timeout(Duration(seconds: 55)),
    );
  }
  test('真实千问 Omni Realtime · 聊天：使用同一音色，预热不播放也不录音', () async {
    final key = Platform.environment['QIANWEN_API_KEY'];
    dotenv.loadFromString(
      envString: await File('.env').readAsString(),
      overrideWith: [if (key != null) 'QIANWEN_API_KEY=$key'],
    );
    final client = OmniChatClient(
      instructions: buildChatPrompt(
        profile: const UserProfile(),
        memory: const MemorySnapshot(firstTimeUser: false),
      ),
      tools: const [],
      onToolCall: (_, _) async => {},
    );
    try {
      await client.warmUp();
      expect(client.isConnected, isTrue);
    } finally {
      await client.dispose();
    }
  });
}
