import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// 唤醒服务的运行状态。UI 直接监听 [status] 就行。
enum WakeWordStatus {
  /// 还没初始化 / 已停止
  idle,

  /// 正在拷模型、建引擎
  loading,

  /// 正在监听麦克风
  listening,

  /// 麦克风权限被拒
  denied,

  /// 初始化或运行出错
  error,
}

/// 基于 sherpa-onnx 的离线语音唤醒。
///
/// 模型：`sherpa-onnx-kws-zipformer-wenetspeech-3.3M-2024-01-01`（int8，约 5MB），
/// 关键词表 `assets/models/kws/keywords.txt` 里写的是「小智同学」。
///
/// ⚠ 改唤醒词必须同时改两处：`keywords.txt` **和** 这里的 [keyword]。
/// 只改 Dart 里的字符串而没改 keywords.txt，引擎根本不会认识新词，永远不触发。
///
/// 典型用法（进页面开、出页面关）：
/// ```dart
/// final wake = WakeWordService();
/// await wake.start();      // 申请权限 + 建引擎 + 开麦
/// wake.onWake = (kw) => ...;
/// wake.dispose();          // 页面 dispose 里
/// ```
///
/// ⚠ 两个必须知道的约束：
/// 1. **模型必须用真实文件路径**，不能直接给 native 层 asset 路径，
///    所以启动时要把 `assets/models/kws/*` 拷一份到应用目录。
/// 2. **每个 isolate 都要自己 initBindings()**。本实现跑在 UI isolate，
///    如果要挪到 worker isolate，那边要重新调一次 `sherpa.initBindings()`。
class WakeWordService {
  WakeWordService({this.keyword = '小智同学'});

  /// 只响应这个关键词。
  ///
  /// `keywords.txt` 里可以写很多个词（官方示例文件 keywords_example.txt 里
  /// 有 8 个），这里做一层过滤，避免误命中其它词也触发。
  final String keyword;

  /// 采样率必须与模型一致（WenetSpeech KWS 是 16k）。
  static const int sampleRate = 16000;

  /// 两次唤醒之间的冷却，防止一句话被连续判定两次。
  static const Duration cooldown = Duration(seconds: 2);

  static const String _assetDir = 'assets/models/kws';
  static const List<String> _assetFiles = <String>[
    'encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
    'decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
    'joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx',
    'tokens.txt',
    'keywords.txt',
  ];

  sherpa.KeywordSpotter? _spotter;
  sherpa.OnlineStream? _stream;
  AudioRecorder? _recorder;
  StreamSubscription<Uint8List>? _audioSub;
  bool _running = false;
  bool _disposed = false;
  DateTime _lastWakeAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// 状态：UI 用 ValueListenableBuilder 监听
  final ValueNotifier<WakeWordStatus> status = ValueNotifier<WakeWordStatus>(
    WakeWordStatus.idle,
  );

  /// 累计唤醒次数
  final ValueNotifier<int> wakeCount = ValueNotifier<int>(0);

  /// 一行人话状态（权限提示 / 错误信息 / 最近一次命中时间）
  final ValueNotifier<String> message = ValueNotifier<String>('');

  /// 命中回调。参数是命中的关键词（正常情况下就是 [keyword]）
  void Function(String keyword)? onWake;

  bool get isListening => _running;

  /// 初始化 + 开始监听。重复调用是安全的（第二次直接返回）。
  Future<void> start() async {
    if (_disposed || _running) return;
    if (status.value == WakeWordStatus.loading) return;

    status.value = WakeWordStatus.loading;
    message.value = '正在准备唤醒模型…';

    try {
      // ① 麦克风权限。被拒就直接停在这里，不建引擎（省 5MB 内存）
      final mic = await Permission.microphone.status;
      if (!mic.isGranted) {
        final result = await Permission.microphone.request();
        if (!result.isGranted) {
          status.value = WakeWordStatus.denied;
          message.value = result.isPermanentlyDenied
              ? '麦克风权限被永久拒绝，请到系统设置里打开'
              : '麦克风权限被拒绝，无法监听唤醒词';
          return;
        }
      }

      // ② 拷模型到应用目录
      final dir = await _prepareModelDir();

      // ③ 加载 native 库（进程内只需要一次，重复调用无害）
      sherpa.initBindings();

      _spotter ??= sherpa.KeywordSpotter(
        sherpa.KeywordSpotterConfig(
          feat: const sherpa.FeatureConfig(
            sampleRate: sampleRate,
            featureDim: 80,
          ),
          model: sherpa.OnlineModelConfig(
            transducer: sherpa.OnlineTransducerModelConfig(
              encoder: '$dir/${_assetFiles[0]}',
              decoder: '$dir/${_assetFiles[1]}',
              joiner: '$dir/${_assetFiles[2]}',
            ),
            tokens: '$dir/tokens.txt',
            // 3.3M 模型比 ASR 的 14M 还小，单线程够用，且这是 7×24 常驻的，
            // 少一个线程就少一份功耗。
            numThreads: 1,
            provider: 'cpu',
          ),
          keywordsFile: '$dir/keywords.txt',
          // 调灵敏度的两个旋钮：
          //   threshold 越低越灵敏（也越容易误唤醒），score 是给关键词加的偏置，
          //   调高等于「宁可漏也不误报」。默认 0.25/1.0，这里稍微收一点。
          keywordsThreshold: 0.22,
          keywordsScore: 1.2,
          maxActivePaths: 4,
          numTrailingBlanks: 1,
        ),
      );
      _stream ??= _spotter!.createStream();

      // ④ 开麦。PCM16 单声道 16k，直接满足模型输入。
      final recorder = _recorder ??= AudioRecorder();
      final stream = await recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: sampleRate,
          numChannels: 1,
          // 两个都关掉。AEC/NS 会按「电话通话」的近场模型处理，
          // 对远场唤醒词是负优化：人声被削，唤醒率明显下降甚至完全唤不醒。
          // 跳绳页没有外放播报，不用担心回声。
          echoCancel: false,
          noiseSuppress: false,
        ),
      );

