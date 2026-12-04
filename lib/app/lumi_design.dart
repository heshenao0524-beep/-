import 'package:flutter/material.dart';

// 吉祥物动画实现已迁到 widgets/lumi_mascot.dart，这里转出口保持旧引用可用。
export '../widgets/lumi_mascot.dart';

/// Lumi 原型（Porcelain & Mist Sky）设计令牌，来自交互原型 styles.css 的 :root。
/// 所有页面样式统一从这里取色 / 圆角 / 阴影，不要在页面里再写死色值。
class Lumi {
  const Lumi._();

  // 背景
  static const canvas = Color(0xFFF5F7FB);
  static const surface = Color(0xFFFFFFFF);
  static const bubbleUser = Color(0xFFDCEBFC);
  static const subtle = Color(0xFFEEF2F7);
  static const subtleHover = Color(0xFFE4EAF2);

  // 描边
  static const hairline = Color(0x0F0F1C34); // rgba(15,28,52,.06)
  static const border = Color(0x1F0F1C34); // rgba(15,28,52,.12)

  // 文字
  static const ink = Color(0xFF171A20);
  static const inkSecondary = Color(0xFF5E6673);
  static const inkMuted = Color(0xFF9098A6);

  // 主按钮（深色渐变）
  static const ctaTop = Color(0xFF2A2E37);
  static const ctaBottom = Color(0xFF171A20);
  static const ctaInk = Color(0xFFFFFFFF);
  static const ctaGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [ctaTop, ctaBottom],
  );

  // 天蓝点缀
  static const skyPill = Color(0xFFA8CFF8);
  static const skyPillInk = Color(0xFF122338);
  static const skyTint = Color(0xFFE6F0FE);
  static const skyTintInk = Color(0xFF1B58B8);
  static const accent = Color(0xFF2563EB);
  static const accentSoft = Color(0x1F2563EB);

  // 状态色
  static const warm = Color(0xFFD96B27);
  static const warmSoft = Color(0xFFFEF2EA);
  static const danger = Color(0xFFD13D3D);
  static const dangerSoft = Color(0xFFFEECEC);

  // 安静暗色舞台（实时镜头 / 原地休息 / 语音通话）
  static const darkCanvas = Color(0xFF0E1116);
  static const darkSurface = Color(0xD1181D25); // rgba(24,29,37,.82)
  static const darkBorder = Color(0x1CFFFFFF); // rgba(255,255,255,.11)
  static const darkInk = Color(0xFFF5F7FA);
  static const darkInkSoft = Color(0x99F5F7FA); // .60
  static const darkAccent = Color(0xFF8EC5FC);

  // 间距 / 圆角
  static const gutter = 20.0;
  static const radiusSm = 12.0;
  static const radiusMd = 18.0;
  static const radiusLg = 22.0;
  static const radiusPill = 999.0;

  // 阴影
  static const shadowXs = [
    BoxShadow(color: Color(0x0A0F1C34), blurRadius: 2, offset: Offset(0, 1)),
  ];
  static const shadowSm = [
    BoxShadow(color: Color(0x0D142C5A), blurRadius: 12, offset: Offset(0, 3)),
    BoxShadow(color: Color(0x080F1C34), blurRadius: 2, offset: Offset(0, 1)),
  ];
  static const shadowCard = [
    BoxShadow(
      color: Color(0x10163266),
      blurRadius: 28,
      spreadRadius: -6,
      offset: Offset(0, 10),
    ),
    BoxShadow(color: Color(0x080F1C34), blurRadius: 6, offset: Offset(0, 2)),
  ];
  static const shadowCta = [
    BoxShadow(
      color: Color(0x38161A22),
      blurRadius: 20,
      spreadRadius: -4,
      offset: Offset(0, 8),
    ),
  ];

  /// 数字用的字体族回退（等宽数字）。
  static const numFontFeatures = [FontFeature.tabularFigures()];

  /// 白色卡片：圆角 18 + 柔和阴影 + 发丝描边。
  static BoxDecoration cardDecoration({
    Color color = surface,
    double radius = radiusMd,
  }) => BoxDecoration(
    color: color,
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: hairline),
    boxShadow: shadowCard,
  );

  /// 暗色舞台上的半透明面板。
  static BoxDecoration darkPanelDecoration({double radius = radiusMd}) =>
      BoxDecoration(
        color: darkSurface,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: darkBorder),
      );

  /// 全 App 主题（在 lina_app.dart 里使用）。
  static ThemeData theme() {
    final scheme = ColorScheme.fromSeed(
      seedColor: accent,
      brightness: Brightness.light,
    ).copyWith(
      primary: accent,
      onPrimary: Colors.white,
      surface: surface,
      onSurface: ink,
      onSurfaceVariant: inkSecondary,
      outline: border,
      outlineVariant: hairline,
      error: danger,
      secondaryContainer: skyTint,
      onSecondaryContainer: skyTintInk,
    );
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: canvas,
      visualDensity: VisualDensity.standard,
      dividerColor: hairline,
      appBarTheme: const AppBarTheme(
        centerTitle: true,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: canvas,
        foregroundColor: ink,
        titleTextStyle: TextStyle(
          color: ink,
          fontSize: 17,
          fontWeight: FontWeight.w600,
        ),
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        shadowColor: const Color(0x10163266),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          side: const BorderSide(color: hairline),
        ),
      ),
      // 主按钮：深色渐变风格（纯色近似 ctaBottom）。
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(52),
          backgroundColor: ctaBottom,
          foregroundColor: ctaInk,
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          shape: const StadiumBorder(),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size.fromHeight(50),
          foregroundColor: ink,
          side: const BorderSide(color: border),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          shape: const StadiumBorder(),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: skyTintInk,
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surface,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: const BorderSide(color: border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: const BorderSide(color: accent, width: 1.4),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: subtle,
        selectedColor: skyTint,
        labelStyle: const TextStyle(color: inkSecondary, fontSize: 13),
        side: BorderSide.none,
        shape: const StadiumBorder(),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusLg),
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        indicatorColor: skyTint,
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            color: states.contains(WidgetState.selected) ? ink : inkMuted,
          ),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => TextStyle(
            fontSize: 11.5,
            color: states.contains(WidgetState.selected) ? ink : inkMuted,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w700
                : FontWeight.w500,
          ),
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: const WidgetStatePropertyAll(Colors.white),
        trackColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? ink : subtleHover,
        ),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(color: accent),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: ink,
        contentTextStyle: const TextStyle(color: Colors.white),
        shape: const StadiumBorder(),
      ),
    );
  }
}

