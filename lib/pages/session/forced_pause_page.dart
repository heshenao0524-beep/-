import 'package:flutter/material.dart';

import '../../app/lumi_design.dart';

import 'session_theme.dart';

/// 强制暂停页（forcedPause）。连续错误达硬阈值由代码强制进入，或用户主动暂停。
/// 三个选择：再试（从暂停的次数接着做）、跳过（换下一个动作）、结束（结束训练）。
///
/// 页面数据都来自本组真实记录：哪个错误、第几次、做到第几次。不编造修正方法。
class ForcedPausePage extends StatelessWidget {
  const ForcedPausePage({
    super.key,
    required this.exerciseName,
    required this.setIndex,
    required this.doneReps,
    required this.targetReps,
    required this.onContinue,
    required this.onSkip,
    required this.onEnd,
    this.error,
    this.errorReps = const [],
    this.coachLine,
    this.byUser = false,
  });

  final String exerciseName;
  final int setIndex;
  final int? doneReps;
  final int targetReps;

  /// 再试：从暂停的次数接着做（forcedPause → guiding）。
  final VoidCallback onContinue;

  /// 跳过：换下一个动作，没有下一个就结束（forcedPause → prepareDemo/completed）。
  final VoidCallback onSkip;

  /// 结束：结束今天的训练（forcedPause → completed）。
  final VoidCallback onEnd;

  /// 出现的错误名；null 表示没有具体错误（用户主动暂停）。
  final String? error;
  final List<int> errorReps;

  /// 教练在这一页说的话的文字版（转写）。没有就不显示。
  final String? coachLine;

  /// 用户主动暂停（语音 pause）：文案区别于错误强制暂停。
  final bool byUser;

  int get _left {
    final remaining = targetReps - (doneReps ?? 0);
    return remaining > 0 ? remaining : 0;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SessionColors.page,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
              child: Row(
                children: [
                  Container(
                    width: 54,
                    height: 54,
                    decoration: BoxDecoration(
                      color: SessionColors.warnBg,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: const Icon(
                      Icons.pause,
                      size: 26,
                      color: SessionColors.warn,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          doneReps == null
                              ? '$exerciseName · 第 $setIndex 组 · 已完成次数未记录'
                              : '$exerciseName · 第 $setIndex 组 · 已完成 $doneReps / $targetReps 次',
                          key: const ValueKey('forced-where'),
                          style: const TextStyle(
                            fontSize: 12,
                            color: SessionColors.inkSoft,
                          ),
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          '训练已暂停',
                          style: TextStyle(
                            fontSize: 26,
                            fontWeight: FontWeight.w700,
                            color: SessionColors.ink,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
                children: [
                  Text(
                    byUser
                        ? '你让我先停一下。准备好了就接着做，也可以跳过或结束。'
                        : '动作连续出了几次问题，我先让你停下来调整，别急着继续。',
                    key: const ValueKey('forced-reason'),
                    style: const TextStyle(
                      fontSize: 15,
                      color: SessionColors.warn,
                      height: 1.4,
                    ),
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 16),
                    _errorCard(),
                  ],
                  if (coachLine != null && coachLine!.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    _coachBubble(),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
              child: Column(
                children: [
                  LimeButton(
                    title: '再试',
                    subtitle: doneReps == null
                        ? '继续这一组'
                        : _left == 0
                        ? '从第 $doneReps 次继续'
                        : '从第 $doneReps 次继续，还有 $_left 次',
                    icon: Icons.play_arrow,
                    onPressed: onContinue,
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: _secondary('跳过这个动作', Icons.skip_next, onSkip),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _secondary(
                          '结束训练',
                          Icons.stop_circle_outlined,
                          onEnd,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _errorCard() => SessionCard(
    color: Colors.white,
    borderColor: SessionColors.warnBg,
    padding: const EdgeInsets.all(18),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: SessionColors.warnBg,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(
                Icons.priority_high,
                size: 18,
                color: SessionColors.warn,
              ),
            ),
            const SizedBox(width: 12),
            const Expanded(
              child: Text(
                '本组主要问题',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: SessionColors.ink,
                ),
              ),
            ),
            Text(
              errorReps.isEmpty ? '' : '第 ${errorReps.join('、')} 次',
              key: const ValueKey('forced-reps'),
              style: const TextStyle(fontSize: 12, color: SessionColors.warn),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          error ?? '',
          key: const ValueKey('forced-error'),
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: SessionColors.ink,
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: SessionColors.warnSoft,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            children: [
              const Text(
                '当前进度',
                style: TextStyle(fontSize: 12, color: SessionColors.inkSoft),
              ),
              const SizedBox(width: 14),
              Text(
                "${doneReps?.toString().padLeft(2, '0') ?? '—'} / $targetReps 次",
                key: const ValueKey('forced-progress'),
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: Lumi.warm,
                ),
              ),
              const Spacer(),
              const Text(
                '本组尚未完成',
                style: TextStyle(fontSize: 12, color: SessionColors.warn),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _coachBubble() => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: SessionColors.mint,
      borderRadius: BorderRadius.circular(Lumi.radiusLg),
    ),
    child: Row(
      children: [
        const CoachOrb(size: 44),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            '“$coachLine”',
            key: const ValueKey('forced-coach'),
            style: const TextStyle(
              fontSize: 14,
              color: SessionColors.forestSoft,
              height: 1.4,
            ),
          ),
        ),
      ],
    ),
  );

  Widget _secondary(String title, IconData icon, VoidCallback onTap) =>
      Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(Lumi.radiusLg),
          onTap: onTap,
          child: Ink(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(Lumi.radiusLg),
              border: Border.all(color: SessionColors.line),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 18, color: SessionColors.ink),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: SessionColors.ink,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
}
