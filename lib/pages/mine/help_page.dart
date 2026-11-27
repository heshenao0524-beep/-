import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'feedback_list_page.dart';
import 'feedback_page.dart';

/// 帮助与反馈：意见反馈 / 我的反馈 / 处理流程。
///
/// 样式与「我的 / 训练计划 / 用户偏好」保持一致：深色 Hero 返回栏 + 浅色底 +
/// 白色圆角卡片，品牌渐变只用在顶部提示条。
class HelpPage extends StatelessWidget {
  const HelpPage({super.key});

  static const _gutter = 22.0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
        ),
        child: Column(
          children: [
            _PageHeader(onBack: () => Navigator.of(context).pop()),
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  _gutter,
                  16,
                  _gutter,
                  24 + MediaQuery.paddingOf(context).bottom,
                ),
                children: [
                  const _IntroBanner(),
                  const SizedBox(height: 16),
                  _EntryCard(
                    icon: Icons.feedback_outlined,
                    iconColor: _brandInk,
                    iconBackground: _mint,
                    title: '意见反馈',
                    subtitle: '问题、建议都可以告诉我们',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const FeedbackPage(),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  _EntryCard(
                    icon: Icons.history_rounded,
                    iconColor: _blue,
                    iconBackground: _sky,
                    title: '我的反馈',
                    subtitle: '查看处理进度与官方回复',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const FeedbackListPage(),
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  const _SectionTitle('反馈处理流程'),
                  const SizedBox(height: 10),
                  const _ProcessCard(),
                  const SizedBox(height: 24),
                  const Text(
                    '你的反馈会帮助聆悦健身做得更好。',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: _hint, fontSize: 11.5),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 深色返回栏

class _PageHeader extends StatelessWidget {
  const _PageHeader({required this.onBack});

  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.only(
        top: MediaQuery.paddingOf(context).top + 10,
        left: 12,
        right: 22,
        bottom: 12,
      ),
      decoration: const BoxDecoration(
        gradient: _heroGradient,
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(24)),
        boxShadow: [
          BoxShadow(
            color: Color(0xF20B1424),
            blurRadius: 40,
            offset: Offset(0, 22),
            spreadRadius: -30,
          ),
        ],
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: onBack,
            tooltip: '返回',
            icon: const Icon(Icons.arrow_back_rounded, size: 20),
            color: Colors.white,
            style: IconButton.styleFrom(
              fixedSize: const Size(38, 38),
              padding: EdgeInsets.zero,
              backgroundColor: const Color(0x14FFFFFF),
              side: const BorderSide(color: Color(0x33FFFFFF)),
              shape: const CircleBorder(),
            ),
          ),
          const SizedBox(width: 10),
          const Text(
            '帮助与反馈',
            style: TextStyle(
              color: Colors.white,
              fontSize: 20,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.2,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 顶部提示

class _IntroBanner extends StatelessWidget {
  const _IntroBanner();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 18, 16, 18),
      decoration: BoxDecoration(
        gradient: _brandGradient,
        borderRadius: BorderRadius.circular(20),
        boxShadow: const [
          BoxShadow(
            color: Color(0x4D00C48C),
            blurRadius: 28,
            offset: Offset(0, 14),
            spreadRadius: -14,
          ),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '遇到问题或有建议？',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    height: 1.25,
                  ),
                ),
                const SizedBox(height: 7),
                Text(
                  '提交反馈，我们会尽快处理。',
                  style: TextStyle(
                    color: Colors.white.withAlpha(204),
                    fontSize: 11.5,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: const Color(0x29FFFFFF),
              shape: BoxShape.circle,
              border: Border.all(color: const Color(0x3DFFFFFF)),
            ),
            child: const Icon(
              Icons.support_agent_rounded,
              color: Colors.white,
              size: 24,
            ),
          ),
        ],
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 入口卡片

class _EntryCard extends StatelessWidget {
  const _EntryCard({
    required this.icon,
    required this.iconColor,
    required this.iconBackground,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final Color iconColor;
  final Color iconBackground;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _line),
        boxShadow: const [
          BoxShadow(
            color: Color(0x330E1726),
            blurRadius: 16,
            offset: Offset(0, 8),
            spreadRadius: -14,
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 14, 16),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: iconBackground,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(icon, size: 22, color: iconColor),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          color: _ink,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w800,
                          height: 1.2,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        subtitle,
                        style: const TextStyle(
                          color: _hint,
                          fontSize: 11.5,
                          height: 1.2,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                const Icon(Icons.chevron_right, size: 18, color: _hint),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 处理流程

class _ProcessCard extends StatelessWidget {
  const _ProcessCard();

  static const _steps = [
    ('提交反馈', '描述问题或建议，最多可附 9 张截图'),
    ('后台处理', '我们会尽快查看并回复你的反馈'),
    ('查看结果', '在「我的反馈」查看处理状态与回复'),
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _line),
        boxShadow: const [
          BoxShadow(
            color: Color(0x330E1726),
            blurRadius: 16,
            offset: Offset(0, 8),
            spreadRadius: -14,
          ),
        ],
      ),
      child: Column(
        children: [
          for (var i = 0; i < _steps.length; i++) ...[
            if (i > 0) const Divider(height: 1, thickness: 1, color: _line),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: Row(
                children: [
                  Container(
                    width: 26,
                    height: 26,
                    decoration: const BoxDecoration(
                      color: _mint,
                      shape: BoxShape.circle,
                    ),
                    child: Center(
                      child: Text(
                        '${i + 1}',
                        style: const TextStyle(
                          color: _brandInk,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          height: 1,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _steps[i].$1,
                          style: const TextStyle(
                            color: _ink,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            height: 1.2,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _steps[i].$2,
                          style: const TextStyle(
                            color: _hint,
                            fontSize: 11.5,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 通用

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 2),
      child: Text(
        title,
        style: const TextStyle(
          color: _ink,
          fontSize: 15,
          fontWeight: FontWeight.w800,
          height: 1.2,
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────── 色板

const _bg = Color(0xFFF4F7FB);
const _ink = Color(0xFF0E1726);
const _hint = Color(0xFF97A5BB);
const _line = Color(0xFFE6EBF3);
const _mint = Color(0xFFE8F9F3);
const _sky = Color(0xFFEAF2FE);
const _brand = Color(0xFF00C48C);
const _brandInk = Color(0xFF00A87A);
const _blue = Color(0xFF2E7CF6);

/// 品牌青绿 → 品牌蓝，用于顶部提示条。
const _brandGradient = LinearGradient(
  colors: [_brand, _blue],
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
);

/// 深色 Hero：与首页 / 我的 / 训练计划保持同一套角度与色阶。
const _heroGradient = LinearGradient(
  colors: [Color(0xFF0B1424), Color(0xFF132238), Color(0xFF16304A)],
  stops: [0, 0.58, 1],
  begin: Alignment(-0.2, -1),
  end: Alignment(0.2, 1),
);