/// 深色渐变主按钮（原型 .btn-primary）。
class LumiPrimaryButton extends StatelessWidget {
  const LumiPrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.height = 52,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final double height;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    return Opacity(
      opacity: enabled ? 1 : 0.45,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: Lumi.ctaGradient,
          borderRadius: BorderRadius.circular(Lumi.radiusPill),
          boxShadow: enabled ? Lumi.shadowCta : null,
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(Lumi.radiusPill),
            onTap: onPressed,
            child: SizedBox(
              height: height,
              child: Center(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (icon != null) ...[
                      Icon(icon, size: 18, color: Lumi.ctaInk),
                      const SizedBox(width: 8),
                    ],
                    Text(
                      label,
                      style: const TextStyle(
                        color: Lumi.ctaInk,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 白色卡片容器（原型 .card）。
class LumiCard extends StatelessWidget {
  const LumiCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.onTap,
    this.color = Lumi.surface,
    this.radius = Lumi.radiusMd,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final Color color;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final body = Padding(padding: padding, child: child);
    return DecoratedBox(
      decoration: Lumi.cardDecoration(color: color, radius: radius),
      child: onTap == null
          ? body
          : Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(radius),
                onTap: onTap,
                child: body,
              ),
            ),
    );
  }
}

/// 小胶囊标签（原型 .pill / .tag）。
class LumiPill extends StatelessWidget {
  const LumiPill(
    this.text, {
    super.key,
    this.background = Lumi.skyTint,
    this.foreground = Lumi.skyTintInk,
  });

  final String text;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(Lumi.radiusPill),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: foreground,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// Lumi 圆形头像（assets/lumi/lina-avatar.png）。
class LumiAvatar extends StatelessWidget {
  const LumiAvatar({super.key, this.size = 40});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: const Color(0xFFF6FAFF),
        border: Border.all(color: Colors.white, width: 1.8),
        boxShadow: const [
          BoxShadow(
            color: Color(0x17122444),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: ClipOval(
        child: Image.asset(
          'assets/lumi/lina-avatar.png',
          fit: BoxFit.cover,
          alignment: const Alignment(0, -0.1),
        ),
      ),
    );
  }
}
