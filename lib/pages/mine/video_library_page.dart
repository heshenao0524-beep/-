import 'package:flutter/material.dart';

import '../../api/v1/video_v1_api.dart';
import '../../app/lumi_design.dart';
import '../../memory/memory_provider.dart';
import '../../utils/lina_log.dart';
import '../../app/app_session.dart';
import '../session/plan_video_review_page.dart';
import '../../video/training_video_store.dart';
import '../session/video_review_page.dart';

/// 一次计划一条本机回放。云端备份不阻塞本机列表，未关联的云端视频单独保留。
class VideoLibraryPage extends StatefulWidget {
  const VideoLibraryPage({super.key, this.api, this.store, this.uploader});

  /// 契约接口；测试可注入替身。
  final VideoV1Api? api;
  final TrainingVideoStore? store;
  final TrainingVideoUploader? uploader;

  @override
  State<VideoLibraryPage> createState() => _VideoLibraryPageState();
}

class _VideoLibraryPageState extends State<VideoLibraryPage> {
  late final TrainingVideoStore _store = widget.store ?? TrainingVideoStore();
  late final TrainingVideoUploader _uploader =
      widget.uploader ?? TrainingVideoUploader(store: _store);
  VideoV1Api get _api => widget.api ?? VideoV1Api.instance;

