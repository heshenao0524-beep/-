import 'package:flutter/material.dart';

import '../../coach/session_plan.dart';
import 'live_overlay.dart' show CoachBubble;
import 'session_theme.dart';

/// 准备好了吗页（prepareReadyCheck）。教练语音问“准备好了吗”，页面同步显示文字。
/// 用户说准备好（confirm_ready 工具）或点按钮 → 3-2-1 倒计时。
///
/// 这一页全量收音：教练问完等用户回答，识别到确认意图就进倒计时。
class ReadyCheckPage extends StatelessWidget {
  const ReadyCheckPage({
    super.key,
    required this.exercise,
    required this.setIndex,
    required this.onConfirm,
    required this.onClose,
    this.coachBubble = const CoachBubble(),
    this.coachName = 'Lina',
  });

  final PlannedExercise exercise;
  final int setIndex;
  final VoidCallback onConfirm;
  final VoidCallback onClose;

  /// 教练在这一页说的话（转写），没有就不显示，不编造。
  final CoachBubble coachBubble;
  final String coachName;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SessionColors.page,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: Row(
                children: [
                  RoundIconButton(
                    icon: Icons.close,
                    tooltip: '退出',
                    onPressed: onClose,
                  ),
                  const Expanded(
                    child: Text(
                      'Lina 实时指导',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: SessionColors.ink,
                      ),
                    ),
                  ),
                  const SizedBox(width: 46),
                ],
              ),
            ),
            const Spacer(),
            const CoachOrb(size: 88),
            const SizedBox(height: 24),
            const Text(
              '准备好了吗？',
              key: ValueKey('ready-title'),
              style: TextStyle(
                fontSize: 32,
                fontWeight: FontWeight.w900,
                color: SessionColors.ink,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              '${exercise.name} · 第 $setIndex / ${exercise.sets} 组 · 每组 ${exercise.reps} 次',
              key: const ValueKey('ready-plan'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 15,
                color: SessionColors.inkSoft,
              ),
            ),
            if (!coachBubble.isEmpty) ...[
              const SizedBox(height: 22),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: SessionColors.mint,
                    borderRadius: BorderRadius.circular(22),
                  ),
                  child: Text(
                    coachBubble.line,
                    key: const ValueKey('ready-coach-line'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 16,
                      color: SessionColors.forestSoft,
                      height: 1.4,
                    ),
                  ),
                ),
              ),
            ],
            const Spacer(),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
              child: Column(
                children: [
                  LimeButton(
                    title: '准备好了',
                    icon: Icons.play_arrow,
                    onPressed: onConfirm,
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    '也可以直接说“准备好了”',
                    key: ValueKey('ready-hint'),
                    style: TextStyle(
                      fontSize: 12,
                      color: SessionColors.inkSoft,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}