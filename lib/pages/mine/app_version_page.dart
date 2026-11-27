import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../api/business/app_version_api.dart';
import '../../app/app_config.dart';
import '../../models/app_version.dart';
import '../../utils/ui.dart';

const _bg = Color(0xFFF4F7FC);
const _ink = Color(0xFF0E1726);
const _bodyColor = Color(0xFF5A6B85);
const _hint = Color(0xFF97A5BB);
const _line = Color(0xFFE6EBF3);
const _brand = Color(0xFF00C48C);
const _brandInk = Color(0xFF0B7A5B);
const _mint = Color(0xFFE8FBF4);
const _danger = Color(0xFFF2495C);
const _dangerBg = Color(0xFFFFF1F3);
const _heroGradient = LinearGradient(
  colors: [Color(0xFF0B1424), Color(0xFF132238)],
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
);

/// 版本更新：按当前平台拉取全部已发布版本，有比本机更高的版本时给出「立即更新」。
///
/// 对应后台 `AppForVersionController#published`（`GET /app/appVersion/published`）：
/// Android 查 `android`、iOS 查 `ios`，返回按 versionCode 倒序的已发布版本。
class AppVersionPage extends StatefulWidget {
  const AppVersionPage({
    super.key,
    this.api,
    this.currentVersion,
    this.platform,
  });

  /// 版本接口，默认走 [AppVersionApi.instance]；测试时可以注入假实现。
  final AppVersionApi? api;

  /// 本机版本号，默认取 `.env` 里的 APP_VERSION；测试时可显式传入。
  final String? currentVersion;

  /// 平台，默认按运行平台判断；取值 android / ios。
  final String? platform;

  @override
  State<AppVersionPage> createState() => _AppVersionPageState();
}

class _AppVersionPageState extends State<AppVersionPage> {
  List<AppVersion> _versions = const [];
  bool _loading = true;
  String? _error;

  AppVersionApi get _api => widget.api ?? AppVersionApi.instance;

  String get _currentVersion => widget.currentVersion ?? AppConfig.version;

  String get _platform =>
      widget.platform ??
      (defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android');

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final versions = await _api.listPublished(_platform);
      if (!mounted) {
        return;
      }
      setState(() {
        // 后台已按 versionCode 倒序，这里再按版本名称排一次，防止数据异常。
        _versions = [...versions]
          ..sort((a, b) => compareVersion(b.versionName, a.versionName));
        _loading = false;
      });
    } catch (error, stackTrace) {
      logUiError('加载版本列表失败', error, stackTrace);
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = error.toString();
      });
    }
  }

  AppVersion? get _latest => _versions.isEmpty ? null : _versions.first;

  /// 最新版本比本机高时需要展示更新按钮。
  bool get _hasUpdate {
    final latest = _latest;
    if (latest == null) {
      return false;
    }
    return compareVersion(latest.versionName, _currentVersion) > 0;
  }

  Future<void> _openDownload(AppVersion version) async {
    final url = version.downloadUrl;
    if (url == null || url.isEmpty) {
      _toast('该版本未配置下载地址');
      return;
    }
    final uri = Uri.tryParse(url);
    if (uri == null) {
      _toast('下载地址不正确');
      return;
    }
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && mounted) {
      _toast('下载地址没打开，你过一会儿再试');
    }
  }

  void _toast(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
      );
  }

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
            _buildHeader(context),
            Expanded(child: _buildBody()),
            if (!_loading && _error == null && _versions.isNotEmpty)
              _buildBottomBar(context),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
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
            onPressed: () => Navigator.of(context).pop(),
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
            '版本更新',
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

  Widget _buildBody() {
    if (_loading) {
      return const Center(
        child: SizedBox(
          width: 26,
          height: 26,
          child: CircularProgressIndicator(strokeWidth: 2.4),
        ),
      );
    }
    if (_error != null) {
      return _buildError();
    }
    return ListView(
      padding: EdgeInsets.fromLTRB(
        22,
        16,
        22,
        24 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        _buildCurrentVersionCard(),
        const SizedBox(height: 16),
        if (_versions.isEmpty)
          _buildEmpty()
        else ...[
          const Text(
            '更新记录',
            style: TextStyle(
              color: _ink,
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          for (var index = 0; index < _versions.length; index++) ...[
            if (index > 0) const SizedBox(height: 12),
            _VersionCard(
              version: _versions[index],
              isLatest: index == 0,
              isCurrent:
                  compareVersion(
                    _versions[index].versionName,
                    _currentVersion,
                  ) ==
                  0,
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildCurrentVersionCard() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _line),
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: _mint,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.phone_android_rounded,
              size: 20,
              color: _brandInk,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '当前版本',
                  style: TextStyle(fontSize: 11.5, color: _hint),
                ),
                const SizedBox(height: 2),
                Text(
                  'v$_currentVersion · ${_platformLabel(_platform)}',
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w700,
                    color: _ink,
                  ),
                ),
              ],
            ),
          ),
          Text(
            _hasUpdate ? '有新版本' : '已是最新',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: _hasUpdate ? _danger : _brandInk,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmpty() {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 36),
      alignment: Alignment.center,
      child: const Column(
        children: [
          Icon(Icons.history_toggle_off, size: 42, color: _hint),
          SizedBox(height: 12),
          Text('暂无版本记录', style: TextStyle(fontSize: 13.5, color: _hint)),
        ],
      ),
    );
  }

  Widget _buildError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off, size: 44, color: _hint),
            const SizedBox(height: 12),
            const Text(
              '版本信息加载失败',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Text(
              _error!,
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12.5, color: _hint),
            ),
            const SizedBox(height: 18),
            FilledButton.tonal(onPressed: _load, child: const Text('重新加载')),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomBar(BuildContext context) {
    final latest = _latest;
    return Container(
      padding: EdgeInsets.fromLTRB(
        22,
        12,
        22,
        12 + MediaQuery.paddingOf(context).bottom,
      ),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: _line)),
      ),
      child: _hasUpdate && latest != null
          ? SizedBox(
              height: 50,
              width: double.infinity,
              child: FilledButton(
                onPressed: () => _openDownload(latest),
                style: FilledButton.styleFrom(
                  backgroundColor: _brand,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(15),
                  ),
                ),
                child: Text(
                  latest.forceUpdate ? '立即更新（强制）' : '立即更新',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            )
          : const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text(
                '已是最新版本',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: _hint),
              ),
            ),
    );
  }
}

