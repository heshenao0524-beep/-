import 'dart:math' as math;
import 'dart:typed_data';

/// 下行 16-bit 小端单声道语音声学调理器（默认 24kHz）。
///
/// 解决端到端语音大模型在手机微型扬声器（尤其顶置听筒高频单元参与双扬声器外放）上的三类听感刺耳问题：
/// 1. 句首或静音切分恢复时的非零阶跃瞬态咔哒声（5ms 余弦微淡入消除）；
/// 2. 2.5–5kHz 耳道敏感频段与 5.5–9kHz 齿音（s/sh/x/q）在手机微扬声器共振峰上的尖锐毛刺（双二阶温和柔化均衡）；
/// 3. 模型偶发高能量句（如倒数、短促提醒峰值逼近 -1.9 dBFS）将手机功放推入物理冲程饱和失真（零延迟软拐点包络限幅留出线性余量）。
class VoicePcmConditioner {
  VoicePcmConditioner({
    this.sampleRate = 24000,
    required this.voiceCommunication,
  }) : _fadeSamples = math.max(1, (sampleRate * 5) ~/ 1000),
       _quietResetSamples = math.max(1, sampleRate ~/ 10),
       _releaseCoeff = math.exp(-1.0 / (sampleRate * 0.075)),
       _preGain = voiceCommunication ? 0.94 : 0.88,
       _threshold = voiceCommunication ? 15000.0 : 14000.0,
       _ceiling = voiceCommunication ? 19500.0 : 18500.0,
       _presence = _Biquad.peaking(
         sampleRate: sampleRate,
         centerHz: 3400.0,
         q: 0.85,
         gainDb: voiceCommunication ? -1.8 : -3.2,
       ),
       _sibilance = _Biquad.highShelf(
         sampleRate: sampleRate,
         cornerHz: 5800.0,
         slope: 0.75,
         gainDb: voiceCommunication ? -1.5 : -2.6,
       );

  final int sampleRate;
  final bool voiceCommunication;

  final int _fadeSamples;
  final int _quietResetSamples;
  final double _releaseCoeff;
  final double _preGain;
  final double _threshold;
  final double _ceiling;
  final _Biquad _presence;
  final _Biquad _sibilance;

  double _envelope = 0.0;
  int _fadeProgress = 0;
  int _quietRun = 1 << 20;

  /// 清空播放缓冲或打断时同步归零滤波器记忆与包络，并重新武装句首 5ms 无咔哒微淡入。
  void reset() {
    _presence.reset();
    _sibilance.reset();
    _envelope = 0.0;
    _fadeProgress = 0;
    _quietRun = 1 << 20;
  }

  /// 对一段偶数长度的 PCM16LE 缓冲做原位等价的流式柔化调理，返回同长度的新缓冲。
  Uint8List process(Uint8List pcm16) {
    final len = pcm16.length & ~1;
    if (len == 0) return pcm16;

    // 全零静音帧且滤波器记忆已排空时直接零拷贝透传，保持静音帧比特级幂等。
    if (_presence.isIdle && _sibilance.isIdle && _isAllZero(pcm16, len)) {
      _quietRun += len >> 1;
      if (_quietRun >= _quietResetSamples) _fadeProgress = 0;
      _envelope = 0.0;
      return len == pcm16.length ? pcm16 : Uint8List.sublistView(pcm16, 0, len);
    }

    final inData = ByteData.sublistView(pcm16, 0, len);
    final outBytes = Uint8List(len);
    final outData = ByteData.sublistView(outBytes);
    final span = _ceiling - _threshold;

    for (var i = 0; i < len; i += 2) {
      final raw = inData.getInt16(i, Endian.little);
      if (raw.abs() <= 8) {
        _quietRun++;
        if (_quietRun >= _quietResetSamples) {
          _fadeProgress = 0;
        }
      } else {
        _quietRun = 0;
      }

      var y = _sibilance.step(_presence.step(raw * _preGain));

      if (_fadeProgress < _fadeSamples && raw.abs() > 8) {
        _fadeProgress++;
        final w = 0.5 * (1.0 - math.cos(math.pi * _fadeProgress / _fadeSamples));
        y *= w;
      }

      final ay = y.abs();
      if (ay > _envelope) {
        // 0 采样瞬时峰值跟随 + 75ms 指数平滑释放：严格保证输出不越过 _ceiling 且零削顶谐波失真。
        _envelope = ay;
      } else {
        _envelope = _releaseCoeff * _envelope + (1.0 - _releaseCoeff) * ay;
      }

      if (_envelope > _threshold && _envelope > 0.0) {
        final excess = _envelope - _threshold;
        final compressed = _threshold + span * (1.0 - math.exp(-excess / span));
        y *= compressed / _envelope;
      }

      var sample = y.round();
      if (sample > 32767) {
        sample = 32767;
      } else if (sample < -32768) {
        sample = -32768;
      }
      outData.setInt16(i, sample, Endian.little);
    }
    return outBytes;
  }

