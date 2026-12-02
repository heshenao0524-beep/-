import 'package:flutter/material.dart';

import '../../coach/coach_link.dart';
import 'session_theme.dart';
import '../../coach/coach_identity.dart';

/// 教练气泡里显示的内容。来自教练转写和真实状态，不是写死的文案。
class CoachBubble {
  const CoachBubble({this.line = '', this.detail = ''});

  /// 教练刚说的话（转写）。
  final String line;

  /// 补充说明，没有就不显示。
  final String detail;

  bool get isEmpty => line.isEmpty && detail.isEmpty;
}

/// 实时陪练页的覆盖层（设计稿 4）：叠在摄像头画面上。
///
/// 摄像头、姿态识别、计数仍由训练页负责；这里只画信息和按钮。
/// “模拟正确/错误”之类的演示控件不放进正式页面。
class LiveOverlay extends StatelessWidget {
  const LiveOverlay({
    super.key,
    required this.exerciseName,
    required this.reps,
    required this.targetReps,
    required this.setIndex,
    required this.totalSets,
    required this.link,
    this.exerciseUnsupported = false,
    required this.bubble,
    required this.onPause,
    required this.onClose,
    required this.paused,
    required this.muted,
    required this.onToggleMute,
    this.preparing = false,
    this.status,
    this.statusOk = true,
    this.consecutiveErrors = 0,
    this.onEndSet,
    this.onStart,
    this.onReconnect,
  });

  /// 教练连不上时的“重新连接”。为 null 或教练在线时不显示。
  final VoidCallback? onReconnect;

  /// 这一组还没开始：中间的按钮是“开始”。开始后为 null，按钮变回暂停。
  final VoidCallback? onStart;

  final String exerciseName;
  final int reps;
  final int targetReps;
  final int setIndex;
  final int totalSets;
  final CoachLink link;

  /// 当前动作教练认不出（不是掉线）：状态条显示具体原因。
  final bool exerciseUnsupported;
  final CoachBubble bubble;
  final VoidCallback onPause;
  final VoidCallback onClose;
  final bool paused;

  /// 教练静音：不让教练说话，计数和纠错继续。
  final bool muted;
  final VoidCallback onToggleMute;

  /// 还没开始数（准备、倒数）：只有静音有意义，暂停和结束本组点了也没效果，不显示。
  final bool preparing;

  /// 画面上方的状态条，如“动作稳定·继续保持”“未检测到人”。没有就不显示。
  final String? status;
  final bool statusOk;

  /// 连续错误次数，只是显示事实。达到硬阈值（预警/强制暂停）由代码触发，
  /// 不是教练判断，也不是数到某个数就随口提醒。
  final int consecutiveErrors;

