import 'package:flutter/material.dart';

import '../pages/common/web_link_page.dart';
import 'app_config.dart';
import 'cache.dart';

/// 隐私政策同意状态（本地持久化）。
///
/// 政策内容更新后把 [version] 改掉，老用户下次启动会重新征得同意。
/// 同时记录同意时间，作为「用户已同意」的留痕。
class PrivacyConsent {
  const PrivacyConsent();

  /// 当前协议版本，与 legal 目录下两份文档的「版本 v1.0」保持一致。
  static const version = '1.0';

  static const _versionKey = 'privacy_consent_version';
  static const _timeKey = 'privacy_consent_at';

  Future<bool> isAccepted() async =>
      await Cache.local.get(_versionKey) == version;

  Future<void> accept() async {
    await Cache.local.set(_versionKey, version);
    await Cache.local.set(_timeKey, DateTime.now().toIso8601String());
  }
}

/// 首启隐私同意面板，直接嵌在欢迎页（启动页）底部。
///
/// 由宿主页面控制展示时机与后续动作：只有用户点「同意并继续」后，
/// 才会开始恢复登录态、进入首页/登录页。
class PrivacyConsentPanel extends StatelessWidget {
  const PrivacyConsentPanel({
    super.key,
    required this.onAgree,
    required this.onDecline,
  });

  final VoidCallback onAgree;
  final VoidCallback onDecline;

  void _openAgreement(BuildContext context, int index) {
    final agreement = AppConfig.agreements[index];
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => WebLinkPage(title: agreement.title, url: agreement.url),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(
        22,
        22,
        22,
        16 + MediaQuery.paddingOf(context).bottom,
      ),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
        boxShadow: [
          BoxShadow(
            color: Color(0x33080E1A),
            blurRadius: 30,
            spreadRadius: -12,
            offset: Offset(0, -10),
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
                decoration: BoxDecoration(
                  color: const Color(0xFFE8FBF4),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.shield_outlined,
                  size: 20,
                  color: Color(0xFF0B7A5B),
                ),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  '隐私政策与用户协议',
                  style: TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF0E1726),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const Text(
            '欢迎使用聆悦健身。请阅读并同意以下条款后开始使用：',
            style: TextStyle(
              fontSize: 13,
              height: 1.7,
              color: Color(0xFF5A6B85),
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            '· 手机号用于注册登录与账号安全；\n'
            '· 身高、体重、伤病与训练记录用于生成训练计划；\n'
            '· 摄像头画面默认只在本机识别，不录制、不保存；\n'
            '· 仅在你开启「训练视频上传」并同意后，才会录制训练视频并上传，'
            '用于动作复盘，可随时在「训练视频」中删除；\n'
            '· 麦克风仅用于与教练的语音对话；\n'
            '· 我们不会向第三方出售你的个人信息。',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.75,
              color: Color(0xFF5A6B85),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: [
              _AgreementChip(
                label: '《用户服务协议》',
                onTap: () => _openAgreement(context, 1),
              ),
              _AgreementChip(
                label: '《隐私政策》',
                onTap: () => _openAgreement(context, 0),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              TextButton(
                onPressed: onDecline,
                style: TextButton.styleFrom(
                  foregroundColor: const Color(0xFF7B8AA3),
                ),
                child: const Text('不同意'),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: SizedBox(
                  height: 48,
                  child: FilledButton(
                    onPressed: onAgree,
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF00C48C),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: const Text(
                      '同意并继续',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AgreementChip extends StatelessWidget {
  const _AgreementChip({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xFFF6F8FC),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFFE6EBF3)),
        ),
        child: Text(
          label,
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: Color(0xFF2E7CF6),
          ),
        ),
      ),
    );
  }
}
