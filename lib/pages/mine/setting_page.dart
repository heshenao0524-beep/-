import '../../call/reminder_system.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api/login_api.dart';
import '../../app/app_config.dart';
import '../../app/app_session.dart';
import '../../app/modal.dart';
import '../../app/system_settings.dart';
import '../../memory/memory_provider.dart';
import '../../models/v1/lina_settings.dart';
import '../../utils/ui.dart';
import '../auth/auth_page.dart';
import '../common/web_link_page.dart';
import 'app_version_page.dart';
import 'memory_page.dart';
import 'reminder_settings_page.dart';
import 'password_page.dart';
import '../../coach/coach_identity.dart';

/// 应用设置：账号安全 / 通用 / 退出登录。
///
/// 样式与「我的 / 训练计划 / 帮助与反馈」保持一致：深色 Hero 返回栏 + 浅色底 +
/// 白色圆角卡片。
class SettingPage extends StatelessWidget {
  const SettingPage({super.key, this.reminderSystem});

  /// 提醒来电的系统能力。默认用真实的原生实现，测试可注入。
  final ReminderSystem? reminderSystem;

  static const _gutter = 22.0;

  @override
  Widget build(BuildContext context) {
    final sys = reminderSystem ?? NativeReminderSystem.instance;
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
                  const _SectionTitle('账号与安全'),
                  const SizedBox(height: 10),
                  _Card(
                    children: [
                      _NavRow(
                        icon: Icons.lock_outline,
                        title: '修改密码',
                        subtitle: '修改当前账号的登录密码',
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const PasswordPage(),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 22),
                  const _SectionTitle('通用'),
                  const SizedBox(height: 10),
                  _Card(
                    children: [
                      _NavRow(
                        icon: Icons.phone_in_talk_outlined,
                        title: '提醒来电',
                        subtitle: '训练前让 $coachDisplayName 打电话提醒你',
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => ReminderSettingsPage(
                              permissionStatus: sys.isPermitted,
                              requestPermission: sys.requestPermission,
                              openSystemSettings: sys.openSystemSettings,
                            ),
                          ),
                        ),
                      ),
                      const Divider(height: 1, thickness: 1, color: _line),
                      const _VideoConsentRow(),
                      const Divider(height: 1, thickness: 1, color: _line),
                      _NavRow(
                        icon: Icons.psychology_outlined,
                        title: '记忆',
                        subtitle: '管理 $coachDisplayName 记住的偏好和身体状况',
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const MemoryPage(),
                          ),
                        ),
                      ),
                      const Divider(height: 1, thickness: 1, color: _line),
                      _NavRow(
                        icon: Icons.system_update_alt,
                        title: '版本更新',
                        subtitle: '查看历史版本与更新内容',
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const AppVersionPage(),
                          ),
                        ),
                      ),
                      const Divider(height: 1, thickness: 1, color: _line),
                      _NavRow(
                        icon: Icons.cleaning_services,
                        title: '清理缓存',
                        subtitle: '前往系统设置手动清理手机缓存',
                        onTap: () => _openStorageSettings(context),
                      ),
                      const Divider(height: 1, thickness: 1, color: _line),
                      _NavRow(
                        icon: Icons.article_outlined,
                        title: '用户协议',
                        subtitle: '查看用户服务协议',
                        onTap: () =>
                            _openAgreement(context, AppConfig.agreements[1]),
                      ),
                      const Divider(height: 1, thickness: 1, color: _line),
                      _NavRow(
                        icon: Icons.privacy_tip_outlined,
                        title: '隐私政策',
                        subtitle: '查看隐私政策',
                        onTap: () =>
                            _openAgreement(context, AppConfig.agreements[0]),
                      ),
                      const Divider(height: 1, thickness: 1, color: _line),
                      _NavRow(
                        icon: Icons.person_off_outlined,
                        title: '注销账号',
                        subtitle: '永久删除账号及所有信息',
                        danger: true,
                        onTap: () => _cancelAccount(context),
                      ),
                    ],
                  ),
                  const SizedBox(height: 28),
                  SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: OutlinedButton(
                      onPressed: () => _logout(context),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _danger,
                        backgroundColor: Colors.white,
                        side: BorderSide(color: _danger.withAlpha(80)),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                      child: const Text(
                        '退出登录',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    '手机缓存需要在系统设置中手动清理。',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: _hint, fontSize: 11),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 清理缓存：普通 App 无法清系统/其他 App 缓存，只能打开系统存储设置。
  Future<void> _openStorageSettings(BuildContext context) async {
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    if (!isAndroid) {
      await showDialog<void>(
        context: context,
        builder: (_) => const _CacheDialog(android: false),
      );
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => const _CacheDialog(android: true),
    );
    if (confirmed != true || !context.mounted) {
      return;
    }
    try {
      await SystemSettings.openStorageSettings();
    } catch (error, stackTrace) {
      logUiError('打开系统存储设置失败', error, stackTrace);
      if (context.mounted) {
        await Modal.of(
          context,
        ).alertError('无法打开系统存储设置，请手动前往系统设置清理。', title: '打开失败');
      }
    }
  }

  /// 用户协议 / 隐私政策：统一走 WebLinkPage（WebView）打开配置里的地址。
  void _openAgreement(BuildContext context, Agreement agreement) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => WebLinkPage(title: agreement.title, url: agreement.url),
      ),
    );
  }

  Future<void> _logout(BuildContext context) async {
    final confirm = await Modal.of(context).confirm('确定退出登录吗？', title: '提示');
    if (!confirm || !context.mounted) {
      return;
    }
    await AppSessionScope.of(context).logout();
    if (context.mounted) {
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(builder: (_) => const AuthPage()),
        (route) => false,
      );
    }
  }

  Future<void> _cancelAccount(BuildContext context) async {
    final confirm =
        await showDialog<bool>(
          context: context,
          barrierColor: const Color(0x660B1424),
          builder: (_) => const _CancelAccountDialog(),
        ) ??
        false;
    if (!confirm || !context.mounted) {
      return;
    }
    final session = AppSessionScope.of(context);
    final rootNavigator = Navigator.of(context, rootNavigator: true);
    var loadingOpen = true;
    unawaited(
      showDialog<void>(
        context: context,
        useRootNavigator: true,
        barrierDismissible: false,
        barrierColor: const Color(0xB30B1424),
        builder: (_) => const _CancelAccountLoadingDialog(),
      ),
    );
    try {
      await LoginApi.instance.cancelAccount();
    } catch (error, stackTrace) {
      logUiError('注销账号失败', error, stackTrace);
      if (loadingOpen) {
        rootNavigator.pop();
        loadingOpen = false;
      }
      if (context.mounted) {
        await Modal.of(context).alertError(error.toString(), title: '注销失败');
      }
      return;
    }
    if (loadingOpen) {
      rootNavigator.pop();
      loadingOpen = false;
    }
    try {
      await session.clearLocalSession();
    } catch (error, stackTrace) {
      logUiError('清理本地登录态失败', error, stackTrace);
    }
    if (context.mounted) {
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(builder: (_) => const AuthPage()),
        (route) => false,
      );
    }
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
            '应用设置',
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

