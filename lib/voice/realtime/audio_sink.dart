import 'dart:typed_data';

/// 教练语音的播放端。需要支持流式 PCM 和立刻清空缓冲。
///
/// 具体实现（选哪个播放插件）在真机验证后决定，桥接层只依赖这个接口。
abstract interface class AudioSink {
  /// 追加一段 24kHz PCM16 单声道。
  void write(Uint8List pcm16);

  /// 立刻停止播放并丢弃所有未播放的数据。
  Future<void> flush();
}
