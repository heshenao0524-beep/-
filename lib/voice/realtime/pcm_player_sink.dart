import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_pcm_sound/flutter_pcm_sound.dart';

import 'audio_sink.dart';

/// 底层流式 PCM 播放引擎。抽出来是为了单测不依赖原生插件。
abstract interface class PcmEngine {
  Future<void> setup({required int sampleRate, required int channels});

  /// 追加一段 PCM16 小端数据到播放缓冲。
  Future<void> feed(Uint8List pcm16);

  /// 立刻停止并丢弃已送入引擎但未播放的数据。
  Future<void> reset();

  /// 丢弃还没播的数据，引擎保持可用（打断用这个，不要 reset）。
  Future<void> clear();

  Future<void> release();
}

/// 基于 [PcmEngine] 的流式播放端。
///
/// - 首次写入时才初始化引擎。
/// - [flush] 立刻丢弃：清空引擎缓冲（通道保留），队列清空，并让正在进行的送入作废，
///   避免取消之后还有旧音频漏出来。
class PcmPlayerSink implements AudioSink {
  PcmPlayerSink({
    PcmEngine? engine,
    this.sampleRate = 24000,
    bool voiceCommunication = false,
  }) : _engine =
           engine ?? FlutterPcmEngine(voiceCommunication: voiceCommunication);

  final PcmEngine _engine;
  final int sampleRate;

  Future<void>? _setup;
  int _generation = 0;
  Future<void> _tail = Future<void>.value();
  int _lastSample = 0;

  @override
  void write(Uint8List pcm16) {
    if (pcm16.isEmpty) return;
    final generation = _generation;
    // 串行送入，保证音频顺序；代际变化后的数据直接丢弃。
    _tail = _tail
        .then((_) async {
          if (generation != _generation) return;
          await (_setup ??= _engine.setup(sampleRate: sampleRate, channels: 1));
          if (generation != _generation) return;
          _lastSample = lastSampleOf(pcm16);
          await _engine.feed(pcm16);
        })
        .catchError((Object _) {
          // 播放失败不能影响计数和纠错；下次写入重新初始化。
          _setup = null;
        });
  }

  @override
  Future<void> flush() async {
    _generation++;
    // 只清缓冲，播放通道不重建（重建会在打断瞬间卡一下录音）。
    // 最后一个采样不为 0 时补 20ms 淡出，避免戛然而止的爆音。
    _tail = _tail.then((_) async {
      if (_setup == null) return;
      await _engine.clear();
      if (_lastSample != 0) await _engine.feed(fadeToSilence(_lastSample, sampleRate));
      _lastSample = 0;
    }).catchError((Object _) {
      _setup = null;
    });
    await _tail;
  }

  Future<void> dispose() async {
    _generation++;
    await _engine.release();
  }
}

/// 真实引擎：flutter_pcm_sound（本地修改版，见 packages/flutter_pcm_sound）。
class FlutterPcmEngine implements PcmEngine {
  FlutterPcmEngine({this.voiceCommunication = false});

  /// 用语音通话通道播放。录音端开了回声消除时必须这样，系统才能把扬声器里
  /// Lina 的声音从麦克风里减掉；否则外放时她会被自己的声音打断。
  final bool voiceCommunication;

  @override
  Future<void> setup({required int sampleRate, required int channels}) async {
    // 插件默认每送一段音频就打一行日志，刷屏且没用。
    await FlutterPcmSound.setLogLevel(LogLevel.error);
    await FlutterPcmSound.setup(
      sampleRate: sampleRate,
      channelCount: channels,
      voiceCommunication: voiceCommunication,
      // iOS：播放和录音同时进行，系统的语音处理（含回声消除）才会生效。
      iosAudioCategory: voiceCommunication
          ? IosAudioCategory.playAndRecord
          : IosAudioCategory.playback,
    );
    await FlutterPcmSound.setFeedThreshold(sampleRate ~/ 10);
  }

  @override
  Future<void> feed(Uint8List pcm16) async {
    final data = ByteData.sublistView(pcm16);
    final samples = <int>[
      for (var i = 0; i + 1 < pcm16.length; i += 2)
        data.getInt16(i, Endian.little),
    ];
    await FlutterPcmSound.feed(PcmArrayInt16.fromList(samples));
  }

  @override
  Future<void> reset() async {
    await FlutterPcmSound.release();
  }

  @override
  Future<void> clear() => FlutterPcmSound.clear();

  @override
  Future<void> release() async {
    await FlutterPcmSound.release();
  }
}

/// 缓冲里最后一个采样的值；没有完整采样时为 0。
int lastSampleOf(Uint8List pcm16) {
  if (pcm16.length < 2) return 0;
  return ByteData.sublistView(pcm16).getInt16(pcm16.length - 2, Endian.little);
}

/// 从 [from] 线性淡出到静音的 20 ms PCM16。
Uint8List fadeToSilence(int from, int sampleRate) {
  final frames = sampleRate ~/ 50;
  final out = ByteData(frames * 2);
  for (var i = 0; i < frames; i++) {
    // 分母用 frames-1，首尾才能正好落在 from 和 0 上。
    out.setInt16(i * 2, (from * (frames - 1 - i) ~/ (frames - 1)), Endian.little);
  }
  return out.buffer.asUint8List();
}
