import 'package:flutter/material.dart';

import '../../app/lumi_design.dart';

/// AI 实时训练四个页面共用的颜色和小组件，对应设计稿。
class SessionColors {
  const SessionColors._();

  static const page = Lumi.canvas;
  static const ink = Lumi.ink;
  static const inkSoft = Lumi.inkSecondary;
  static const forest = Lumi.ctaBottom;
  static const forestSoft = Lumi.inkSecondary;
  static const mint = Lumi.skyTint;
  static const line = Lumi.hairline;
  // 暗色舞台上的强调色（原 lime）= 天蓝
  static const lime = Lumi.darkAccent;
  static const limeDeep = Lumi.accent;
  static const warn = Lumi.warm;
  static const warnBg = Lumi.warmSoft;
  static const warnSoft = Lumi.warmSoft;
  static const darkStage = Lumi.darkCanvas;
}

/// 教练头像（Lumi 形象）。
class CoachOrb extends StatelessWidget {
  const CoachOrb({super.key, this.size = 48});
  final double size;

  @override
  Widget build(BuildContext context) => LumiAvatar(size: size);
}

/// 主按钮：深色渐变胶囊（原型 .btn-primary），带箭头或图标。
class LimeButton extends StatelessWidget {
  const LimeButton({
    super.key,
    required this.title,
    required this.onPressed,
    this.subtitle,
    this.icon = Icons.arrow_forward,
    this.enabled = true,
  });

  final String title;
  final String? subtitle;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final active = enabled && onPressed != null;
    return Opacity(
      opacity: active ? 1 : 0.45,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: Lumi.ctaGradient,
          borderRadius: BorderRadius.circular(Lumi.radiusPill),
          boxShadow: active ? Lumi.shadowCta : null,
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(Lumi.radiusPill),
            onTap: active ? onPressed : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          style: const TextStyle(
                            color: Lumi.ctaInk,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (subtitle != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              subtitle!,
                              style: const TextStyle(
                                color: Color(0xB3FFFFFF),
                                fontSize: 11,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Icon(icon, color: Lumi.ctaInk, size: 20),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 白底圆角卡片。
class SessionCard extends StatelessWidget {
  const SessionCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.color = Colors.white,
    this.borderColor = Lumi.hairline,
  });

  final Widget child;
  final EdgeInsets padding;
  final Color color;
  final Color borderColor;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: padding,
    decoration: Lumi.cardDecoration(
      color: color,
      radius: Lumi.radiusMd,
    ).copyWith(border: Border.all(color: borderColor)),
    child: child,
  );
}

/// 圆形图标按钮（顶栏返回、关闭、更多）。
class RoundIconButton extends StatelessWidget {
  const RoundIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.dark = false,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final bool dark;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip ?? '',
    child: Material(
      color: dark ? Lumi.darkSurface : Lumi.surface,
      shape: CircleBorder(
        side: BorderSide(color: dark ? Lumi.darkBorder : Lumi.border),
      ),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onPressed,
        child: SizedBox(
          width: 46,
          height: 46,
          child: Icon(icon, size: 20, color: dark ? Lumi.darkInk : Lumi.ink),
        ),
      ),
    ),
  );
}

/// mm:ss
String formatClock(Duration d) {
  final total = d.inSeconds < 0 ? 0 : d.inSeconds;
  final m = (total ~/ 60).toString().padLeft(2, '0');
  final s = (total % 60).toString().padLeft(2, '0');
  return '$m:$s';
}
