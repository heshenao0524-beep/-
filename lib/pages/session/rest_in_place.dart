import 'dart:async';

import 'package:flutter/material.dart';

import '../../coach/session_flow.dart';
import 'live_overlay.dart';
import 'session_theme.dart';

/// 做得很好的一组之后的休息：不跳复盘页，留在训练的深色画面，只显示倒计时。
///
/// 真人教练也是这样：这组很好，夸一句，让他喘口气，不会拉他去看一堆数据。
/// 教练在这一页保持安静，剩 10 秒提醒一次；他说话教练照常回应。
class RestInPlace extends StatefulWidget {
  const RestInPlace({
    super.key,
    required this.flow,
    required this.summary,
    required this.onNext,
    required this.onClose,
    this.coachBubble = const CoachBubble(),
  });

  final SessionFlow flow;

  /// 这一组的成绩，如“12 / 12”，只写成绩，不写评语。
  final String summary;
  final CoachBubble coachBubble;
  final VoidCallback onNext;
  final VoidCallback onClose;

  @override
  State<RestInPlace> createState() => _RestInPlaceState();
}

class _RestInPlaceState extends State<RestInPlace> {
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
    final over = flow.restOver;
    final title = over ? '休息好了，准备好就开始' : '第 ${flow.setIndex} 组完成 · 放松一下';
    final next = flow.isLastSetOfExercise
        ? '下一个动作'
        : '开始第 ${flow.setIndex + 1} 组';
    return Scaffold(
      key: const ValueKey('rest-in-place'),
      backgroundColor: SessionColors.darkStage,
      body: SafeArea(
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(0, 8, 12, 0),
                child: IconButton(
                  tooltip: '结束训练',
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.close, color: Colors.white70),
                ),
              ),
            ),
            const Spacer(),
            Text(
              title,
              key: const ValueKey('rest-title'),
              style: const TextStyle(color: Colors.white70, fontSize: 16),
            ),
            const SizedBox(height: 12),
            Text(
              formatClock(flow.restRemaining),
              key: const ValueKey('rest-clock'),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 88,
                fontWeight: FontWeight.w700,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              widget.summary,
              key: const ValueKey('rest-summary'),
              style: const TextStyle(
                color: SessionColors.lime,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (!widget.coachBubble.isEmpty) ...[
              const SizedBox(height: 20),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Text(
                  widget.coachBubble.line,
                  key: const ValueKey('rest-coach-line'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 17),
                ),
              ),
            ],
            const SizedBox(height: 22),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _pill(
                  '+ 再休息 ${flow.restExtension.inSeconds} 秒',
                  flow.extendRest,
                ),
                const SizedBox(width: 12),
                _pill('跳过休息', flow.skipRest),
              ],
            ),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Column(
                children: [
                  LimeButton(title: next, onPressed: widget.onNext),
                  const SizedBox(height: 10),
                  Text(
                    flow.isLastSetOfExercise ? '也可以说“下一个动作”' : '也可以说“开始下一组”',
                    key: const ValueKey('rest-hint'),
                    style: const TextStyle(color: Colors.white54, fontSize: 12),
                  ),
                ],
              ),
            ),
          ],
        ),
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
}
