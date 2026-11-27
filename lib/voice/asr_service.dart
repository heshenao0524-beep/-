import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// 用哪套模型做语音转文字。
enum AsrEngineMode {
  /// 流式 Zipformer：边说边出字，屏幕底部实时刷新
  streaming,

  /// 非流式 Paraformer：说完停顿一下，一次性出更准的整句
  offline,
}

/// 一轮「唤醒后对话」的状态。
enum AsrPhase {
  /// 空闲
  idle,

  /// 正在播报「我在」
  replying,

  /// 正在收音
  listening,

  /// 收音结束，正在跑识别
  recognizing,

  /// 出错
  error,
}

/// 唤醒之后的一轮交互：播报「我在」→ 开麦收音 → 静音/超时判停 → 语音转文字。
///
/// 两套 ASR 引擎都在本地跑，可随时用 [setMode] 切换（切换会重新建引擎，
/// 不用的那套保持未加载，省内存）。
///
/// ⚠ 与 [WakeWordService] 的互斥：两个服务都用 `record` 抢同一个麦克风，
/// 所以调用 [converse] 之前必须先把唤醒服务 `stop()`，结束后再 `start()`。
class AsrService {
  static const int sampleRate = 16000;

  /// 检测到连续静音这么久就认为说完了
  static const Duration silenceToStop = Duration(milliseconds: 1200);

  /// 最短语音时长，短于这个当噪声丢弃（喘气、器械声）
  static const Duration minSpeech = Duration(milliseconds: 300);

  /// 最长收音时长兜底
  static const Duration maxListen = Duration(seconds: 8);

  /// 静音判定阈值（Float32 归一化能量 RMS）。健身房环境可上调到 0.03。
  static const double _silenceRms = 0.015;

  /// 收音阶段的整体兜底超时。比 [maxListen] 宽 2s，只用来防止「一块音频都没
  /// 送到」时 `await` 永远挂着 —— 那会把调用方的 _conversing 标志卡死，
  /// 之后每次唤醒都只打印「唤醒命中」，没有任何后续，且看不出是卡在这。
  static const Duration _listenWatchdog = Duration(seconds: 10);

  // ── 模型文件（必须与 assets/models/asr/ 里的真实文件名逐字对上）────────
  static const String _streamDir = 'assets/models/asr/stream';
  static const String _offlineDir = 'assets/models/asr/offline';
  // sherpa-onnx-streaming-zipformer-zh-14M-2023-02-23 的 int8 三件套。
  // 保持官方原始文件名，别自作主张重命名成 encoder.int8.onnx —— 名字一对不上
  // 就是 `Unable to load asset`，且报错不会告诉你是文件名写错了还是文件真没了。
  static const List<String> _streamFiles = <String>[
    'encoder-epoch-99-avg-1.int8.onnx',
    'decoder-epoch-99-avg-1.int8.onnx',
    'joiner-epoch-99-avg-1.int8.onnx',
    'tokens.txt',
  ];
  static const List<String> _offlineFiles = <String>[
    'model.int8.onnx',
    'tokens.txt',
  ];

  /// 当前引擎（UI 直接监听这个切换显示）
  final ValueNotifier<AsrEngineMode> mode = ValueNotifier<AsrEngineMode>(
    AsrEngineMode.streaming,
  );

  final ValueNotifier<AsrPhase> phase = ValueNotifier<AsrPhase>(AsrPhase.idle);

  /// 流式模式下的实时文本（非流式模式这玩意一直是空）
  final ValueNotifier<String> partial = ValueNotifier<String>('');

  /// 最终识别结果
  final ValueNotifier<String> text = ValueNotifier<String>('');

  /// 一行人话状态
  final ValueNotifier<String> message = ValueNotifier<String>('');

  final FlutterTts _tts = FlutterTts();

  sherpa.OnlineRecognizer? _online;
  sherpa.OfflineRecognizer? _offline;

  AudioRecorder? _recorder;
  StreamSubscription<Uint8List>? _audioSub;
  bool _disposed = false;

  /// 引擎是否已就绪
  bool get isReady => mode.value == AsrEngineMode.streaming
      ? _online != null
      : _offline != null;