// ────────────────────────────────────────────────────────────── 设置分组

class _Card extends StatelessWidget {
  const _Card({required this.children});

  final List<Widget> children;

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
      child: Column(children: children),
    );
  }
}

class _NavRow extends StatelessWidget {
  const _NavRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.danger = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: danger ? _dangerBg : _mint,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  icon,
                  size: 19,
                  color: danger ? _danger : _brandInk,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: danger ? _danger : _ink,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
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
              Icon(
                Icons.chevron_right,
                size: 16,
                color: danger ? _danger.withAlpha(160) : _hint,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 训练视频上传授权（契约字段 video_consent）。
///
/// 只有用户明确同意后，训练时才会录制视频并上传到服务器用于复盘分析；
/// 关闭时不录制、不上传。开启前弹窗二次确认，保存失败自动回滚。
class _VideoConsentRow extends StatefulWidget {
  const _VideoConsentRow();

  @override
  State<_VideoConsentRow> createState() => _VideoConsentRowState();
}

class _VideoConsentRowState extends State<_VideoConsentRow> {
  LinaSettings _settings = MemoryProvider.settings;
  bool _loaded = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final settings = await MemoryProvider.loadSettings();
    if (!mounted) return;
    setState(() {
      _settings = settings;
      _loaded = true;
    });
  }

  /// 开启前必须确认隐私说明；关闭随时允许，无需确认。
  Future<void> _toggle(bool value) async {
    if (_saving) return;
    if (value) {
      final confirmed = await Modal.of(context).confirm(
        '开启后，会将做动作的画面按本次计划保存在本机，并上传用于复盘。上传后本机录像仍保留，'
        '可随时在「训练视频」中删除。关闭时不录制、不上传。',
        title: '上传训练视频',
        confirmText: '同意并开启',
      );
      if (!confirmed || !mounted) return;
    }
    final previous = _settings;
    final next = LinaSettings(
      memoryEnabled: previous.memoryEnabled,
      videoConsent: value,
      reminderCallEnabled: previous.reminderCallEnabled,
      reminderAdvanceMinutes: previous.reminderAdvanceMinutes,
    );
    setState(() {
      _settings = next;
      _saving = true;
    });
    try {
      await MemoryProvider.saveSettings(next);
    } catch (error, stackTrace) {
      logUiError('保存视频上传授权失败', error, stackTrace);
      if (mounted) {
        setState(() => _settings = previous);
        Modal.of(context).msgError('这次没存上，再试一次');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: _mint,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.videocam_outlined,
              size: 19,
              color: _brandInk,
            ),
          ),
          const SizedBox(width: 12),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '训练视频上传',
                  style: TextStyle(
                    color: _ink,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    height: 1.2,
                  ),
                ),
                SizedBox(height: 5),
                Text(
                  '同意后才录制并上传训练视频用于复盘，关闭时不录制、不上传',
                  style: TextStyle(color: _hint, fontSize: 11.5, height: 1.4),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Switch(
            key: const ValueKey('video-consent-switch'),
            value: _settings.videoConsent,
            onChanged: _loaded && !_saving ? _toggle : null,
            activeThumbColor: Colors.white,
            activeTrackColor: _brand,
          ),
        ],
      ),
    );
  }
}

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