  static bool _isAllZero(Uint8List bytes, int len) {
    for (var i = 0; i < len; i++) {
      if (bytes[i] != 0) return false;
    }
    return true;
  }
}

final class _Biquad {
  _Biquad(this._b0, this._b1, this._b2, this._a1, this._a2);

  factory _Biquad.peaking({
    required int sampleRate,
    required double centerHz,
    required double q,
    required double gainDb,
  }) {
    if (sampleRate <= 0 || centerHz <= 0 || centerHz >= sampleRate * 0.48) {
      return _Biquad(1.0, 0.0, 0.0, 0.0, 0.0);
    }
    final a = math.pow(10.0, gainDb / 40.0).toDouble();
    final w0 = 2.0 * math.pi * centerHz / sampleRate;
    final cosW = math.cos(w0);
    final alpha = math.sin(w0) / (2.0 * q);
    final b0 = 1.0 + alpha * a;
    final b1 = -2.0 * cosW;
    final b2 = 1.0 - alpha * a;
    final a0 = 1.0 + alpha / a;
    final a1 = -2.0 * cosW;
    final a2 = 1.0 - alpha / a;
    return _Biquad(b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0);
  }

  factory _Biquad.highShelf({
    required int sampleRate,
    required double cornerHz,
    required double slope,
    required double gainDb,
  }) {
    final safeCorner = math.min(cornerHz, sampleRate * 0.45);
    if (sampleRate <= 0 || safeCorner <= 0) {
      return _Biquad(1.0, 0.0, 0.0, 0.0, 0.0);
    }
    final a = math.pow(10.0, gainDb / 40.0).toDouble();
    final w0 = 2.0 * math.pi * safeCorner / sampleRate;
    final cosW = math.cos(w0);
    final sinW = math.sin(w0);
    final alpha =
        (sinW / 2.0) * math.sqrt((a + 1.0 / a) * (1.0 / slope - 1.0) + 2.0);
    final sqA = 2.0 * math.sqrt(a) * alpha;
    final b0 = a * ((a + 1.0) + (a - 1.0) * cosW + sqA);
    final b1 = -2.0 * a * ((a - 1.0) + (a + 1.0) * cosW);
    final b2 = a * ((a + 1.0) + (a - 1.0) * cosW - sqA);
    final a0 = (a + 1.0) - (a - 1.0) * cosW + sqA;
    final a1 = 2.0 * ((a - 1.0) - (a + 1.0) * cosW);
    final a2 = (a + 1.0) - (a - 1.0) * cosW - sqA;
    return _Biquad(b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0);
  }

  final double _b0;
  final double _b1;
  final double _b2;
  final double _a1;
  final double _a2;

  double _z1 = 0.0;
  double _z2 = 0.0;

  bool get isIdle => _z1.abs() < 1e-6 && _z2.abs() < 1e-6;

  void reset() {
    _z1 = 0.0;
    _z2 = 0.0;
  }

  double step(double x) {
    final y = _b0 * x + _z1;
    _z1 = _b1 * x - _a1 * y + _z2;
    _z2 = _b2 * x - _a2 * y;
    if (_z1.abs() < 1e-12) _z1 = 0.0;
    if (_z2.abs() < 1e-12) _z2 = 0.0;
    return y;
  }
}
