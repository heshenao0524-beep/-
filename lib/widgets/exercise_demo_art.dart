import 'package:flutter/material.dart';

/// 动作详情页顶部的动作示意插画。
///
/// 路径取自设计稿 `design/LINA-商用布局-品牌焕新.html#detail` 的
/// 「跪姿俯卧撑」内联 SVG（viewBox 350×260），用 [Path] 重绘，避免额外图片资源。
/// 当前作为所有动作的演示占位，接入真实动作图片/视频后可替换。
class ExerciseDemoArt extends StatelessWidget {
  const ExerciseDemoArt({super.key});

  @override
  Widget build(BuildContext context) {
    return const AspectRatio(
      aspectRatio: 350 / 260,
      child: CustomPaint(painter: _ExerciseDemoPainter()),
    );
  }
}

class _ExerciseDemoPainter extends CustomPainter {
  const _ExerciseDemoPainter();

  static final Path _shadow = Path()
    ..addOval(
      Rect.fromCenter(center: const Offset(177, 230), width: 278, height: 16),
    );

  static final Path _backLeg = Path()
    ..moveTo(146, 113)
    ..lineTo(219, 151)
    ..lineTo(278, 188)
    ..lineTo(267, 208)
    ..lineTo(198, 183)
    ..lineTo(132, 143)
    ..close();

  static final Path _lowerLeg = Path()
    ..moveTo(247, 178)
    ..lineTo(294, 210)
    ..lineTo(312, 212)
    ..lineTo(312, 225)
    ..lineTo(278, 225)
    ..lineTo(229, 199)
    ..close();

  static final Path _shirt = Path()
    ..moveTo(139, 101)
    ..lineTo(206, 143)
    ..lineTo(193, 186)
    ..lineTo(125, 143)
    ..close();

  static final Path _backArm = Path()
    ..moveTo(130, 115)
    ..lineTo(123, 169)
    ..lineTo(111, 215)
    ..lineTo(127, 222)
    ..lineTo(147, 176)
    ..lineTo(154, 124)
    ..close();

  static final Path _frontLeg = Path()
    ..moveTo(154, 125)
    ..lineTo(156, 173)
    ..lineTo(155, 217)
    ..lineTo(172, 221)
    ..lineTo(177, 169)
    ..lineTo(172, 128)
    ..close();

  static final Path _shoes = Path()
    ..moveTo(106, 214)
    ..lineTo(134, 214)
    ..lineTo(144, 225)
    ..lineTo(98, 225)
    ..close()
    ..moveTo(150, 215)
    ..lineTo(176, 215)
    ..lineTo(186, 226)
    ..lineTo(145, 226)
    ..close();

  static final Path _hand = Path()
    ..moveTo(119, 107)
    ..lineTo(134, 113)
    ..lineTo(142, 92)
    ..lineTo(125, 82)
    ..close();

  static final Path _face = Path()
    ..addOval(Rect.fromCircle(center: const Offset(115, 79), radius: 22));

  static final Path _hair = Path()
    ..moveTo(94, 84)
    ..quadraticBezierTo(75, 49, 105, 45)
    ..quadraticBezierTo(137, 38, 139, 69)
    ..lineTo(115, 68)
    ..lineTo(106, 88)
    ..close();

  static final Path _whiteShoe = Path()
    ..moveTo(280, 210)
    ..lineTo(298, 214)
    ..lineTo(317, 212)
    ..lineTo(321, 224)
    ..lineTo(279, 224)
    ..close();

  static final List<_Ink> _layers = [
    _Ink(_shadow, Color(0x21748364)),
    _Ink(_backLeg, Color(0xFF698463)),
    _Ink(_lowerLeg, Color(0xFF73906C)),
    _Ink(_shirt, Color(0xFFE1E7C2)),
    _Ink(_backArm, Color(0xFFDCA17B)),
    _Ink(_frontLeg, Color(0xFFE3AC85)),
    _Ink(_shoes, Color(0xFFDCA17B)),
    _Ink(_hand, Color(0xFFDFAB85)),
    _Ink(_face, Color(0xFFDFAB85)),
    _Ink(_hair, Color(0xFF263C2F)),
    _Ink(_whiteShoe, Color(0xFFECF0D9)),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 350, size.height / 260);
    for (final ink in _layers) {
      canvas.drawPath(
        ink.path,
        Paint()
          ..color = ink.color
          ..style = PaintingStyle.fill
          ..isAntiAlias = true,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _ExerciseDemoPainter oldDelegate) => false;
}

class _Ink {
  const _Ink(this.path, this.color);

  final Path path;
  final Color color;
}
