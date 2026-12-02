import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../../coach/coach_identity.dart';

/// 来电界面：全屏，像手机来电一样。接听和挂断都回调，调用方据此进入通话页或记未接。
///
/// 动画：进场从下往上浮起；Lumi 头像外一圈圈波纹向外扩散；接听按钮轻轻呼吸，
/// 图标左右摇晃像电话在响。都是循环动画，弹窗关掉就停。
class IncomingCallDialog extends StatefulWidget {
  const IncomingCallDialog({
    super.key,
    required this.trainingTime,
    required this.onAnswer,
    required this.onDecline,
  });

  /// 要提醒的训练时间，如“19:00”。
  final String trainingTime;
  final VoidCallback onAnswer;
  final VoidCallback onDecline;

  @override
  State<IncomingCallDialog> createState() => _IncomingCallDialogState();
}

class _IncomingCallDialogState extends State<IncomingCallDialog>
    with TickerProviderStateMixin {
  /// 进场：0.45 秒。
  late final AnimationController _enter = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 450),
  )..forward();

  /// 循环：波纹、呼吸、摇晃共用一个 1.6 秒的节拍。
  late final AnimationController _loop = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  )..repeat();

  @override
  void dispose() {
    _enter.dispose();
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rise = CurvedAnimation(parent: _enter, curve: Curves.easeOutCubic);
    return Dialog.fullscreen(
      backgroundColor: Colors.transparent,
      child: FadeTransition(
        opacity: rise,
        child: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [Color(0xFF0B1424), Color(0xFF132238), Color(0xFF16304A)],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
          ),
          child: SafeArea(
            child: AnimatedBuilder(
              animation: rise,
              builder: (_, child) => Transform.translate(
                offset: Offset(0, 40 * (1 - rise.value)),
                child: child,
              ),
              child: _content(),
            ),
          ),
        ),
      ),
    );
  }

  Widget _content() => Column(
    children: [
      const SizedBox(height: 72),
      _ripplingAvatar(),
      const SizedBox(height: 28),
      const Text(
        coachDisplayName,
        style: TextStyle(
          color: Colors.white,
          fontSize: 32,
          fontWeight: FontWeight.w800,
        ),
      ),
      const SizedBox(height: 8),
      Text(
        '训练提醒来电 · ${widget.trainingTime} 的训练',
        key: const ValueKey('incoming-text'),
        style: const TextStyle(color: Colors.white70, fontSize: 15),
      ),
      const Spacer(),
      Padding(
        padding: const EdgeInsets.fromLTRB(40, 0, 40, 56),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _button(
              key: const ValueKey('incoming-decline'),
              color: const Color(0xFFE53935),
              icon: Icons.call_end,
              label: '挂断',
              onTap: widget.onDecline,
            ),
            _button(
              key: const ValueKey('incoming-answer'),
              color: const Color(0xFF34C759),
              icon: Icons.call,
              label: '接听',
              onTap: widget.onAnswer,
              alive: true,
            ),
          ],
        ),
      ),
    ],
  );

  /// 头像外三圈波纹，错开节拍向外扩散、渐隐。
  Widget _ripplingAvatar() => SizedBox(
    width: 240,
    height: 240,
    child: AnimatedBuilder(
      animation: _loop,
      builder: (_, avatar) => Stack(
        alignment: Alignment.center,
        children: [
          for (var i = 0; i < 3; i++) _ripple((_loop.value + i / 3) % 1.0),
          avatar!,
        ],
      ),
      child: Container(
        width: 132,
        height: 132,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: const RadialGradient(
            center: Alignment(-0.3, -0.4),
            colors: [Color(0xFFE3F59A), Color(0xFF9BCB3C), Color(0xFF5E9B2A)],
            stops: [0, 0.6, 1],
          ),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFF9BCB3C).withValues(alpha: 0.35),
              blurRadius: 40,
              spreadRadius: 4,
            ),
          ],
        ),
      ),
    ),
  );

  Widget _ripple(double t) {
    final size = 132 + 108 * t;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: const Color(0xFF9BCB3C).withValues(alpha: 0.5 * (1 - t)),
          width: 2,
        ),
      ),
    );
  }

  /// [alive]：接听按钮轻轻呼吸，图标左右摇晃，像电话在响。
  Widget _button({
    required Key key,
    required Color color,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool alive = false,
  }) {
    Widget circle = Material(
      key: key,
      color: color,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: 72,
          height: 72,
          child: alive
              ? AnimatedBuilder(
                  animation: _loop,
                  builder: (_, child) => Transform.rotate(
                    // 每个节拍前 30% 摇晃几下，其余时间静止。
                    angle: _loop.value < 0.3
                        ? 0.25 * math.sin(_loop.value / 0.3 * math.pi * 4)
                        : 0,
                    child: child,
                  ),
                  child: Icon(icon, color: Colors.white, size: 32),
                )
              : Icon(icon, color: Colors.white, size: 32),
        ),
      ),
    );
    if (alive) {
      circle = AnimatedBuilder(
        animation: _loop,
        builder: (_, child) => Transform.scale(
          scale: 1 + 0.06 * math.sin(_loop.value * math.pi * 2),
          child: child,
        ),
        child: circle,
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        circle,
        const SizedBox(height: 10),
        Text(
          label,
          style: const TextStyle(color: Colors.white70, fontSize: 14),
        ),
      ],
    );
  }
}