  /// 做不动时的结束本组入口。
  final VoidCallback? onEndSet;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Stack(
        children: [
          Positioned(
            left: 20,
            right: 20,
            top: 8,
            child: Row(
              children: [
                // 暂停只在底部按钮栏留一个，左上角这个和它重复，换成占位让标题居中。
                const SizedBox(width: 46, height: 46),
                Expanded(
                  child: Text(
                    exerciseName,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                RoundIconButton(
                  icon: Icons.close,
                  tooltip: '结束',
                  dark: true,
                  onPressed: onClose,
                ),
              ],
            ),
          ),
          Positioned(
            left: 24,
            top: 70,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '当前次数',
                  style: TextStyle(color: Colors.white70, fontSize: 13),
                ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      reps.toString().padLeft(2, '0'),
                      key: const ValueKey('live-reps'),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 64,
                        fontWeight: FontWeight.w900,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '/ $targetReps',
                      key: const ValueKey('live-target'),
                      style: const TextStyle(
                        color: Colors.white60,
                        fontSize: 22,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Positioned(
            right: 24,
            top: 70,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                _setProgress(),
                const SizedBox(height: 10),
                _linkChip(),
                if (consecutiveErrors > 0) ...[
                  const SizedBox(height: 8),
                  Text(
                    '同类错误连续 $consecutiveErrors 次',
                    key: const ValueKey('live-consecutive'),
                    style: const TextStyle(
                      color: Colors.orangeAccent,
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (status != null && status!.isNotEmpty)
            Positioned(
              left: 0,
              right: 0,
              top: 190,
              child: Center(child: _statusPill()),
            ),
          // Center 把胶囊收窄到按钮的宽度，准备阶段只有静音一个按钮时不撑满整行。
          Positioned(
            left: 16,
            right: 16,
            bottom: 12,
            child: Center(child: _coachPanel()),
          ),
        ],
      ),
    );
  }

  Widget _setProgress() => Column(
    crossAxisAlignment: CrossAxisAlignment.end,
    children: [
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Text(
          '第 $setIndex / $totalSets 组',
          key: const ValueKey('live-set'),
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w800,
            fontSize: 14,
          ),
        ),
      ),
      const SizedBox(height: 6),
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 1; i <= totalSets; i++)
            Container(
              width: 28,
              height: 4,
              margin: const EdgeInsets.only(left: 4),
              decoration: BoxDecoration(
                color: i <= setIndex
                    ? SessionColors.lime
                    : Colors.white.withValues(alpha: 0.25),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
        ],
      ),
    ],
  );

  Widget _linkChip() {
    final label = switch (link) {
      CoachLink.microphoneUnavailable => '麦克风不可用',
      CoachLink.ready => muted ? '$coachDisplayName 已静音' : '$coachDisplayName 在线',
      CoachLink.connecting => '$coachDisplayName 连接中…',
      CoachLink.reconnecting => '网络较差，重连中',
      CoachLink.unavailable =>
        exerciseUnsupported ? kExerciseUnsupportedLabel : '$coachDisplayName 不在线',
      CoachLink.idle => '',
    };
    if (label.isEmpty) return const SizedBox.shrink();
    final color = link.isWarning ? Colors.orangeAccent : SessionColors.lime;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          key: const ValueKey('live-link'),
          style: TextStyle(color: color, fontSize: 12),
        ),
        if ((link == CoachLink.unavailable ||
                link == CoachLink.microphoneUnavailable) &&
            onReconnect != null) ...[
          const SizedBox(width: 10),
          GestureDetector(
            key: const ValueKey('live-reconnect'),
            onTap: onReconnect,
            behavior: HitTestBehavior.opaque,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: SessionColors.lime),
              ),
              child: Text(
                link == CoachLink.microphoneUnavailable ? '恢复收音' : '重新连接',
                style: TextStyle(color: SessionColors.lime, fontSize: 12),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _statusPill() => Container(
    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: 0.45),
      borderRadius: BorderRadius.circular(22),
      border: Border.all(
        color: (statusOk ? SessionColors.lime : Colors.orangeAccent).withValues(
          alpha: 0.5,
        ),
      ),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          statusOk ? Icons.check : Icons.warning_amber_rounded,
          size: 16,
          color: statusOk ? SessionColors.lime : Colors.orangeAccent,
        ),
        const SizedBox(width: 8),
        Text(
          status!,
          key: const ValueKey('live-status'),
          style: TextStyle(
            color: statusOk ? SessionColors.lime : Colors.orangeAccent,
            fontSize: 14,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    ),
  );

  /// 底部一条窄的按钮栏：静音、暂停（准备阶段是开始）、结束本组。
  /// 不放头像和字幕，画面留给摄像头；教练在不在线看右上角的标签。
  ///
  /// 三个按钮的位置一直不变。准备、倒数阶段暂停和结束本组还没有对象，变暗不可点，
  /// 但不收起来：一收起来，静音就跑到正中间，一进训练它又回到左边，手指瞄着
  /// 中间点就会点到不同的东西。
  Widget _coachPanel() => Container(
    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
    decoration: BoxDecoration(
      color: SessionColors.darkStage.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(32),
      border: Border.all(color: Colors.white12),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _round(
          muted ? Icons.volume_off : Icons.volume_up,
          muted ? '取消静音' : '静音 $coachDisplayName',
          onToggleMute,
          key: const ValueKey('live-mute'),
        ),
        const SizedBox(width: 18),
        if (onStart != null)
          _round(
            Icons.play_arrow,
            '开始',
            onStart,
            primary: true,
            key: const ValueKey('live-start'),
          )
        else
          _round(
            paused ? Icons.play_arrow : Icons.pause,
            paused ? '继续' : '暂停',
            preparing ? null : onPause,
            primary: true,
            key: const ValueKey('live-pause'),
          ),
        const SizedBox(width: 18),
        _round(
          Icons.stop,
          '结束本组',
          preparing ? null : onEndSet,
          key: const ValueKey('live-endset'),
        ),
      ],
    ),
  );

  Widget _round(
    IconData icon,
    String tip,
    VoidCallback? onTap, {
    bool primary = false,
    Key? key,
  }) => Tooltip(
    message: tip,
    child: Opacity(
      opacity: onTap == null ? 0.35 : 1,
      child: Material(
        key: key,
        color: primary
            ? SessionColors.lime
            : Colors.white.withValues(alpha: 0.1),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: primary ? 58 : 50,
            height: primary ? 58 : 50,
            child: Icon(
              icon,
              color: primary ? SessionColors.ink : Colors.white,
            ),
          ),
        ),
      ),
    ),
  );
}
