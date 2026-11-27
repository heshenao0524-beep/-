import 'package:flutter/material.dart';

/// AI 实时训练四个页面共用的颜色和小组件，对应设计稿。
class SessionColors {
  const SessionColors._();

  static const page = Color(0xFFF6F8F2);
  static const ink = Color(0xFF14301F);
  static const inkSoft = Color(0xFF6D7B70);
  static const forest = Color(0xFF1B4332);
  static const forestSoft = Color(0xFF3D5A4C);
  static const mint = Color(0xFFE8F0DF);
  static const line = Color(0xFFE5EADD);
  static const lime = Color(0xFFD4F56D);
  static const limeDeep = Color(0xFFBFE84A);
  static const warn = Color(0xFFB07A3C);
  static const warnBg = Color(0xFFFCEBD7);
  static const warnSoft = Color(0xFFF7EEE6);
  static const darkStage = Color(0xFF1A2B22);
}

/// 渐变球：教练头像。
class CoachOrb extends StatelessWidget {
  const CoachOrb({super.key, this.size = 48});
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: const BoxDecoration(
      shape: BoxShape.circle,
      gradient: RadialGradient(
        center: Alignment(-0.3, -0.4),
        colors: [Color(0xFFE3F59A), Color(0xFF9BCB3C), Color(0xFF5E9B2A)],
        stops: [0, 0.6, 1],
      ),
    ),
  );
}

/// 荧光黄绿的主按钮，带箭头或图标。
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
      opacity: active ? 1 : 0.5,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(22),
          onTap: active ? onPressed : null,
          child: Ink(
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              gradient: const LinearGradient(
                colors: [SessionColors.limeDeep, SessionColors.lime],
              ),
              boxShadow: [
                BoxShadow(
                  color: SessionColors.limeDeep.withValues(alpha: 0.35),
                  blurRadius: 18,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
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
                          color: SessionColors.ink,
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      if (subtitle != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            subtitle!,
                            style: const TextStyle(
                              color: SessionColors.forestSoft,
                              fontSize: 11,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Icon(icon, color: SessionColors.ink),
              ],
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
    this.borderColor = SessionColors.line,
  });

  final Widget child;
  final EdgeInsets padding;
  final Color color;
  final Color borderColor;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: padding,
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(22),
      border: Border.all(color: borderColor),
    ),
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
      color: dark ? Colors.white.withValues(alpha: 0.12) : Colors.white,
      shape: CircleBorder(
        side: BorderSide(color: dark ? Colors.white24 : SessionColors.line),
      ),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onPressed,
        child: SizedBox(
          width: 46,
          height: 46,
          child: Icon(
            icon,
            size: 20,
            color: dark ? Colors.white : SessionColors.ink,
          ),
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