String _platformLabel(String platform) => platform == 'ios' ? 'iOS' : 'Android';

String _formatDate(DateTime? date) {
  if (date == null) {
    return '';
  }
  String two(int value) => value.toString().padLeft(2, '0');
  return '${date.year}-${two(date.month)}-${two(date.day)}';
}

class _VersionCard extends StatelessWidget {
  const _VersionCard({
    required this.version,
    required this.isLatest,
    required this.isCurrent,
  });

  final AppVersion version;
  final bool isLatest;
  final bool isCurrent;

  @override
  Widget build(BuildContext context) {
    final sizeText = version.fileSizeText;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isLatest ? _brand.withValues(alpha: 0.45) : _line,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'v${version.versionName}',
                style: const TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w800,
                  color: _ink,
                ),
              ),
              const SizedBox(width: 8),
              if (isLatest)
                const _Badge(text: '最新', background: _mint, color: _brandInk),
              if (isCurrent) ...[
                const SizedBox(width: 6),
                const _Badge(
                  text: '当前',
                  background: Color(0xFFEAF2FF),
                  color: Color(0xFF1E4E93),
                ),
              ],
              if (version.forceUpdate) ...[
                const SizedBox(width: 6),
                const _Badge(
                  text: '强制更新',
                  background: _dangerBg,
                  color: _danger,
                ),
              ],
              const Spacer(),
              if (_formatDate(version.publishedAt).isNotEmpty)
                Text(
                  _formatDate(version.publishedAt),
                  style: const TextStyle(fontSize: 11.5, color: _hint),
                ),
            ],
          ),
          if (version.updateLines.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (final line in version.updateLines)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(top: 6),
                      child: SizedBox(
                        width: 5,
                        height: 5,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: _brand,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        line,
                        style: const TextStyle(
                          fontSize: 12.8,
                          height: 1.6,
                          color: _bodyColor,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
          if (sizeText != null || version.minOsVersion != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                if (sizeText != null)
                  Text(
                    '安装包 $sizeText',
                    style: const TextStyle(fontSize: 11.5, color: _hint),
                  ),
                if (sizeText != null && version.minOsVersion != null)
                  const Text(
                    ' · ',
                    style: TextStyle(fontSize: 11.5, color: _hint),
                  ),
                if (version.minOsVersion != null)
                  Text(
                    '要求 ${version.minOsVersion}',
                    style: const TextStyle(fontSize: 11.5, color: _hint),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({
    required this.text,
    required this.background,
    required this.color,
  });

  final String text;
  final Color background;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}
