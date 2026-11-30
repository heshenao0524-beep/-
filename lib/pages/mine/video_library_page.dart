import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../api/v1/video_v1_api.dart';
import '../../memory/memory_provider.dart';
import '../../utils/lina_log.dart';
import '../../video/pose_track.dart';
import '../../video/training_video_store.dart';
import '../session/session_theme.dart';
import '../session/video_review_page.dart';

/// 训练视频管理：服务端已上传列表（契约 GET /api/v1/video/list）+ 删除，
/// 以及本机待上传片段的补传入口。点条目进复盘页回放并高亮错误关节。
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
  List<TrainingClip> _pending = const [];
  bool _loading = true;
  bool _uploading = false;
  String? _error;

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
    List<TrainingClip> clips = const [];
    try {
      clips = await _store.loadClips();
    } catch (_) {}
    List<Map<String, dynamic>> remote = const [];
    String? error;
    try {
      remote = await _api.list();
    } catch (e) {
      // 接口没上线 / 断网：已上传的列表拿不到，本机的片段照常显示。
      linaLog('video', '已上传视频列表加载失败：$e');
      error = clips.any((c) => !c.uploaded)
          ? null
          : '已上传的视频暂时拿不到，请稍后重试';
    }
    if (!mounted) return;
    setState(() {
      _remote = remote;
      _pending = clips.where((c) => !c.uploaded).toList();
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

  /// 打开复盘：优先用列表里的播放地址（短时效签名 URL），
  /// 再按服务端 id 找本机轨迹与错误记录做骨骼高亮。
  Future<void> _openReview(Map<String, dynamic> item) async {
    final url = _remoteUrl(item);
    if (url == null) {
      _toast('这条视频还没有播放地址');
      return;
    }
    PoseTrack? track;
    var errors = const <String, List<int>>{};
    final id = _remoteId(item);
    try {
      final clip = id == null ? null : await _store.clipByRemoteId(id);
      if (clip != null) {
        errors = clip.errors;
        final file = File(clip.trackPath);
        if (await file.exists()) {
          track = PoseTrack.fromJson(jsonDecode(await file.readAsString()));
        }
      }
    } catch (_) {
      // 轨迹读不到就纯视频回放。
    }
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => VideoReviewPage(
          videoUrl: url,
          track: track,
          errors: errors,
          title: _pick(item, const ['name', 'fileName', 'file_name', 'title']) ??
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
        content: const Text('删除后服务器与本机都不再保留，无法恢复。'),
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
      try {
        final clip = await _store.clipByRemoteId(id);
        if (clip != null) await _store.removeClip(clip.id);
      } catch (_) {}
      _toast('已删除');
      await _load();
    } catch (e) {
      linaLog('video', '删除视频失败：$e');
      _toast('删除失败，请稍后重试');
    }
  }

  Future<void> _retryUpload() async {
    if (_uploading) return;
    setState(() => _uploading = true);
    try {
      await _uploader.uploadPending();
      await _load();
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  void _toast(String message) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final consent = MemoryProvider.settings.videoConsent;
    return Scaffold(
      backgroundColor: SessionColors.page,
      appBar: AppBar(
        backgroundColor: SessionColors.page,
        foregroundColor: SessionColors.ink,
        elevation: 0,
        title: const Text(
          '训练视频',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
        ),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
          children: [
            if (!consent)
              SessionCard(
                color: SessionColors.warnSoft,
                borderColor: SessionColors.warnBg,
                child: const Text(
                  '「训练视频上传」未开启：新的训练不会录制。'
                  '可在 设置 → 训练视频上传 中开启，同意后才会录制并上传，用于复盘。',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.6,
                    color: SessionColors.warn,
                  ),
                ),
              ),
            if (_pending.isNotEmpty) ...[
              const SizedBox(height: 12),
              SessionCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            '待上传',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w800,
                              color: SessionColors.ink,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: _uploading ? null : _retryUpload,
                          child: Text(_uploading ? '上传中…' : '重试上传'),
                        ),
                      ],
                    ),
                    for (final clip in _pending)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          '${clip.exerciseName.isEmpty ? clip.exerciseCode : clip.exerciseName}'
                          ' · 第${clip.setIndex + 1}组 · ${clip.createdAt.month}月${clip.createdAt.day}日',
                          style: const TextStyle(
                            fontSize: 12,
                            color: SessionColors.inkSoft,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 48),
                child: Center(child: CircularProgressIndicator(strokeWidth: 2.5)),
              )
            else if (_error != null)
              SessionCard(
                child: Column(
                  children: [
                    Text(
                      _error!,
                      style: const TextStyle(
                        fontSize: 13,
                        color: SessionColors.inkSoft,
                      ),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton(onPressed: _load, child: const Text('重试')),
                  ],
                ),
              )
            else if (_remote.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 48),
                child: Text(
                  '还没有已上传的训练视频',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: SessionColors.inkSoft),
                ),
              )
            else
              for (final item in _remote) _remoteTile(item),
          ],
        ),
      ),
    );
  }

  Widget _remoteTile(Map<String, dynamic> item) {
    final name =
        _pick(item, const ['name', 'fileName', 'file_name', 'title']) ??
        '训练视频';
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
      child: SessionCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: SessionColors.mint,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(
                Icons.play_circle_outline_rounded,
                color: SessionColors.forest,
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
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: SessionColors.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      playable ? (time ?? '点击复盘回放') : '暂无播放地址',
                      style: const TextStyle(
                        fontSize: 11,
                        color: SessionColors.inkSoft,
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
                color: SessionColors.inkSoft,
              ),
            ),
          ],
        ),
      ),
    );
  }
}