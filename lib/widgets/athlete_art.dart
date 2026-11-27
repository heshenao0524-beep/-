import 'package:flutter/material.dart';

/// 首页 Hero 卡中的运动人物插画。
///
/// 路径取自设计稿 `design/LINA-商用布局-品牌焕新.html`（viewBox 250×310）
/// 的内联 SVG，这里按品牌色板重绘成 [Path]，随卡片等比缩放，不额外引入图片资源。
class AthleteArt extends StatelessWidget {
  const AthleteArt({super.key});

  @override
  Widget build(BuildContext context) {
    return const AspectRatio(
      aspectRatio: 250 / 310,
      child: CustomPaint(painter: _AthletePainter()),
    );
  }
}

class _AthletePainter extends CustomPainter {
  const _AthletePainter();

  // ── 地面投影 ──────────────────────────────────────────────────────────
  static final Path _shadow = Path()
    ..addOval(
      Rect.fromCenter(center: const Offset(133, 292), width: 176, height: 20),
    );

  // ── 头部轮廓（发际/后脑） ────────────────────────────────────────────
  static final Path _headBack = Path()
    ..moveTo(129, 35)
    ..quadraticBezierTo(101, 37, 103, 64)
    ..lineTo(124, 72)
    ..lineTo(150, 63)
    ..quadraticBezierTo(159, 33, 129, 35);
  static final Path _face = Path()
    ..addOval(Rect.fromCircle(center: const Offset(128, 64), radius: 21));

  // ── 颈部 ──────────────────────────────────────────────────────────────
  static final Path _neck = Path()
    ..moveTo(112, 79)
    ..lineTo(112, 97)
    ..lineTo(144, 98)
    ..lineTo(139, 76);

  // ── 躯干（训练服） ────────────────────────────────────────────────────
  static final Path _torso = Path()
    ..moveTo(106, 92)
    ..quadraticBezierTo(86, 104, 84, 159)
    ..lineTo(83, 189)
    ..lineTo(159, 191)
    ..lineTo(156, 152)
    ..quadraticBezierTo(155, 106, 138, 93)
    ..close();
  static final Path _sleeves = Path()
    ..moveTo(108, 95)
    ..lineTo(94, 87)
    ..lineTo(86, 145)
    ..lineTo(96, 181)
    ..lineTo(113, 175)
    ..lineTo(105, 138)
    ..close()
    ..moveTo(143, 95)
    ..lineTo(158, 89)
    ..lineTo(172, 143)
    ..lineTo(165, 175)
    ..lineTo(148, 173)
    ..lineTo(153, 139)
    ..close();

  // ── 手臂（肤色） ──────────────────────────────────────────────────────
  static final Path _arms = Path()
    ..moveTo(86, 147)
    ..lineTo(60, 113)
    ..lineTo(46, 123)
    ..lineTo(77, 172)
    ..quadraticBezierTo(86, 184, 100, 174)
    ..moveTo(171, 143)
    ..lineTo(195, 112)
    ..lineTo(210, 121)
    ..lineTo(181, 170)
    ..quadraticBezierTo(173, 182, 158, 173);

  // ── 下装（训练长裤） ──────────────────────────────────────────────────
  static final Path _pants = Path()
    ..moveTo(89, 185)
    ..lineTo(78, 250)
    ..lineTo(60, 284)
    ..lineTo(83, 291)
    ..lineTo(110, 251)
    ..lineTo(126, 218)
    ..lineTo(131, 252)
    ..lineTo(155, 288)
    ..lineTo(178, 280)
    ..lineTo(158, 240)
    ..lineTo(159, 187)
    ..close();

  // ── 跑鞋 ──────────────────────────────────────────────────────────────
  static final Path _shoes = Path()
    ..moveTo(62, 279)
    ..lineTo(45, 294)
    ..quadraticBezierTo(43, 303, 62, 301)
    ..lineTo(87, 294)
    ..lineTo(82, 282)
    ..moveTo(154, 280)
    ..lineTo(158, 297)
    ..lineTo(189, 298)
    ..quadraticBezierTo(202, 296, 193, 287)
    ..lineTo(173, 278);

  // ── 哑铃 ──────────────────────────────────────────────────────────────
  static final Path _bars = Path()
    ..moveTo(29, 111)
    ..lineTo(68, 111)
    ..moveTo(184, 111)
    ..lineTo(223, 111);
  static final Path _plates = Path()
    ..moveTo(36, 99)
    ..lineTo(36, 123)
    ..moveTo(61, 99)
    ..lineTo(61, 123)
    ..moveTo(191, 99)
    ..lineTo(191, 123)
    ..moveTo(217, 99)
    ..lineTo(217, 123);

  // ── 前额头发 ──────────────────────────────────────────────────────────
  static final Path _bangs = Path()
    ..moveTo(109, 47)
    ..quadraticBezierTo(110, 27, 131, 33)
    ..quadraticBezierTo(152, 39, 153, 60)
    ..lineTo(138, 49)
    ..lineTo(110, 56)
    ..close();

  /// 绘制顺序（后画的压在上面）。
  static final List<_Ink> _layers = [
    _Ink(_shadow, const Color(0xFF0B1424), alpha: 0.15),
    _Ink(_headBack, const Color(0xFF132238)),
    _Ink(_face, const Color(0xFFDFAB86)),
    _Ink(_neck, const Color(0xFFDFAB86)),
    _Ink(_torso, const Color(0xFFDCE6F5)),
    _Ink(_sleeves, const Color(0xFFDCE6F5)),
    _Ink(_arms, const Color(0xFFDFAB86)),
    _Ink(_pants, const Color(0xFF2563C9)),
    _Ink(_shoes, const Color(0xFFEEF4FC)),
    _Ink(_bars, const Color(0xFF7A8FA8), strokeWidth: 8),
    _Ink(_plates, const Color(0xFF7A8FA8), strokeWidth: 8),
    _Ink(_bangs, const Color(0xFF16304A)),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    // 设计稿按 250×310 绘制，这里等比缩放到卡片给定的尺寸。
    canvas.save();
    canvas.scale(size.width / 250, size.height / 310);
    for (final ink in _layers) {
      final paint = Paint()
        ..color = ink.color.withAlpha((255 * ink.alpha).round())
        ..isAntiAlias = true;
      if (ink.strokeWidth > 0) {
        paint
          ..style = PaintingStyle.stroke
          ..strokeWidth = ink.strokeWidth
          ..strokeCap = StrokeCap.round;
      }
      canvas.drawPath(ink.path, paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _AthletePainter oldDelegate) => false;
}

class _Ink {
  const _Ink(this.path, this.color, {this.alpha = 1, this.strokeWidth = 0});

  final Path path;
  final Color color;
  final double alpha;
  final double strokeWidth;
}
