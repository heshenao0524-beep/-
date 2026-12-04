import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api/system/user_api.dart';
import '../../app/app_session.dart';
import '../../app/lumi_design.dart';
import '../../app/modal.dart';
import '../../utils/ui.dart';
import '../auth/auth_page.dart';
import '../plan/training_plan_page.dart';
import 'avatar_picker_sheet.dart';
import 'body_metrics_page.dart';
import 'edit_profile_page.dart';
import 'help_page.dart';
import 'profile_info_page.dart';
import 'setting_page.dart';
import 'training_profile_page.dart';
import 'training_records_page.dart';
import 'user_preferences_page.dart';
import 'video_library_page.dart';

/// 个人中心：底部导航第三个 Tab。
///
/// 视觉稿：`design/LINA-商用布局-品牌焕新.html#profile`。
/// 骨架：深色 Hero 顶栏（设置入口）→ 头像 / 问候 / 编辑档案 → 当前训练目标卡 →
/// 「账号与档案」分组 → 「提醒与帮助」分组 → 页脚。底部导航由 [MainShell] 提供，
/// 这里不再重复。
class MinePage extends StatefulWidget {
  const MinePage({super.key});

  @override
  State<MinePage> createState() => _MinePageState();
}

class _MinePageState extends State<MinePage> {
  /// 设计稿左右留白 22，Hero 以下的内容与它共用。
  static const _gutter = Lumi.gutter;

  /// 头像上传中：直接在头像上盖转圈，不弹全屏 loading 遮罩。
  bool _uploadingAvatar = false;