  /// 拷模型 + 建引擎。重复调用安全。
  Future<void> init() async {
    if (_disposed) return;
    sherpa.initBindings();
    await _tts.setLanguage('zh-CN');
    await _tts.setSpeechRate(0.55);
    await _tts.setVolume(1.0);
    await _loadEngine(mode.value);
  }

  /// 切换流式 / 非流式。会释放旧引擎、加载新引擎。
  Future<void> setMode(AsrEngineMode next) async {
    if (_disposed || next == mode.value) return;
    mode.value = next;
    await _loadEngine(next);
  }

  Future<void> _loadEngine(AsrEngineMode mode) async {
    try {
      final bool isStream = mode == AsrEngineMode.streaming;
      final dir = await _prepareDir(
        isStream ? _streamDir : _offlineDir,
        isStream ? _streamFiles : _offlineFiles,
      );

      if (isStream) {
        _online ??= sherpa.OnlineRecognizer(
          sherpa.OnlineRecognizerConfig(
            feat: const sherpa.FeatureConfig(
              sampleRate: sampleRate,
              featureDim: 80,
            ),
            model: sherpa.OnlineModelConfig(
              transducer: sherpa.OnlineTransducerModelConfig(
                encoder: '$dir/${_streamFiles[0]}',
                decoder: '$dir/${_streamFiles[1]}',
                joiner: '$dir/${_streamFiles[2]}',
              ),
              tokens: '$dir/tokens.txt',
              // 小模型开多线程是负优化：线程同步开销 > 并行收益。
              // 14M 流式 zipformer 实测 1 线程 RTF 0.046、4 线程 0.225，慢 5 倍。
              numThreads: 1,
              provider: 'cpu',
            ),
            // 端点检测：连续 1.2s 尾音静音就认为一句结束
            enableEndpoint: true,
            rule1MinTrailingSilence: 2.4,
            rule2MinTrailingSilence: 1.2,
            rule3MinUtteranceLength: 20,
          ),
        );
      } else {
        _offline ??= sherpa.OfflineRecognizer(
          sherpa.OfflineRecognizerConfig(
            feat: const sherpa.FeatureConfig(
              sampleRate: sampleRate,
              featureDim: 80,
            ),
            model: sherpa.OfflineModelConfig(
              paraformer: sherpa.OfflineParaformerModelConfig(
                model: '$dir/${_offlineFiles[0]}',
              ),
              tokens: '$dir/tokens.txt',
              // 同上：小模型 1 线程
              numThreads: 1,
              provider: 'cpu',
            ),
            decodingMethod: 'greedy_search',
          ),
        );
      }
      message.value = '就绪（${isStream ? '流式' : '整句'}）';
    } catch (e, st) {
      phase.value = AsrPhase.error;
      message.value = 'ASR 引擎加载失败：$e';
      debugPrint('AsrService._loadEngine failed: $e\n$st');
    }
  }