      _running = true;
      status.value = WakeWordStatus.listening;
      message.value = '正在监听「$keyword」';

      _audioSub = stream.listen(
        _onAudio,
        onError: (Object e) {
          _running = false;
          status.value = WakeWordStatus.error;
          message.value = '录音出错：$e';
        },
        cancelOnError: true,
      );
    } catch (e, st) {
      status.value = WakeWordStatus.error;
      message.value = '唤醒初始化失败：$e';
      debugPrint('WakeWordService.start failed: $e\n$st');
      await _releaseAudio();
    }
  }

  /// 停止监听（保留引擎，可再次 start）
  Future<void> stop() async {
    _running = false;
    await _releaseAudio();
    if (!_disposed) {
      status.value = WakeWordStatus.idle;
      message.value = '已停止监听';
    }
  }

  /// 释放全部资源。页面 dispose 里调用，之后不能再 start()。
  void dispose() {
    _disposed = true;
    _running = false;
    unawaited(_releaseAudio());
    _stream?.free();
    _stream = null;
    _spotter?.free();
    _spotter = null;
    status.dispose();
    wakeCount.dispose();
    message.dispose();
  }

  // ── 内部实现 ────────────────────────────────────────────────────────────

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

  /// 把 asset 里的模型拷到应用目录，返回目录路径。
  ///
  /// ⚠ 这里**必须比对文件大小**决定是否重写，不能只判「存在就跳过」：
  /// 改了 `keywords.txt` 之后如果跳过拷贝，应用目录里还是旧词，
  /// App 重启多少次都还是按旧词唤醒 —— 这个坑很容易踩。
  /// 大文件（onnx）靠长度比对，第二次进页面基本不产生实际写入。
  Future<String> _prepareModelDir() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/sherpa_kws');
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    for (final name in _assetFiles) {
      final file = File('${dir.path}/$name');
      final data = await rootBundle.load('$_assetDir/$name');
      final len = data.lengthInBytes;
      if (file.existsSync() && file.lengthSync() == len) continue;
      await file.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, len));
      debugPrint('KWS: copied $name (${len}B)');
    }
    return dir.path;
  }

  /// 每个音频块：喂给引擎 → 有足够数据就 decode → 看结果
  void _onAudio(Uint8List bytes) {
    if (!_running || _disposed) return;
    final spotter = _spotter;
    final stream = _stream;
    if (spotter == null || stream == null) return;

    stream.acceptWaveform(
      samples: _pcm16ToFloat32(bytes),
      sampleRate: sampleRate,
    );

    while (spotter.isReady(stream)) {
      spotter.decode(stream);
      final result = spotter.getResult(stream);
      final kw = result.keyword;
      if (kw.isEmpty) continue;

      // 命中后必须 reset：不清状态的话，同一句话会在后续每个 chunk 上反复命中
      spotter.reset(stream);

      // 命中的是 keywords.txt 里的其它词（或同义词变体），记录下来方便排查。
      // 真机上用 adb logcat -s flutter 看：如果这里一直刷同音词，说明阈值太松。
      if (kw != keyword) {
        debugPrint('KWS: 忽略其它关键词 "$kw"');
        continue;
      }
      final now = DateTime.now();
      if (now.difference(_lastWakeAt) < cooldown) continue;

      _lastWakeAt = now;
      wakeCount.value++;
      message.value = '唤醒成功：$kw';
      onWake?.call(kw);
    }
  }

  /// PCM16 LE（record 包给的就是这个）→ Float32 [-1, 1]
  static Float32List _pcm16ToFloat32(Uint8List bytes) {
    final n = bytes.length ~/ 2;
    final out = Float32List(n);
    final view = ByteData.sublistView(bytes);
    for (var i = 0; i < n; i++) {
      out[i] = view.getInt16(i * 2, Endian.little) / 32768.0;
    }
    return out;
  }
}
