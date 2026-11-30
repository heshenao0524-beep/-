import 'package:flutter/material.dart';

import 'session_theme.dart';

/// 3-2-1 倒计时页（prepareCountdown）。大数字 + 教练语音倒数，倒数结束自动进入
/// 实时指导（guiding）。倒计时期间不接受复杂指令（状态机只允许 → guiding/completed）。
///
/// 数字由流程页的计时器驱动（[count]），这一页只负责显示，不自带计时器。
class CountdownPage extends StatelessWidget {
  const CountdownPage({
    super.key,
    required this.count,
    required this.exerciseName,
    required this.setIndex,
  });

  /// 当前倒数数字（3、2、1）。
  final int count;
  final String exerciseName;
  final int setIndex;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SessionColors.darkStage,
      body: SafeArea(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '$exerciseName · 第 $setIndex 组',
                key: const ValueKey('countdown-where'),
                style: const TextStyle(color: Colors.white70, fontSize: 16),
              ),
              const SizedBox(height: 20),
              Text(
                '$count',
                key: const ValueKey('countdown-number'),
                style: const TextStyle(
                  color: SessionColors.lime,
                  fontSize: 160,
                  fontWeight: FontWeight.w900,
                  height: 1,
                  fontFeatures: [FontFeature.tabularFigures()],
                  shadows: [Shadow(blurRadius: 30, color: Colors.black54)],
                ),
              ),
              const SizedBox(height: 20),
              const Text(
                '马上开始',
                style: TextStyle(color: Colors.white54, fontSize: 15),
              ),
            ],
          ),
        ),
      ),
    );
  }
}