  /// 一轮对话：开麦收音识别，返回识别到的文本。
  ///
  /// 没听清 / 超时返回空串。
  ///
  /// [reply] 非空时顺带播报一句。**播报刻意不阻塞开麦** —— 见下面 ① 的注释。
  Future<String> converse({String reply = ''}) async {
    if (_disposed) return '';
    partial.value = '';
    text.value = '';

    if (!isReady) {
      await _loadEngine(mode.value);
      if (!isReady) {
        // 模型还没放进来。_loadEngine 为了把错误展示出来会置 error，
        // 但这里不复位的话 UI 会一直挂红色，而唤醒 + 计数其实都是好的。
        // 下次 converse 会再试一次，模型补上后自动恢复。
        phase.value = AsrPhase.idle;
        return '';
      }
    }

    // ① 播报：发完就走，绝不 await。
    //
    // 这是「唤醒后说了话却识别不出字」的主因。原实现是 `await _speak()` 再
    // 开麦，中间还有 350ms 防尾音间隔，加起来麦克风要晚 2s 才开：
    //   · TTS 引擎没绑上时（logcat 的 `speak failed: not bound to TTS engine`）
    //     系统直接丢弃这次 speak，completion 回调永不触发，await 卡满 1.7s 兜底
    //   · 就算 TTS 正常，念完「我在」也要 ~1s
    // 而用户喊完唤醒词是连着说指令的，短指令（「开始」「停下」）在开麦前就说
    // 完了 —— 整句根本没进过识别器，出来的自然是空串。
    // 唤醒反馈已经有震动 + 顶部横幅，TTS 不是必需品，所以默认 [reply] 为空。
    if (reply.isNotEmpty) {
      phase.value = AsrPhase.replying;
      unawaited(_speak(reply));
    }

    // ② 立刻开麦
    phase.value = AsrPhase.listening;
    message.value = '请说话…';

    final bool isStream = mode.value == AsrEngineMode.streaming;
    final completer = Completer<void>();
    sherpa.OnlineStream? onlineStream;
    final Float32ListBuilder pcm = Float32ListBuilder();

    double lastVoiceAt = 0;
    double voicedMs = 0;
    double elapsedMs = 0;
    bool sawSpeech = false;
    int chunks = 0;
    String stopReason = '超时';

    onlineStream = isStream ? _online!.createStream() : null;

    final recorder = _recorder ??= AudioRecorder();
    Stream<Uint8List> stream;
    try {
      stream = await recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: sampleRate,
          numChannels: 1,
          echoCancel: false,
          noiseSuppress: false,
        ),
      );
    } catch (e) {
      phase.value = AsrPhase.error;
      message.value = '开麦失败：$e';
      debugPrint('ASR: 开麦失败 $e');
      return '';
    }
    debugPrint('ASR: 已开麦（${isStream ? '流式' : '整句'}）');

    _audioSub = stream.listen(
      (Uint8List bytes) {
        if (_disposed || completer.isCompleted) return;
        final Float32List samples = _pcm16ToFloat32(bytes);
        final int chunkMs = samples.length * 1000 ~/ sampleRate;
        elapsedMs += chunkMs;
        chunks++;

        pcm.add(samples);

        final double rms = _rms(samples);
        if (rms > _silenceRms) {
          voicedMs += chunkMs;
          lastVoiceAt = elapsedMs;
          if (voicedMs >= minSpeech.inMilliseconds) sawSpeech = true;
        }

        // 流式：边收边解码，实时上屏
        if (isStream && onlineStream != null) {
          onlineStream.acceptWaveform(samples: samples, sampleRate: sampleRate);
          while (_online!.isReady(onlineStream)) {
            _online!.decode(onlineStream);
            final String t = _online!.getResult(onlineStream).text.trim();
            if (t.isNotEmpty) partial.value = t;
          }
        }

        final bool silenced =
            sawSpeech &&
            (elapsedMs - lastVoiceAt) >= silenceToStop.inMilliseconds;
        final bool timedOut = elapsedMs >= maxListen.inMilliseconds;
        if (silenced || timedOut) {
          stopReason = silenced ? '静音' : '超时';
          if (!completer.isCompleted) completer.complete();
        }
      },
      onError: (Object e) {
        stopReason = '录音出错：$e';
        if (!completer.isCompleted) completer.complete();
      },
      cancelOnError: true,
    );

    await completer.future.timeout(
      _listenWatchdog,
      onTimeout: () {
        // 走到这儿说明音频流一块都没送进来（麦克风被别的组件占着 / 权限掉了 /
        // ROM 限制），判停逻辑永远不会触发。不超时的话 converse 就再也不返回，
        // 调用方的 _conversing 标志一直卡着，之后每次唤醒都只打印「唤醒命中」。
        stopReason = '看门狗超时：未收到任何音频';
      },
    );
    await _releaseAudio();
    if (_disposed) return '';

    debugPrint(
      'ASR: 收音结束 原因=$stopReason 时长=${elapsedMs.round()}ms '
      '人声=${voicedMs.round()}ms 音频块=$chunks',
    );

    // ③ 识别
    phase.value = AsrPhase.recognizing;
    message.value = '识别中…';

    String result = '';
    try {
      if (isStream && onlineStream != null) {
        onlineStream.acceptWaveform(
          samples: Float32List(0),
          sampleRate: sampleRate,
        );
        onlineStream.inputFinished();
        while (_online!.isReady(onlineStream)) {
          _online!.decode(onlineStream);
        }
        result = _online!.getResult(onlineStream).text.trim();
      } else {
        final s = _offline!.createStream();
        s.acceptWaveform(samples: pcm.take(), sampleRate: sampleRate);
        _offline!.decode(s);
        result = _offline!.getResult(s).text.trim();
        s.free();
      }
    } catch (e, st) {
      debugPrint('AsrService recognize failed: $e\n$st');
    } finally {
      onlineStream?.free();
    }

    // Paraformer 输出带空格，中文场景去掉
    result = result.replaceAll(' ', '');

    // 原来这里有一句 `if (sawSpeech && voicedMs < minSpeech) result = ''`：
    // sawSpeech 只有在 voicedMs 已经 >= minSpeech 时才被置 true，而 voicedMs
    // 单调递增，所以那个条件恒为 false，是一行永远不执行的死代码。删掉。
    text.value = result;
    phase.value = AsrPhase.idle;
    message.value = result.isEmpty ? '没听清，再来一次' : '已识别';
    debugPrint('ASR: 结果="$result"');
    return result;
  }

  Future<void> _speak(String text) async {
    final completer = Completer<void>();
    void onComplete() {
      if (!completer.isCompleted) completer.complete();
    }

    _tts.setCompletionHandler(onComplete);
    _tts.setCancelHandler(onComplete);
    _tts.setErrorHandler((dynamic _) => onComplete());

    try {
      await _tts.speak(text);
    } catch (_) {
      onComplete();
    }
    // 兜底：某些 ROM 不回调 completion，按字数估时后放行
    await completer.future.timeout(
      Duration(milliseconds: 1200 + text.length * 260),
      onTimeout: onComplete,
    );
    _tts.setCompletionHandler(() {});
  }

  Future<void> _releaseAudio() async {
    await _audioSub?.cancel();
    _audioSub = null;
    final recorder = _recorder;
    if (recorder != null) {
      if (await recorder.isRecording()) {
        await recorder.stop();
      }
      recorder.dispose();
      _recorder = null;
    }
  }

  /// 拷模型到应用目录。**比对字节长度**决定是否重写（改模型后能生效）。
  Future<String> _prepareDir(String assetDir, List<String> files) async {
    final base = await getApplicationDocumentsDirectory();
    final name = assetDir.split('/').last;
    final dir = Directory('${base.path}/sherpa_asr_$name');
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    for (final f in files) {
      final file = File('${dir.path}/$f');
      final data = await rootBundle.load('$assetDir/$f');
      final len = data.lengthInBytes;
      if (file.existsSync() && file.lengthSync() == len) continue;
      await file.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, len));
      debugPrint('ASR: copied $name/$f (${len}B)');
    }
    return dir.path;
  }

  static double _rms(Float32List s) {
    if (s.isEmpty) return 0;
    double sum = 0;
    for (final double v in s) {
      sum += v * v;
    }
    return math.sqrt(sum / s.length);
  }

  /// PCM16 LE → Float32 [-1, 1]
  static Float32List _pcm16ToFloat32(Uint8List bytes) {
    final int n = bytes.length ~/ 2;
    final Float32List out = Float32List(n);
    final ByteData view = ByteData.sublistView(bytes);
    for (int i = 0; i < n; i++) {
      out[i] = view.getInt16(i * 2, Endian.little) / 32768.0;
    }
    return out;
  }

  void dispose() {
    _disposed = true;
    unawaited(_releaseAudio());
    _online?.free();
    _online = null;
    _offline?.free();
    _offline = null;
    phase.dispose();
    partial.dispose();
    text.dispose();
    message.dispose();
    mode.dispose();
  }
}

/// 攒 Float32 采样的小缓冲，避免 List&lt;double&gt; 抖动。
class Float32ListBuilder {
  final List<Float32List> _chunks = <Float32List>[];
  int _length = 0;

  void add(Float32List c) {
    _chunks.add(c);
    _length += c.length;
  }

  int get length => _length;

  Float32List take() {
    final Float32List out = Float32List(_length);
    int o = 0;
    for (final c in _chunks) {
      out.setRange(o, o + c.length, c);
      o += c.length;
    }
    return out;
  }
}