  @override
  Widget build(BuildContext context) {
    final session = AppSessionScope.of(context);

    return Scaffold(
      backgroundColor: _bg,
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.dark.copyWith(
          statusBarColor: Colors.transparent,
        ),
        child: Column(
          children: [
            _ProfileHero(onSettings: () => _push(context, const SettingPage())),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(_gutter, 0, _gutter, 28),
                children: [
                  _ProfileHead(
                    session: session,
                    uploading: _uploadingAvatar,
                    onAvatar: () => _openAvatar(context, session),
                    onName: () => _openProfileInfoOrLogin(context, session),
                    onEdit: () => _openEditOrLogin(context, session),
                  ),
                  _GoalCard(onTap: () => _openTrainingPlan(context, session)),
                  _SettingsGroup(
                    items: [
                      _SettingEntry(
                        icon: Icons.person_outline_rounded,
                        title: '用户偏好',
                        subtitle: '查看你的历史问卷记录',
                        onTap: () => _openPreferencesOrLogin(context, session),
                      ),
                      _SettingEntry(
                        icon: Icons.assignment_ind_outlined,
                        title: '训练资料',
                        subtitle: '经验等级、伤病与训练时间',
                        onTap: () =>
                            _openTrainingProfileOrLogin(context, session),
                      ),
                      _SettingEntry(
                        icon: Icons.monitor_weight_outlined,
                        title: '身体数据',
                        subtitle: '查看体重与体脂变化',
                        onTap: () => _openBodyMetricsOrLogin(context, session),
                      ),
                      _SettingEntry(
                        icon: Icons.bar_chart_rounded,
                        title: '训练档案',
                        subtitle: '记录你的每一次训练信息',
                        onTap: () =>
                            _openTrainingRecordsOrLogin(context, session),
                      ),
                      _SettingEntry(
                        icon: Icons.bar_chart_rounded,
                        title: '训练计划',
                        subtitle: '你安排的每一次训练计划',
                        onTap: () => _openTrainingPlan(context, session),
                      ),
                      _SettingEntry(
                        icon: Icons.video_library_outlined,
                        title: '训练视频',
                        subtitle: '回放训练录像，复盘动作细节',
                        onTap: () => _openVideoLibraryOrLogin(context, session),
                      ),
                    ],
                  ),
                  _SettingsGroup(
                    items: [
                      // _SettingEntry(
                      //   icon: Icons.notifications_none_rounded,
                      //   title: '提醒与通知',
                      //   onTap: () => _comingSoon(context, '提醒与通知'),
                      // ),
                      // _SettingEntry(
                      //   icon: Icons.shield_outlined,
                      //   title: '隐私与账号',
                      //   onTap: () => _openProfileInfoOrLogin(context, session),
                      // ),
                      _SettingEntry(
                        icon: Icons.chat_bubble_outline_rounded,
                        title: '帮助与反馈',
                        onTap: () => _push(context, const HelpPage()),
                      ),
                    ],
                  ),
                  const _ProfileFooter(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _push(BuildContext context, Widget page) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
  }

  /// 换头像：底部弹出「相机 / 图库」，选好后上传并刷新会话头像。
  Future<void> _openAvatar(BuildContext context, AppSession session) async {
    if (!session.isLoggedIn) {
      _gotoLogin(context);
      return;
    }
    final source = await showAvatarSourceSheet(context);
    if (source == null || !context.mounted) {
      return;
    }

    String? path;
    try {
      path = await pickAvatarImage(source);
    } catch (error, stackTrace) {
      logUiError('选择头像失败', error, stackTrace);
      if (context.mounted) {
        await Modal.of(
          context,
        ).alertError(avatarPickErrorMessage(error), title: '选择头像失败');
      }
      return;
    }
    if (path == null || !context.mounted) {
      return;
    }

    setState(() => _uploadingAvatar = true);
    try {
      final response = await UserApi.instance.uploadAvatar(
        name: 'avatarfile',
        filePath: path,
      );
      final url = response['imgUrl']?.toString() ?? '';
      if (url.isEmpty) {
        throw const FormatException('上传头像接口未返回图片地址');
      }
      session.updateAvatar(url);
      if (!context.mounted) {
        return;
      }
      setState(() => _uploadingAvatar = false);
      Modal.of(context).msgSuccess('修改成功');
    } catch (error, stackTrace) {
      logUiError('上传头像失败', error, stackTrace);
      if (!context.mounted) {
        return;
      }
      setState(() => _uploadingAvatar = false);
      await Modal.of(context).alertError(error.toString(), title: '上传头像失败');
    }
  }

  /// 查看账号信息：未登录时先去登录。
  void _openProfileInfoOrLogin(BuildContext context, AppSession session) {
    if (!session.isLoggedIn) {
      _gotoLogin(context);
      return;
    }
    _push(context, const ProfileInfoPage());
  }

  /// 编辑档案：未登录时先去登录。
  void _openEditOrLogin(BuildContext context, AppSession session) {
    if (!session.isLoggedIn) {
      _gotoLogin(context);
      return;
    }
    _push(context, const EditProfilePage());
  }

  /// 用户偏好：接口需要登录态，未登录时先去登录。
  void _openPreferencesOrLogin(BuildContext context, AppSession session) {
    if (!session.isLoggedIn) {
      _gotoLogin(context);
      return;
    }
    _push(context, const UserPreferencesPage());
  }

  /// 训练资料：契约训练档案，未登录时先去登录。
  void _openTrainingProfileOrLogin(BuildContext context, AppSession session) {
    if (!session.isLoggedIn) {
      _gotoLogin(context);
      return;
    }
    _push(context, const TrainingProfilePage());
  }

  /// 身体数据：接口需要登录态，未登录时先去登录。
  void _openBodyMetricsOrLogin(BuildContext context, AppSession session) {
    if (!session.isLoggedIn) {
      _gotoLogin(context);
      return;
    }
    _push(context, const BodyMetricsPage());
  }

  /// 训练档案：接口需要登录态，未登录时先去登录。
  void _openTrainingRecordsOrLogin(BuildContext context, AppSession session) {
    if (!session.isLoggedIn) {
      _gotoLogin(context);
      return;
    }
    _push(context, const TrainingRecordsPage());
  }

  /// 训练计划：你安排的训练计划页面。
  void _openTrainingPlan(BuildContext context, AppSession session) {
    if (!session.isLoggedIn) {
      _gotoLogin(context);
      return;
    }
    _push(context, const TrainingPlanPage());
  }

  /// 训练视频管理：接口需要登录态，未登录时先去登录。
  void _openVideoLibraryOrLogin(BuildContext context, AppSession session) {
    if (!session.isLoggedIn) {
      _gotoLogin(context);
      return;
    }
    _push(context, const VideoLibraryPage());
  }

  /// 未登录时清掉主框架直接回登录页，避免进来还是一屏空数据。
  void _gotoLogin(BuildContext context) {
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(builder: (_) => const AuthPage()),
      (route) => false,
    );
  }
}

// ────────────────────────────────────────────────────────────── 深色品牌顶栏

class _ProfileHero extends StatelessWidget {
  const _ProfileHero({required this.onSettings});

  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        top: MediaQuery.paddingOf(context).top,
        left: Lumi.gutter,
        right: Lumi.gutter - 6,
      ),
      child: SizedBox(
        height: 52,
        child: Row(
          children: [
            const Text(
              '我的',
              style: TextStyle(
                color: Lumi.ink,
                fontSize: 22,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.35,
                height: 1.1,
              ),
            ),
            const Spacer(),
            _HeaderIconButton(
              icon: Icons.settings_outlined,
              tooltip: '设置',
              onTap: onSettings,
            ),
          ],
        ),
      ),
    );
  }
}

class _HeaderIconButton extends StatelessWidget {
  const _HeaderIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: onTap,
      tooltip: tooltip,
      icon: Icon(icon, size: 20),
      color: Lumi.ink,
      style: IconButton.styleFrom(
        fixedSize: const Size(40, 40),
        padding: EdgeInsets.zero,
        shape: const CircleBorder(),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 头像与问候

class _ProfileHead extends StatelessWidget {
  const _ProfileHead({
    required this.session,
    required this.uploading,
    required this.onAvatar,
    required this.onName,
    required this.onEdit,
  });

  final AppSession session;
  final bool uploading;
  final VoidCallback onAvatar;
  final VoidCallback onName;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final name = session.isLoggedIn && session.name.isNotEmpty
        ? session.name
        : '训练者';

    return Padding(
      // 设计稿：上 24、下 28，和下方的目标卡拉开层次。
      padding: const EdgeInsets.only(top: 12, bottom: 18),
      child: Row(
        children: [
          _ProfileAvatar(
            url: session.isLoggedIn ? session.avatar : '',
            uploading: uploading,
            onTap: onAvatar,
          ),
          const SizedBox(width: 15),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                GestureDetector(
                  onTap: onName,
                  behavior: HitTestBehavior.opaque,
                  child: Text(
                    '你好，$name',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: _ink,
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.3,
                      height: 1.25,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                GestureDetector(
                  onTap: onName,
                  behavior: HitTestBehavior.opaque,
                  child: const Text(
                    '每次开始，都值得被记住。',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Lumi.inkSecondary,
                      fontSize: 13,
                      height: 1.2,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                InkWell(
                  onTap: onEdit,
                  borderRadius: BorderRadius.circular(8),
                  child: const Padding(
                    padding: EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '编辑个人档案',
                          style: TextStyle(
                            color: _brandInk,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        SizedBox(width: 2),
                        Icon(Icons.chevron_right, size: 13, color: _brandInk),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 67 × 67 渐变头像，右下角一枚「✦」小徽标。
///
/// 用户没有头像（或网络头像加载失败）时显示 assets/user_avatar.png 默认头像。
class _ProfileAvatar extends StatelessWidget {
  const _ProfileAvatar({
    required this.url,
    required this.uploading,
    required this.onTap,
  });

  final String url;
  final bool uploading;
  final VoidCallback onTap;

  static const _size = 67.0;
  static const _fallbackAsset = 'assets/user_avatar.png';

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: uploading ? null : onTap,
      child: SizedBox(
        width: _size,
        height: _size,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              width: _size,
              height: _size,
              clipBehavior: Clip.antiAlias,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                gradient: Lumi.ctaGradient,
                boxShadow: Lumi.shadowSm,
              ),
              child: url.isEmpty
                  ? _buildFallbackAvatar()
                  : Image.network(
                      url,
                      width: _size,
                      height: _size,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => _buildFallbackAvatar(),
                    ),
            ),
            Positioned(
              right: -1,
              bottom: 0,
              child: Container(
                width: 22,
                height: 22,
                decoration: const BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: Color(0x2E0E1726),
                      blurRadius: 12,
                      offset: Offset(0, 4),
                    ),
                  ],
                ),
                child: const Icon(
                  Icons.auto_awesome,
                  size: 11,
                  color: _brandInk,
                ),
              ),
            ),
            if (uploading)
              Positioned.fill(
                child: Container(
                  decoration: const BoxDecoration(
                    color: Color(0x8C000000),
                    shape: BoxShape.circle,
                  ),
                  child: const Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFallbackAvatar() {
    return Image.asset(
      _fallbackAsset,
      width: _size,
      height: _size,
      fit: BoxFit.cover,
    );
  }
}

// ────────────────────────────────────────────────────────────── 训练目标卡

class _GoalCard extends StatelessWidget {
  const _GoalCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: Lumi.ctaGradient,
        borderRadius: BorderRadius.circular(Lumi.radiusLg),
        boxShadow: Lumi.shadowCta,
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(Lumi.radiusLg),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: Lumi.skyPill,
                          borderRadius: BorderRadius.circular(Lumi.radiusPill),
                        ),
                        // 目标卡暂用设计稿示例文案，后续接个人档案 / 训练计划接口。
                        child: const Text(
                          '当前训练目标',
                          style: TextStyle(
                            color: Lumi.skyPillInk,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            height: 1.1,
                          ),
                        ),
                      ),
                      const SizedBox(height: 11),
                      const Text(
                        '健康与体能',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 19,
                          fontWeight: FontWeight.w600,
                          letterSpacing: -0.2,
                          height: 1.2,
                        ),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        '每周 3 次 · 全身基础训练',
                        style: TextStyle(
                          color: Color(0x8CFFFFFF),
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          height: 1.2,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                const Icon(
                  Icons.arrow_forward,
                  size: 20,
                  color: Lumi.darkAccent,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 设置分组

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({required this.items});

  final List<_SettingEntry> items;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.symmetric(horizontal: 18),
      clipBehavior: Clip.antiAlias,
      decoration: Lumi.cardDecoration(radius: Lumi.radiusLg),
      child: Column(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const Divider(height: 1, thickness: 1, color: _line),
            _SettingRow(entry: items[i]),
          ],
        ],
      ),
    );
  }
}

class _SettingRow extends StatelessWidget {
  const _SettingRow({required this.entry});

  final _SettingEntry entry;

  @override
  Widget build(BuildContext context) {
    final subtitle = entry.subtitle;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: entry.onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 15),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: Lumi.subtle,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(entry.icon, size: 18, color: Lumi.ink),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.title,
                      style: const TextStyle(
                        color: _ink,
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        height: 1.2,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 5),
                      Text(
                        subtitle,
                        style: const TextStyle(
                          color: Lumi.inkSecondary,
                          fontSize: 12,
                          height: 1.2,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              const Icon(Icons.chevron_right, size: 16, color: _hint),
            ],
          ),
        ),
      ),
    );
  }
}

class _SettingEntry {
  const _SettingEntry({
    required this.icon,
    required this.title,
    this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;

  /// 设计稿里只有「账号与档案」这组带副标题，其余一行即一项。
  final String? subtitle;
  final VoidCallback onTap;
}

// ────────────────────────────────────────────────────────────── 页脚

class _ProfileFooter extends StatelessWidget {
  const _ProfileFooter();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.only(top: 24),
      child: Text(
        '聆悦健身 · 陪你把训练变成习惯',
        textAlign: TextAlign.center,
        style: TextStyle(
          color: _hint,
          fontSize: 9.5,
          fontWeight: FontWeight.w500,
          letterSpacing: 0.8,
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────── 色板

const _bg = Lumi.canvas;
const _ink = Lumi.ink;
const _hint = Lumi.inkMuted;
const _line = Lumi.hairline;
const _brandInk = Lumi.accent;
