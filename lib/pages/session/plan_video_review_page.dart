import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../video/pose_track.dart';
import '../../video/training_video_store.dart';
import 'video_review_page.dart';

/// 整份计划只开一个播放器页面；每段使用自己的姿态时间轴和纠错记录。
class PlanVideoReviewPage extends StatefulWidget {
  const PlanVideoReviewPage({
    super.key,
    required this.plan,
    this.remoteUrls = const {},
    this.localOnly = false,
  });
  final TrainingVideoPlan plan;
  final Map<String, String> remoteUrls;
  final bool localOnly;
  @override
  State<PlanVideoReviewPage> createState() => _PlanVideoReviewPageState();
}

class _PlanVideoReviewPageState extends State<PlanVideoReviewPage> {
  int _index = 0;
  late Future<({String? path, PoseTrack? track})> _source = _read(_clip);
  TrainingClip get _clip => widget.plan.clips[_index];

  Future<({String? path, PoseTrack? track})> _read(TrainingClip clip) async {
    String? path;
    PoseTrack? track;
    try {
      if (await File(clip.videoPath).length() > 0) path = clip.videoPath;
    } catch (_) {}
    try {
      track = PoseTrack.fromJson(
        jsonDecode(await File(clip.trackPath).readAsString()),
      );
    } catch (_) {}
    return (path: path, track: track);
  }

  void _select(int i) {
    if (!mounted || i < 0 || i >= widget.plan.clips.length) return;
    setState(() {
      _index = i;
      _source = _read(_clip);
    });
  }

  @override
  Widget build(BuildContext context) {
    final i = _index, n = widget.plan.clips.length;
    return FutureBuilder<({String? path, PoseTrack? track})>(
      future: _source,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return Scaffold(
            appBar: AppBar(title: Text(widget.plan.title)),
            body: const Center(child: CircularProgressIndicator()),
          );
        }
        final clip = _clip;
        return VideoReviewPage(
          key: ValueKey(clip.id),
          title: widget.plan.title,
          localPath: snap.data?.path,
          videoUrl: widget.localOnly
              ? ''
              : widget.remoteUrls[clip.remoteId] ?? clip.remoteUrl ?? '',
          track: snap.data?.track,
          errors: clip.errors,
          onComplete: i + 1 < n ? () => _select(i + 1) : null,
          playlistControls: Row(
            children: [
              IconButton(
                tooltip: '上一段',
                onPressed: i > 0 ? () => _select(i - 1) : null,
                icon: const Icon(Icons.skip_previous),
              ),
              Expanded(
                child: Text(
                  '${clip.exerciseName} · ${i + 1}/$n',
                  textAlign: TextAlign.center,
                ),
              ),
              IconButton(
                tooltip: '下一段',
                onPressed: i + 1 < n ? () => _select(i + 1) : null,
                icon: const Icon(Icons.skip_next),
              ),
            ],
          ),
        );
      },
    );
  }
}
