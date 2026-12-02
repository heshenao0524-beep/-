import 'dart:typed_data';

import 'package:flutter_lina/voice/realtime/audio_sink.dart';
import 'package:flutter_lina/voice/realtime/qwen_realtime_bridge.dart';
import 'package:flutter_lina/voice/realtime/realtime_bridge.dart';

class _Silent implements AudioSink {
  @override
  void write(Uint8List pcm16) {}
  @override
  Future<void> flush() async {}
}

// Independent transcription session: only the waveform, never the expected
// words, prompts, model transcript, or device microphone.
Future<String> listenToSyntheticSource(Uint8List pcm) async {
  final q = QwenRealtimeBridge(audioSink: _Silent());
  final parts = <String>[];
  final sub = q.events.listen((e) {
    if (e is UserTranscript) parts.add(e.text);
  });
  try {
    await q.connect(systemPrompt: '请聆听中文语音。', tools: const []);
    q.setListenMode(ListenMode.intentOnly);
    final src = ByteData.sublistView(pcm);
    final frames = pcm.length ~/ 6;
    final out = ByteData(frames * 4);
    for (var i = 0; i < frames; i++) {
      final a = src.getInt16(i * 6, Endian.little),
          b = src.getInt16(i * 6 + 2, Endian.little),
          c = src.getInt16(i * 6 + 4, Endian.little);
      out.setInt16(i * 4, (2 * a + b) ~/ 3, Endian.little);
      out.setInt16(i * 4 + 2, (b + 2 * c) ~/ 3, Endian.little);
    }
    final input =
        (BytesBuilder()
              ..add(Uint8List(9600))
              ..add(out.buffer.asUint8List())
              ..add(Uint8List(64000)))
            .takeBytes();
    for (var i = 0; i + 1280 <= input.length; i += 1280) {
      q.pushMicAudio(Uint8List.sublistView(input, i, i + 1280));
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    await Future<void>.delayed(const Duration(seconds: 2));
    return parts.join();
  } finally {
    await sub.cancel();
    await q.close();
  }
}
