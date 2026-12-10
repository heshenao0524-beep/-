import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/lumi_design.dart';

import '../../coach/session_flow.dart';
import '../../coach/session_plan.dart';
import 'review_summary.dart';
import 'session_theme.dart';

/// 组间复盘页（设计稿 3）：休息倒计时 + 本组复盘。
///
/// 教练在这一页不主动说话，包括休息结束；信息只显示在屏幕上。
/// 用户点按钮或说“继续”进入下一组。
class RestReviewPage extends StatefulWidget {
  const RestReviewPage({
    super.key,
    required this.flow,
    required this.onNext,
    required this.onClose,
    this.onBack,
    this.nextFocus,
    this.compareBuilder,
  });

  final SessionFlow flow;
  final VoidCallback onNext;
  final VoidCallback onClose;
  final VoidCallback? onBack;

  /// “下一组，只关注这一点”。没有就不显示这块，不编。
  final String? nextFocus;

  /// 正确/错误对比视频区。后端暂无这类视频，没有就不显示整块。
  final Widget Function(String error)? compareBuilder;

  @override
  State<RestReviewPage> createState() => _RestReviewPageState();
}

class _RestReviewPageState extends State<RestReviewPage> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    widget.flow.addListener(_rebuild);
    _timer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => widget.flow.tick(),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.flow.removeListener(_rebuild);
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final flow = widget.flow;
    final result = flow.lastResult;
    final summary = result == null ? null : ReviewSummary.from(result);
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
                    onPressed: widget.onBack,
                  ),
                  Expanded(
                    child: Text(
                      flow.exercise.name,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: SessionColors.ink,
                      ),
                    ),
                  ),
                  RoundIconButton(
                    icon: Icons.close,
                    tooltip: '结束训练',
                    onPressed: widget.onClose,
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
                children: [
                  _timerCard(flow),
                  if (result != null && summary != null) ...[
                    const SizedBox(height: 14),
                    _summaryCard(result, summary),
                    if (summary.hasError && widget.compareBuilder != null) ...[
                      const SizedBox(height: 14),
                      widget.compareBuilder!(summary.mainError!),
                    ],
                  ],
                  if (widget.nextFocus != null &&
                      widget.nextFocus!.isNotEmpty) ...[
                    const SizedBox(height: 18),
                    const Text(
                      '下一组，只关注这一点',
                      style: TextStyle(
                        fontSize: 13,
                        color: SessionColors.inkSoft,
                      ),
                    ),
                    const SizedBox(height: 8),
                    SessionCard(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 16,
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.track_changes,
                            size: 18,
                            color: Lumi.accent,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              widget.nextFocus!,
                              key: const ValueKey('next-focus'),
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: SessionColors.ink,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Column(
                children: [
                  LimeButton(title: _nextTitle(flow), onPressed: widget.onNext),
                  const SizedBox(height: 10),
                  Text(
                    flow.isLastOfAll
                        ? '今天的都练完了，点按钮看总结'
                        : flow.isLastSetOfExercise
                        ? '休息结束后进入下一个动作'
                        : '休息结束后进入准备页',
                    key: const ValueKey('rest-hint'),
                    style: const TextStyle(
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

  String _nextTitle(SessionFlow flow) {
    if (flow.isLastOfAll) return '完成训练';
    if (flow.isLastSetOfExercise) return '下一个动作';
    return '开始第 ${flow.setIndex + 1} 组';
  }

  Widget _timerCard(SessionFlow flow) {
    final over = flow.restOver;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
      decoration: BoxDecoration(
        color: SessionColors.forest,
        borderRadius: BorderRadius.circular(26),
      ),
      child: Column(
        children: [
          Text(
            over ? '休息结束，准备好就开始' : '第 ${flow.setIndex} 组完成 · 休息一下',
            key: const ValueKey('rest-title'),
            style: const TextStyle(color: Colors.white70, fontSize: 15),
          ),
          const SizedBox(height: 8),
          // 窄屏上大数字加总时长会超宽，整行等比缩小而不是溢出。
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  formatClock(flow.restRemaining),
                  key: const ValueKey('rest-clock'),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 56,
                    fontWeight: FontWeight.w700,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '/ ${flow.restTotal.inSeconds}s',
                  style: const TextStyle(color: Colors.white54, fontSize: 18),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _pill('+ 再休息 ${flow.restExtension.inSeconds} 秒', flow.extendRest),
              const SizedBox(width: 12),
              _pill('跳过休息', flow.skipRest),
            ],
          ),
        ],
      ),
    );
  }

  Widget _pill(String text, VoidCallback onTap) => Material(
    color: Colors.white.withValues(alpha: 0.1),
    shape: StadiumBorder(
      side: BorderSide(color: Colors.white.withValues(alpha: 0.25)),
    ),
    child: InkWell(
      customBorder: const StadiumBorder(),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
        child: Text(
          text,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    ),
  );

  Widget _summaryCard(SetResult result, ReviewSummary s) {
    return SessionCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '本组复盘',
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w700,
              color: SessionColors.ink,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              _metric('完成次数', s.completedText, 'metric-reps'),
              _metric(
                '动作稳定度',
                s.stabilityPercent == null ? '—' : '${s.stabilityPercent}%',
                'metric-stability',
              ),
              _metric('需要关注', '${s.attentionCount} 项', 'metric-attention'),
            ],
          ),
          const SizedBox(height: 14),
          _notice(result, s),
        ],
      ),
    );
  }

  Widget _metric(String label, String value, String key) => Expanded(
    child: Container(
      padding: const EdgeInsets.only(left: 10),
      decoration: const BoxDecoration(
        border: Border(left: BorderSide(color: SessionColors.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(fontSize: 12, color: SessionColors.inkSoft),
          ),
          const SizedBox(height: 6),
          Text(
            value,
            key: ValueKey(key),
            style: const TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w700,
              color: SessionColors.ink,
            ),
          ),
        ],
      ),
    ),
  );

  /// 复盘提示：只陈述本组的真实数据，不给建议、不下评语，也不放教练头像：
  /// 好不好、下一组怎么做，由教练自己说，这里不替他说。
  Widget _notice(SetResult result, ReviewSummary s) {
    final lines = [
      if (s.hasError)
        for (final error in s.errorDetails)
          (
            title: '${error.name}出现 ${error.reps.length} 次',
            detail: '在第 ${error.reps.join('、')} 次。',
          )
      else if (result.stoppedEarly)
        (title: '这一组提前结束了', detail: '你完成了 ${result.reps} 次，我记下了。')
      else if (result.forcedPause)
        (title: '这一组中途暂停过一次', detail: '')
      else
        (
          title: result.hasFullAssessment
              ? '这一组我没看到动作错误'
              : '这一组的动作数据不足，暂不评价稳定度',
          detail: '',
        ),
    ];
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: SessionColors.mint,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.insights_rounded,
            size: 28,
            color: SessionColors.forestSoft,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (i, line) in lines.indexed) ...[
                  if (i > 0) const SizedBox(height: 12),
                  Text(
                    line.title,
                    key: i == 0 ? const ValueKey('review-title') : null,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: SessionColors.ink,
                    ),
                  ),
                  if (line.detail.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      line.detail,
                      key: i == 0 ? const ValueKey('review-detail') : null,
                      style: const TextStyle(
                        fontSize: 13,
                        color: SessionColors.inkSoft,
                        height: 1.4,
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
