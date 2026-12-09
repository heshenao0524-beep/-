import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_pcm_sound/flutter_pcm_sound.dart';

import '../../utils/lina_log.dart';
import 'audio_sink.dart';
import 'voice_pcm_conditioner.dart';

/// 底层流式 PCM 播放引擎。抽出来是为了单测不依赖原生插件。
abstract interface class PcmEngine {
  Future<void> setup({required int sampleRate, required int channels});

  /// 追加一段 PCM16 小端数据到播放缓冲。
  Future<void> feed(Uint8List pcm16);

  /// 丢弃还没播的数据，引擎保持可用。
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
    bool voiceCommunication = true,
    bool? iosPlayAndRecord,
    bool conditionSpeech = true,
  }) : _conditioner = conditionSpeech
           ? VoicePcmConditioner(
               sampleRate: sampleRate,
               voiceCommunication: voiceCommunication,
             )
           : null,
       _engine =
           engine ??
           FlutterPcmEngine(
             voiceCommunication: voiceCommunication,
             iosPlayAndRecord: iosPlayAndRecord ?? voiceCommunication,
           );

  final PcmEngine _engine;
  final int sampleRate;
  final VoicePcmConditioner? _conditioner;

  Future<void>? _setup;
  int _generation = 0;
  bool _disposed = false;
  Future<void> _tail = Future<void>.value();

  @override
  void write(Uint8List pcm16) {
    if (_disposed || pcm16.isEmpty || pcm16.length.isOdd) return;
    final generation = _generation;
    // 串行送入，保证音频顺序；代际变化后的数据直接丢弃。
    _tail = _tail
        .then((_) async {
          if (generation != _generation) return;
          await (_setup ??= _engine.setup(sampleRate: sampleRate, channels: 1));
          if (generation != _generation) return;
          final conditioned = _conditioner?.process(pcm16) ?? pcm16;
          await _engine.feed(conditioned);
        })
        .catchError((Object error) {
          linaLog('pcm', '音频提交失败：${error.runtimeType}，此段未确认送入播放器');
          // 播放失败不能影响计数和纠错；下次写入重新初始化。
          _setup = null;
        });
  }

  @override
  Future<void> flush() async {
    _generation++;
    // 只清缓冲，播放通道不重建（重建会在打断瞬间卡一下录音）。
    // Last submitted is not last heard: do not synthesize stale audio after clear.
    _tail = _tail.then((_) async {
      _conditioner?.reset();
      if (_setup == null) return;
      await _engine.clear();
    }).catchError((Object _) {
      _setup = null;
    });
    await _tail;
  }

  Future<void> dispose() async {
    _generation++;
    if (_disposed) return;
    _disposed = true;
    await _tail;
    if (_setup != null) await _engine.release();
  }
}

/// 真实引擎：flutter_pcm_sound（本地修改版，见 packages/flutter_pcm_sound）。
class FlutterPcmEngine implements PcmEngine {
  FlutterPcmEngine({
    this.voiceCommunication = true,
    bool? iosPlayAndRecord,
  }) : iosPlayAndRecord = iosPlayAndRecord ?? voiceCommunication;

  /// 安卓端是否走语音通话通道（USAGE_VOICE_COMMUNICATION）。
  /// 仅语音电话需要开启；带练与文本对话页传 false 走媒体外放通道（USAGE_MEDIA），保证不戴耳机时大音量外放。
  final bool voiceCommunication;

  /// iOS 端边播边录（电话与带练）需保持 playAndRecord（含 DefaultToSpeaker）；纯播放（文本页）用 playback。
  final bool iosPlayAndRecord;

  // The plugin has one native track per Flutter engine, not one per page.
  // Serialize ownership as well as calls: an old page's late flush/release
  // must never clear or write to the new coach's track.
  static FlutterPcmEngine? _owner;
  static Future<void> _nativeTail = Future<void>.value();
  static Future<void> _native(Future<void> Function() f) {
    final task = _nativeTail.then((_) => f());
    _nativeTail = task.catchError((Object _) {});
    return task;
  }

  @override
  Future<void> setup({required int sampleRate, required int channels}) => _native(() async {
    _owner = null;
    // 插件默认每送一段音频就打一行日志，刷屏且没用。
    await FlutterPcmSound.setLogLevel(LogLevel.error);
    await FlutterPcmSound.setup(
      sampleRate: sampleRate,
      channelCount: channels,
      voiceCommunication: voiceCommunication,
      // iOS：边播边录场景用 playAndRecord（含 DefaultToSpeaker），纯播放场景用 playback。
      iosAudioCategory: iosPlayAndRecord
          ? IosAudioCategory.playAndRecord
          : IosAudioCategory.playback,
    );
    // 流式推送架构不使用拉取式低缓冲回调，传 -1 关闭原生端每帧向主线程反向抛送 OnFeedSamples。
    await FlutterPcmSound.setFeedThreshold(-1);
    _owner = this;
  });

  @override
  Future<void> feed(Uint8List pcm16) => _native(() async {
    if (!identical(_owner, this)) return;
    // Already native PCM16LE. Keep slice boundaries without decoding and
    // re-encoding thousands of samples on the UI isolate per packet.
    final bytes = ByteData.sublistView(pcm16, 0, pcm16.length & ~1);
    await FlutterPcmSound.feed(PcmArrayInt16(bytes: bytes));
  });

  @override
  Future<void> clear() => _native(() async {
    if (identical(_owner, this)) await FlutterPcmSound.clear();
  });

  @override
  Future<void> release() => _native(() async {
    if (!identical(_owner, this)) return;
    _owner = null;
    await FlutterPcmSound.release();
  });
}
