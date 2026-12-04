import 'package:flutter/material.dart';

import '../../app/lumi_design.dart';

import 'session_theme.dart';

/// 机位引导页（prepareCameraGuide）。柔和渐变（浅粉/米白 → 白）、大圆角卡片，
/// 摆放示意 + 文字要点，确认 / 跳过两个入口。教练在这一页只听意图，不主动开口。
///
/// 这一页不开检测：状态机停在 prepareCameraGuide，detectionAllowed 为 false。
class CameraGuidePage extends StatelessWidget {
  const CameraGuidePage({
    super.key,
    required this.exerciseName,
    required this.onConfirm,
    required this.onSkip,
    required this.onClose,
  });

  final String exerciseName;

  /// 摆好了：进入“准备好了吗”。
  final VoidCallback onConfirm;

  /// 跳过引导：同样进入“准备好了吗”。
  final VoidCallback onSkip;
  final VoidCallback onClose;

  static const _points = <({IconData icon, String title, String detail})>[
    (
      icon: Icons.phone_android,
      title: '手机放稳',
      detail: '靠在稳固的平面或支架上，别手持晃动，镜头朝外。',
    ),
    (
      icon: Icons.social_distance,
      title: '距离 2–3 米',
      detail: '让全身进入画面，头顶和脚都留一点余地。',
    ),
    (
      icon: Icons.wb_sunny_outlined,
      title: '光线充足',
      detail: '面向光源，避免逆光，画面里能看清你的动作。',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Lumi.skyTint, Lumi.canvas, Lumi.canvas],
            stops: [0, 0.45, 1],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                child: Row(
                  children: [
                    RoundIconButton(
                      icon: Icons.close,
                      tooltip: '退出',
                      onPressed: onClose,
                    ),
                    const Expanded(
                      child: Text(
                        '摆放手机',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: SessionColors.ink,
                        ),
                      ),
                    ),
                    const SizedBox(width: 46),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
                  children: [
                    Text(
                      '点开始后会打开摄像头画面，对着器械调好角度',
                      key: const ValueKey('camera-title'),
                      style: const TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                        color: SessionColors.ink,
                        height: 1.25,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '接下来是 $exerciseName',
                      style: const TextStyle(
                        fontSize: 14,
                        color: SessionColors.inkSoft,
                      ),
                    ),
                    const SizedBox(height: 18),
                    _illustration(),
                    const SizedBox(height: 18),
                    for (final p in _points) ...[
                      _pointCard(p),
                      const SizedBox(height: 12),
                    ],
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
                child: Column(
                  children: [
                    LimeButton(
                      title: '开始摆放机位',
                      icon: Icons.check,
                      onPressed: onConfirm,
                    ),
                    const SizedBox(height: 10),
                    TextButton(
                      onPressed: onSkip,
                      child: const Text(
                        '跳过引导',
                        key: ValueKey('camera-skip'),
                        style: TextStyle(
                          fontSize: 14,
                          color: SessionColors.inkSoft,
                          fontWeight: FontWeight.w700,
                        ),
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

  /// 摆放示意：手机在左、训练者在右，中间标出距离。纯组件绘制，不依赖外部素材。
  Widget _illustration() => SessionCard(
    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 22),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Column(
          children: [
            Container(
              width: 46,
              height: 78,
              decoration: BoxDecoration(
                color: SessionColors.forest,
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(
                Icons.videocam,
                color: SessionColors.lime,
                size: 20,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              '手机',
              style: TextStyle(fontSize: 12, color: SessionColors.inkSoft),
            ),
          ],
        ),
        Expanded(
          child: Column(
            children: [
              const Icon(
                Icons.arrow_forward,
                color: SessionColors.inkSoft,
                size: 18,
              ),
              Container(
                margin: const EdgeInsets.symmetric(vertical: 6),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: SessionColors.mint,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Text(
                  '2–3 米',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: SessionColors.forestSoft,
                  ),
                ),
              ),
              const Text(
                '全身入镜',
                style: TextStyle(fontSize: 11, color: SessionColors.inkSoft),
              ),
            ],
          ),
        ),
        Column(
          children: [
            const Icon(
              Icons.accessibility_new,
              color: SessionColors.forest,
              size: 64,
            ),
            const SizedBox(height: 4),
            const Text(
              '你',
              style: TextStyle(fontSize: 12, color: SessionColors.inkSoft),
            ),
          ],
        ),
      ],
    ),
  );

  Widget _pointCard(({IconData icon, String title, String detail}) p) =>
      SessionCard(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: SessionColors.mint,
                borderRadius: BorderRadius.circular(13),
              ),
              child: Icon(p.icon, size: 20, color: SessionColors.forestSoft),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    p.title,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: SessionColors.ink,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    p.detail,
                    style: const TextStyle(
                      fontSize: 13,
                      color: SessionColors.inkSoft,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
}