// ────────────────────────────────────────────────────────────── 清理缓存弹窗

class _CacheDialog extends StatelessWidget {
  const _CacheDialog({required this.android});

  /// Android 给「取消 / 去清理」，iOS 只给「知道了」。
  final bool android;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 32),
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 22, 20, 16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(22),
          boxShadow: const [
            BoxShadow(
              color: Color(0x330E1726),
              blurRadius: 40,
              offset: Offset(0, 20),
              spreadRadius: -20,
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: const BoxDecoration(
                    color: _mint,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    android
                        ? Icons.cleaning_services
                        : Icons.info_outline_rounded,
                    size: 20,
                    color: _brandInk,
                  ),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    '清理手机缓存',
                    style: TextStyle(
                      color: _ink,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      height: 1.2,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              android
                  ? '将打开系统的「存储」设置页，请在那里手动清理手机缓存。'
                  : 'iOS 无法从 App 直接打开整机的存储设置。',
              style: const TextStyle(color: _body, fontSize: 12.5, height: 1.6),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: _field,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: _line),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 1),
                    child: Icon(
                      Icons.info_outline_rounded,
                      size: 15,
                      color: _hint,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      android
                          ? 'App 无法直接清理系统或其他应用的缓存，需要你手动操作。'
                          : '请前往「设置 → 通用 → iPhone 存储空间」手动清理。',
                      style: const TextStyle(
                        color: _hint,
                        fontSize: 11.5,
                        height: 1.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                if (android) ...[
                  Expanded(
                    child: _DialogButton(
                      label: '取消',
                      primary: false,
                      onPressed: () => Navigator.of(context).pop(false),
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: _DialogButton(
                    label: android ? '去清理' : '知道了',
                    primary: true,
                    onPressed: () => Navigator.of(context).pop(true),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 注销账号弹窗

class _CancelAccountLoadingDialog extends StatelessWidget {
  const _CancelAccountLoadingDialog();

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        insetPadding: EdgeInsets.zero,
        child: Center(
          child: Semantics(
            label: '正在注销账号',
            child: const SizedBox(
              width: 32,
              height: 32,
              child: CircularProgressIndicator(
                strokeWidth: 2.8,
                color: _danger,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CancelAccountDialog extends StatelessWidget {
  const _CancelAccountDialog();

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 30),
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 22, 20, 16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(22),
          boxShadow: const [
            BoxShadow(
              color: Color(0x330E1726),
              blurRadius: 40,
              offset: Offset(0, 20),
              spreadRadius: -20,
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: const BoxDecoration(
                    color: _dangerBg,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.person_off_outlined,
                    size: 20,
                    color: _danger,
                  ),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    '注销账号',
                    style: TextStyle(
                      color: _ink,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      height: 1.2,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            const Text(
              '注销后，账号、问卷、身体数据、训练计划、训练记录等所有信息将被永久删除，且无法恢复。',
              style: TextStyle(color: _body, fontSize: 12.5, height: 1.6),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: _dangerBg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: _danger.withAlpha(50)),
              ),
              child: const Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: EdgeInsets.only(top: 1),
                    child: Icon(
                      Icons.error_outline_rounded,
                      size: 15,
                      color: _danger,
                    ),
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '删除后无法恢复，请确认不再使用该账号后再操作。',
                      style: TextStyle(
                        color: _danger,
                        fontSize: 11.5,
                        height: 1.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(
                  child: _DialogButton(
                    label: '取消',
                    primary: false,
                    onPressed: () => Navigator.of(context).pop(false),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _DialogButton(
                    label: '确认注销',
                    primary: true,
                    danger: true,
                    onPressed: () => Navigator.of(context).pop(true),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DialogButton extends StatelessWidget {
  const _DialogButton({
    required this.label,
    required this.primary,
    required this.onPressed,
    this.danger = false,
  });

  final String label;
  final bool primary;
  final VoidCallback onPressed;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(14);
    if (!primary) {
      return TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          minimumSize: const Size.fromHeight(46),
          foregroundColor: _body,
          backgroundColor: _field,
          shape: RoundedRectangleBorder(borderRadius: radius),
        ),
        child: Text(
          label,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: danger ? _danger : null,
        gradient: danger ? null : _brandGradient,
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: danger ? const Color(0x33F2495C) : const Color(0x3300C48C),
            blurRadius: 18,
            spreadRadius: -10,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: SizedBox(
        height: 46,
        child: FilledButton(
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            backgroundColor: Colors.transparent,
            disabledBackgroundColor: Colors.transparent,
            foregroundColor: Colors.white,
            elevation: 0,
            shadowColor: Colors.transparent,
            shape: RoundedRectangleBorder(borderRadius: radius),
          ),
          child: Text(
            label,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800),
          ),
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────── 色板

const _bg = Color(0xFFF4F7FB);
const _ink = Color(0xFF0E1726);
const _body = Color(0xFF5A6B85);
const _hint = Color(0xFF97A5BB);
const _line = Color(0xFFE6EBF3);
const _field = Color(0xFFF6F8FC);
const _mint = Color(0xFFE8F9F3);
const _danger = Color(0xFFF2495C);
const _dangerBg = Color(0xFFFFF1F3);
const _brand = Color(0xFF00C48C);
const _brandInk = Color(0xFF00A87A);
const _blue = Color(0xFF2E7CF6);

/// 品牌青绿 → 品牌蓝，弹窗主按钮。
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
