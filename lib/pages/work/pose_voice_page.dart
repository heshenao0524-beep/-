import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ultralytics_yolo/ultralytics_yolo.dart';

import '../../voice/asr_service.dart';
import '../../voice/wake_word_service.dart';

const _demoPoseModel = 'assets/models/yolo26n-pose-320.tflite';

/// YOLO 姿态识别 + 语音唤醒/识别 的集成示例页。
/// 离线语音模型不随正式应用打包，运行示例前按 README 加入资源。
///
/// 说「小智同学」唤醒 → 播报后开麦识别一句话 → 结果显示在底部。
class PoseVoicePage extends StatefulWidget {
  const PoseVoicePage({super.key});

  @override
  State<PoseVoicePage> createState() => _PoseVoicePageState();
}

class _PoseVoicePageState extends State<PoseVoicePage> {
  final YOLOViewController _controller = YOLOViewController();
  final WakeWordService _wake = WakeWordService();
  final AsrService _asr = AsrService();

  final ValueNotifier<int> _personCount = ValueNotifier<int>(0);
  final ValueNotifier<String> _lastCommand = ValueNotifier<String>('');
  bool _conversing = false;

  @override
  void initState() {
    super.initState();
    _wake.onWake = _onWake;
    unawaited(_wake.start());
    unawaited(_asr.init());
  }

  /// 唤醒与识别抢同一个麦克风：先停唤醒，识别完再恢复。
  Future<void> _onWake(String _) async {
    if (_conversing) return;
    _conversing = true;
    try {
      await _wake.stop();
      final result = await _asr.converse(reply: '我在');
      if (result.isNotEmpty) _lastCommand.value = result;
    } finally {
      _conversing = false;
      if (mounted && !_wake.isListening) await _wake.start();
    }
  }

  void _onResult(List<YOLOResult> results) {
    _personCount.value = results.where((r) => r.keypoints != null).length;
  }

  @override
  void dispose() {
    _wake.dispose(); // 关麦 + 释放 native 引擎
    _asr.dispose();
    _controller.dispose();
    _personCount.dispose();
    _lastCommand.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(title: const Text('动作识别')),
      body: Stack(
        children: [
          Positioned.fill(
            child: YOLOView(
              modelPath: _demoPoseModel,
              task: YOLOTask.pose,
              controller: _controller,
              confidenceThreshold: 0.30,
              iouThreshold: 0.65,
              lensFacing: LensFacing.front,
              onResult: _onResult,
              onModelError: (error, path, task) =>
                  debugPrint('model error: $error / $path ($task)'),
            ),
          ),
          Positioned(
            left: 12,
            right: 12,
            bottom: 24,
            child: _StatusPanel(
              wake: _wake,
              asr: _asr,
              personCount: _personCount,
              lastCommand: _lastCommand,
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusPanel extends StatelessWidget {
  const _StatusPanel({
    required this.wake,
    required this.asr,
    required this.personCount,
    required this.lastCommand,
  });

  final WakeWordService wake;
  final AsrService asr;
  final ValueNotifier<int> personCount;
  final ValueNotifier<String> lastCommand;

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(color: Colors.white, fontSize: 14, height: 1.5);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.black.withAlpha(150),
        borderRadius: BorderRadius.circular(14),
      ),
      child: AnimatedBuilder(
        animation: Listenable.merge([
          wake.message,
          asr.message,
          asr.partial,
          personCount,
          lastCommand,
        ]),
        builder: (context, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('检测到人数：${personCount.value}', style: style),
            Text('唤醒：${wake.message.value}', style: style),
            Text('识别：${asr.message.value}', style: style),
            if (asr.partial.value.isNotEmpty)
              Text('实时：${asr.partial.value}', style: style),
            Text(
              '指令：${lastCommand.value.isEmpty ? '说「${wake.keyword}」唤醒' : lastCommand.value}',
              style: style.copyWith(fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ),
    );
  }
}