  List<Map<String, dynamic>> _remote = const [];
  final _owner = AppSession.current?.id ?? '';
  List<TrainingVideoPlan> _plans = const [];
  bool _hasPending = false;
  String? _localError;
  int _generation = 0;
  bool get _sameOwner => _owner == (AppSession.current?.id ?? '');
  bool _loading = true;
  bool _uploading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
    MemoryProvider.loadSettings().then((_) {
      if (mounted && _sameOwner) setState(() {});
    });
  }

  Future<void> _load() async {
    final token = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
      _localError = null;
    });
    try {
      final all = await _store.loadClips();
      if (!mounted || token != _generation || !_sameOwner) return;
      final clips = all.where((c) => c.ownerId == null || c.ownerId == _owner);
      setState(() {
        _plans = TrainingVideoPlan.group(clips);
        _hasPending = clips.any((c) => c.ownerId == _owner && !c.uploaded);
      });
    } catch (_) {
      if (!mounted || token != _generation) return;
      setState(() => _localError = '本机录像清单暂时无法读取，原文件未删除');
    }
    List<Map<String, dynamic>> remote = const [];
    String? error;
    try {
      remote = await _api.list();
    } catch (_) {
      error = '已上传的视频暂时拿不到，请稍后重试';
    }
    if (!mounted || token != _generation || !_sameOwner) return;
    setState(() {
      _remote = remote;
      _error = error;
      _loading = false;
    });
  }

  static String? _pick(Map<String, dynamic> item, List<String> keys) {
    for (final key in keys) {
      final value = item[key];
      if (value is String && value.isNotEmpty) return value;
      if (value is num) return '$value';
    }
    return null;
  }

  static String? _remoteId(Map<String, dynamic> item) =>
      _pick(item, const ['id', 'videoId', 'video_id']);

  static String? _remoteUrl(Map<String, dynamic> item) => _pick(item, const [
    'playUrl',
    'play_url',
    'url',
    'videoUrl',
    'video_url',
    'fileUrl',
    'file_url',
    'path',
  ]);

  /// 没有关联本机计划的云端视频仍按服务端地址回放。
  Future<void> _openReview(Map<String, dynamic> item) async {
    final url = _remoteUrl(item);
    if (url == null) {
      _toast('这条视频还没有播放地址');
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => VideoReviewPage(
          videoUrl: url,
          title:
              _pick(item, const ['name', 'fileName', 'file_name', 'title']) ??
              '训练复盘',
        ),
      ),
    );
  }

  Future<void> _delete(Map<String, dynamic> item) async {
    final id = _remoteId(item);
    if (id == null) {
      _toast('这条视频缺少 id，暂时无法删除');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除这段训练视频？'),
        content: const Text('将从云端删除这条视频，无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await _api.delete(id);
      _toast('已删除');
      if (mounted) await _load();
    } catch (e) {
      linaLog('video', '删除视频失败：$e');
      _toast('删除失败，请稍后重试');
    }
  }

  Future<void> _retryUpload() async {
    if (!mounted || _uploading || !_sameOwner) return;
    setState(() => _uploading = true);
    try {
      await _uploader.uploadPending();
      if (mounted) await _load();
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _deletePlan(TrainingVideoPlan plan) async {
    final localOnly = plan.isDeviceArchive;
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除这次计划录像？'),
        content: Text(
          localOnly ? '只删除这次旧版录像的本机文件，无法恢复。' : '将删除这次计划的本机录像及已关联的云端视频，无法恢复。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted || !_sameOwner) return;
    try {
      for (final part in plan.clips) {
        await _store.withClip(part.videoPath, () async {
          if (!_sameOwner) throw StateError('account changed');
          final clip = (await _store.loadClips())
              .where((c) => c.id == part.id && c.ownerId == part.ownerId)
              .firstOrNull;
          if (clip == null) return;
          if (!localOnly && clip.uploaded) {
            final id =
                clip.remoteId ??
                _remote
                    .where(
                      (r) =>
                          _remoteUrl(r) == clip.remoteUrl &&
                          clip.remoteUrl != null,
                    )
                    .map(_remoteId)
                    .nonNulls
                    .firstOrNull;
            if (id == null) throw StateError('missing remote id');
            await _api.delete(id);
          }
          await _store.removeClip(clip.id);
        });
      }
      _toast('这次计划录像已删除');
    } catch (_) {
      _toast('未能全部删除，剩余录像已保留');
    }
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final consent = MemoryProvider.settings.videoConsent;
    return Scaffold(
      backgroundColor: Lumi.canvas,
      appBar: AppBar(
        backgroundColor: Lumi.canvas,
        foregroundColor: Lumi.ink,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        title: const Text(
          '训练视频',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
          children: [
            if (!consent)
              LumiCard(
                color: Lumi.warmSoft,
                child: const Text(
                  '「训练视频上传」未开启：新的训练不会录制。'
                  '可在 设置 → 训练视频上传 中开启，同意后才会录制并上传，用于复盘。',
                  style: TextStyle(fontSize: 12, height: 1.6, color: Lumi.warm),
                ),
              ),
            if (_localError != null) Text(_localError!),
            if (consent && _hasPending)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: _uploading ? null : _retryUpload,
                  child: Text(_uploading ? '上传中…' : '重试备份'),
                ),
              ),
            for (final plan in _plans)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: LumiCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 6,
                  ),
                  child: Material(
                    type: MaterialType.transparency,
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Container(
                        width: 56,
                        height: 46,
                        decoration: BoxDecoration(
                          color: Lumi.darkCanvas,
                          borderRadius: BorderRadius.circular(Lumi.radiusSm),
                        ),
                        child: const Icon(
                          Icons.play_arrow_rounded,
                          color: Lumi.darkAccent,
                        ),
                      ),
                      title: Text(
                        plan.title,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: Lumi.ink,
                        ),
                      ),
                      subtitle: Text(
                        '${plan.date.year}/${plan.date.month}/${plan.date.day} ${formatClockTime(plan.date)} · ${plan.actions.length} 个动作 · 连续回放',
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: Lumi.inkSecondary,
                        ),
                      ),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => PlanVideoReviewPage(
                            plan: plan,
                            localOnly: plan.isDeviceArchive,
                            remoteUrls: {
                              for (final item in _remote)
                                if (_remoteId(item) != null &&
                                    _remoteUrl(item) != null)
                                  _remoteId(item)!: _remoteUrl(item)!,
                            },
                          ),
                        ),
                      ),
                      trailing: IconButton(
                        tooltip: '删除这次计划录像',
                        onPressed: () => _deletePlan(plan),
                        icon: const Icon(Icons.delete_outline),
                      ),
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 12),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 48),
                child: Center(
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
              )
            else if (_error != null)
              LumiCard(
                child: Column(
                  children: [
                    Text(
                      _error!,
                      style: const TextStyle(
                        fontSize: 13,
                        color: Lumi.inkSecondary,
                      ),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton(onPressed: _load, child: const Text('重试')),
                  ],
                ),
              )
            else if (_remote.isEmpty && _plans.isEmpty && _localError == null)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 48),
                child: Text(
                  '还没有可回放的计划录像',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: Lumi.inkSecondary),
                ),
              )
            else
              for (final item in _remote)
                if (!_plans.any(
                  (p) =>
                      !p.isDeviceArchive &&
                      p.clips.any(
                        (c) =>
                            (c.remoteId != null &&
                                c.remoteId == _remoteId(item)) ||
                            (c.remoteUrl != null &&
                                c.remoteUrl == _remoteUrl(item)),
                      ),
                ))
                  _remoteTile(item),
          ],
        ),
      ),
    );
  }

  String formatClockTime(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  Widget _remoteTile(Map<String, dynamic> item) {
    final name =
        _pick(item, const ['name', 'fileName', 'file_name', 'title']) ?? '训练视频';
    final time = _pick(item, const [
      'createTime',
      'create_time',
      'uploadTime',
      'upload_time',
      'createdAt',
    ]);
    final playable = _remoteUrl(item) != null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: LumiCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: Lumi.darkCanvas,
                borderRadius: BorderRadius.circular(Lumi.radiusSm),
              ),
              child: const Icon(
                Icons.play_arrow_rounded,
                color: Lumi.darkAccent,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: playable ? () => _openReview(item) : null,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: Lumi.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      playable ? (time ?? '点击复盘回放') : '暂无播放地址',
                      style: const TextStyle(
                        fontSize: 11,
                        color: Lumi.inkSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            IconButton(
              tooltip: '删除',
              onPressed: () => _delete(item),
              icon: const Icon(
                Icons.delete_outline_rounded,
                size: 20,
                color: Lumi.inkSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
