import 'package:flutter/material.dart';

import 'session_theme.dart';

/// 动作暂停页（设计稿 2）：教练判断需要停下来看正确动作时进入。
///
/// 页面的数据都来自本组真实记录：哪个错误、第几次、做到第几次。
/// 修正方法、对比视频后端暂时没有，传入才显示，不编造。
class ForcedReviewPage extends StatelessWidget {
  const ForcedReviewPage({
    super.key,
    required this.exerciseName,
    required this.setIndex,
    required this.doneReps,
    required this.targetReps,
    required this.error,
    required this.errorReps,
    required this.onContinue,
    required this.onRestart,
    this.onBack,
    this.onHelp,
    this.fixTip,
    this.coachLine,
    this.compare,
  });

  final String exerciseName;
  final int setIndex;
  final int doneReps;
  final int targetReps;

  /// 出现的错误名；null 表示没有具体错误（教练只是让他停一下）。
  final String? error;
  final List<int> errorReps;

  /// 继续：从暂停的次数接着做。
  final VoidCallback onContinue;

  /// 重新训练：本组从第 1 次重来。
  final VoidCallback onRestart;
  final VoidCallback? onBack;
  final VoidCallback? onHelp;

  /// 修正方法（来自动作知识库）。没有就不显示。
  final String? fixTip;

  /// 教练在这一页说的话的文字版（用教练转写，不是写死）。没有就不显示。
  final String? coachLine;

  /// 正确/错误对比视频区。没有素材时为 null。
  final Widget? compare;

  int get _left => (targetReps - doneReps) < 0 ? 0 : targetReps - doneReps;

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
                    icon: Icons.chevron_left,
                    tooltip: '返回',
                    onPressed: onBack,
                  ),
                  const Expanded(
                    child: Text(
                      '动作暂停',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: SessionColors.ink,
                      ),
                    ),
                  ),
                  RoundIconButton(
                    icon: Icons.help_outline,
                    tooltip: '帮助',
                    onPressed: onHelp,
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
                children: [
                  _header(),
                  const SizedBox(height: 16),
                  if (error != null) _errorCard(),
                  if (compare != null) ...[
                    const SizedBox(height: 14),
                    compare!,
                  ],
                  if (fixTip != null && fixTip!.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    _fixCard(),
                  ],
                  if (coachLine != null && coachLine!.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    _coachBubble(),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(flex: 5, child: _restartButton()),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 6,
                        child: LimeButton(
                          title: '继续训练',
                          subtitle: _left == 0
                              ? '从第 $doneReps 次继续'
                              : '从第 $doneReps 次继续，还有 $_left 次',
                          onPressed: onContinue,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '继续后教练会盯紧这个动作',
                    style: TextStyle(
                      fontSize: 11,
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

  Widget _header() => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Container(
        width: 62,
        height: 62,
        decoration: BoxDecoration(
          color: SessionColors.warnBg,
          borderRadius: BorderRadius.circular(20),
        ),
        child: const Icon(Icons.pause, size: 28, color: SessionColors.warn),
      ),
      const SizedBox(width: 14),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$exerciseName · 第 $setIndex 组 · 已完成 $doneReps / $targetReps 次',
              key: const ValueKey('forced-where'),
              style: const TextStyle(
                fontSize: 12,
                color: SessionColors.inkSoft,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              '先停一下，调整动作。',
              style: TextStyle(
                fontSize: 26,
                fontWeight: FontWeight.w900,
                color: SessionColors.ink,
              ),
            ),
            if (error != null) ...[
              const SizedBox(height: 4),
              Text(
                '连续 ${errorReps.length} 次出现$error，已为你暂停训练。',
                key: const ValueKey('forced-reason'),
                style: const TextStyle(fontSize: 13, color: SessionColors.warn),
              ),
            ],
          ],
        ),
      ),
    ],
  );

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
                '本组错误复盘',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w900,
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
                '${doneReps.toString().padLeft(2, '0')} / $targetReps 次',
                key: const ValueKey('forced-progress'),
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                  color: Color(0xFF7A5424),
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

  Widget _fixCard() => SessionCard(
    padding: const EdgeInsets.all(14),
    child: Row(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: SessionColors.mint,
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Text(
            '修正方法',
            style: TextStyle(fontSize: 12, color: SessionColors.forestSoft),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            fixTip!,
            key: const ValueKey('forced-fix'),
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: SessionColors.ink,
            ),
          ),
        ),
      ],
    ),
  );

  Widget _coachBubble() => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: SessionColors.mint,
      borderRadius: BorderRadius.circular(22),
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

  Widget _restartButton() => Material(
    color: Colors.transparent,
    child: InkWell(
      borderRadius: BorderRadius.circular(22),
      onTap: onRestart,
      child: Ink(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: SessionColors.line),
        ),
        child: const Row(
          children: [
            Icon(Icons.refresh, color: SessionColors.ink),
            SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '重新训练',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: SessionColors.ink,
                    ),
                  ),
                  Text(
                    '从第 1 次重新开始本组',
                    style: TextStyle(
                      fontSize: 10,
                      color: SessionColors.inkSoft,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
