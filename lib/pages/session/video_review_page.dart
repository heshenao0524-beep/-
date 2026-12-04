import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../app/lumi_design.dart';
import 'package:video_player/video_player.dart';

import '../../utils/media_url.dart';
import '../../video/pose_track.dart';
import '../common/web_link_page.dart';
import 'session_theme.dart';

/// 训练复盘页：回放已上传的训练视频，按播放进度叠加关键点骨骼线。
///
/// 骨骼线只出现在这里（guiding 实时画面绝不渲染）；且只高亮与本组错误
/// 相关的关节（jointsForError + 错误记录），其余关节淡色衬托。
/// 视频地址来自服务端列表/详情（短时效签名 URL），过期时提示重新进入。
class VideoReviewPage extends StatefulWidget {
  const VideoReviewPage({
    super.key,
    required this.videoUrl,
    this.localPath,
    this.playlistControls,
    this.onComplete,
    this.track,
    this.errors = const {},
    this.title = '训练复盘',
  });

  /// 播放地址（相对路径会拼上 API 基地址）。
  final String videoUrl;
  final String? localPath;
  final Widget? playlistControls;
  final VoidCallback? onComplete;

  /// 本地关键点轨迹；没有时降级为纯视频回放。
  final PoseTrack? track;

  /// 本组错误记录：中文说法 → 出现的次数序号。
  final Map<String, List<int>> errors;

  final String title;

  @override
  State<VideoReviewPage> createState() => _VideoReviewPageState();
}

class _VideoReviewPageState extends State<VideoReviewPage> {
  VideoPlayerController? _player;
  bool _ready = false;
  bool _failed = false;
  bool _completed = false;

  /// 单独查看某条错误的关节高亮；null 表示高亮全部错误关节的并集。
  String? _selectedError;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    try {
      final path = widget.localPath;
      final url = path == null ? resolveMediaUrl(widget.videoUrl) : '';
      if (path == null && url.isEmpty) throw StateError('missing video');
      final player = path != null
          ? VideoPlayerController.file(File(path))
          : VideoPlayerController.networkUrl(Uri.parse(url));
      _player = player;
      await player.initialize();
      if (!mounted || !identical(player, _player)) return;
      player.addListener(_onTick);
      setState(() => _ready = true);
      await player.play();
    } catch (_) {
      // 签名过期 / 网络失败：给出重试与网页兜底，不白屏。
      if (mounted) setState(() => _failed = true);
    }
  }

  void _onTick() {
    if (!mounted) return;
    final value = _player?.value;
    if (value?.hasError == true) _failed = true;
    if (value?.isCompleted == true && !_completed && !_failed) {
      _completed = true;
      widget.onComplete?.call();
    }
    setState(() {});
  }

  @override
  void dispose() {
    _player?.removeListener(_onTick);
    _player?.dispose();
    super.dispose();
  }

  Set<String> get _highlight {
    final selected = _selectedError;
    return jointsForRecordedErrors(
      selected != null ? [selected] : widget.errors.keys,
    );
  }

  @override
  Widget build(BuildContext context) {
    final track = widget.track;
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Lumi.skyTint, Lumi.canvas, Lumi.canvas],
            stops: [0, 0.4, 1],
          ),
        ),
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
                child: Row(
                  children: [
                    RoundIconButton(
                      icon: Icons.arrow_back,
                      tooltip: '返回',
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: SessionColors.ink,
                            ),
                          ),
                          if (track != null)
                            Text(
                              '${track.exerciseName.isEmpty ? track.exerciseCode : track.exerciseName}'
                              ' · 第${track.setIndex + 1}组',
                              style: const TextStyle(
                                fontSize: 12,
                                color: SessionColors.inkSoft,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                  children: [
                    if (widget.playlistControls != null)
                      widget.playlistControls!,
                    _videoArea(),
                    const SizedBox(height: 16),
                    _errorList(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── 视频 + 骨骼线 ─────────────────────────────────────

  Widget _videoArea() {
    final player = _player;
    if (_failed || player == null) return _videoFallback();
    if (!_ready) {
      return const AspectRatio(
        aspectRatio: 4 / 3,
        child: Center(child: CircularProgressIndicator(strokeWidth: 2.5)),
      );
    }
    final value = player.value;
    final position = value.position;
    final duration = value.duration;
    final track = widget.track;
    final frame = track?.frameAt(position.inMilliseconds / 1000);
    return Column(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: AspectRatio(
            aspectRatio: value.aspectRatio == 0 ? 4 / 3 : value.aspectRatio,
            child: Stack(
              fit: StackFit.expand,
              children: [
                VideoPlayer(player),
                if (track != null)
                  CustomPaint(
                    painter: SkeletonPainter(
                      frame: frame,
                      highlight: _highlight,
                      videoSize: value.size,
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            RoundIconButton(
              icon: value.isPlaying ? Icons.pause : Icons.play_arrow,
              tooltip: value.isPlaying ? '暂停' : '播放',
              onPressed: () {
                if (value.isPlaying) {
                  unawaited(player.pause());
                } else {
                  unawaited(player.play());
                }
                setState(() {});
              },
            ),
            const SizedBox(width: 10),
            Text(
              '${formatClock(position)} / ${formatClock(duration)}',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: SessionColors.inkSoft,
              ),
            ),
            Expanded(
              child: Slider(
                value: duration.inMilliseconds <= 0
                    ? 0
                    : position.inMilliseconds
                          .clamp(0, duration.inMilliseconds)
                          .toDouble(),
                max: duration.inMilliseconds <= 0
                    ? 1
                    : duration.inMilliseconds.toDouble(),
                activeColor: SessionColors.forest,
                inactiveColor: SessionColors.line,
                onChanged: duration.inMilliseconds <= 0
                    ? null
                    : (v) => player.seekTo(Duration(milliseconds: v.round())),
              ),
            ),
          ],
        ),
        if (track == null)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text(
              '这段视频没有本机关键点轨迹，仅回放画面',
              style: TextStyle(fontSize: 11.5, color: SessionColors.inkSoft),
            ),
          ),
      ],
    );
  }

  Widget _videoFallback() {
    return SessionCard(
      child: Column(
        children: [
          const Icon(
            Icons.videocam_off_outlined,
            size: 34,
            color: SessionColors.inkSoft,
          ),
          const SizedBox(height: 10),
          Text(
            widget.localPath != null || widget.videoUrl.isEmpty
                ? '这段本机录像暂时无法播放'
                : '视频暂时打不开，可能是播放链接已过期',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: SessionColors.inkSoft),
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              OutlinedButton(
                onPressed: () {
                  setState(() {
                    _failed = false;
                    _ready = false;
                  });
                  _player?.removeListener(_onTick);
                  _player?.dispose();
                  _player = null;
                  unawaited(_open());
                },
                child: const Text('重试'),
              ),
              if (widget.localPath == null && widget.videoUrl.isNotEmpty) ...[
                const SizedBox(width: 10),
                OutlinedButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => WebLinkPage(
                        title: '训练视频',
                        url: resolveMediaUrl(widget.videoUrl),
                      ),
                    ),
                  ),
                  child: const Text('网页查看'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  // ── 错误对照 ─────────────────────────────────────────

  Widget _errorList() {
    final errors =
        widget.errors.entries.where((e) => e.value.isNotEmpty).toList()
          ..sort((a, b) => b.value.length.compareTo(a.value.length));
    return SessionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '本组错误对照',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: SessionColors.ink,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            errors.isEmpty ? '这一组没有记录到错误，动作很稳' : '点一条错误，画面里只高亮它涉及的关节',
            style: const TextStyle(
              fontSize: 11.5,
              color: SessionColors.inkSoft,
            ),
          ),
          for (final e in errors) ...[
            const SizedBox(height: 10),
            _ErrorRow(
              label: e.key,
              reps: List.of(e.value)..sort(),
              selected: _selectedError == e.key,
              joints: jointsForRecordedErrors([e.key]),
              onTap: () => setState(
                () => _selectedError = _selectedError == e.key ? null : e.key,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ErrorRow extends StatelessWidget {
  const _ErrorRow({
    required this.label,
    required this.reps,
    required this.selected,
    required this.joints,
    required this.onTap,
  });

  final String label;
  final List<int> reps;
  final bool selected;
  final Set<String> joints;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? SessionColors.warnBg : SessionColors.page,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(
                selected
                    ? Icons.center_focus_strong
                    : Icons.error_outline_rounded,
                size: 18,
                color: SessionColors.warn,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: SessionColors.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '第 ${reps.join('、')} 次 · 共 ${reps.length} 次'
                      '${joints.isEmpty ? '' : ' · 高亮 ${joints.length} 个关节'}',
                      style: const TextStyle(
                        fontSize: 11,
                        color: SessionColors.inkSoft,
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
}

/// 复盘骨骼线画笔：按播放进度对应的姿态帧画骨骼。
///
/// 只高亮错误相关关节（连线两端都命中才亮），其余关节/连线淡色衬托；
/// 置信度不足的关键点不画，避免抖动的假骨架。
class SkeletonPainter extends CustomPainter {
  SkeletonPainter({
    required this.frame,
    required this.highlight,
    required this.videoSize,
  });

  final PoseTrackFrame? frame;
  final Set<String> highlight;
  final Size videoSize;

  static const _accent = Lumi.warm;
  static const _minConfidence = 0.3;

  @override
  void paint(Canvas canvas, Size size) {
    final f = frame;
    if (f == null || videoSize.isEmpty || size.isEmpty) return;
    // 视频按 BoxFit.contain 居中显示，轨迹坐标要映射到实际显示区域。
    final fitted = applyBoxFit(BoxFit.contain, videoSize, size);
    final rect = Alignment.center.inscribe(
      fitted.destination,
      Offset.zero & size,
    );

    Offset? pointOf(String joint) {
      final index = kCocoJointIndex[joint];
      if (index == null) return null;
      final x = f.points[index * 3];
      final y = f.points[index * 3 + 1];
      final conf = f.points[index * 3 + 2];
      if (conf < _minConfidence) return null;
      return rect.topLeft +
          Offset(x / f.width * rect.width, y / f.height * rect.height);
    }

    final faintLine = Paint()
      ..color = Colors.white.withValues(alpha: 0.22)
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    final hotLine = Paint()
      ..color = _accent
      ..strokeWidth = 3.5
      ..strokeCap = StrokeCap.round;
    final faintDot = Paint()..color = Colors.white.withValues(alpha: 0.3);
    final hotDot = Paint()..color = _accent;
    final hotRing = Paint()
      ..color = Colors.white.withValues(alpha: 0.85)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;

    // 先画淡色骨骼，再叠高亮部分，保证错误关节始终在最上层。
    final hotEdges = <(Offset, Offset)>[];
    for (final (a, b) in kSkeletonEdges) {
      final pa = pointOf(a), pb = pointOf(b);
      if (pa == null || pb == null) continue;
      if (highlight.contains(a) && highlight.contains(b)) {
        hotEdges.add((pa, pb));
      } else {
        canvas.drawLine(pa, pb, faintLine);
      }
    }
    for (final joint in kCocoJointNames) {
      final p = pointOf(joint);
      if (p == null) continue;
      if (!highlight.contains(joint)) canvas.drawCircle(p, 2.5, faintDot);
    }
    for (final (pa, pb) in hotEdges) {
      canvas.drawLine(pa, pb, hotLine);
    }
    for (final joint in highlight) {
      final p = pointOf(joint);
      if (p == null) continue;
      canvas.drawCircle(p, 5, hotDot);
      canvas.drawCircle(p, 5, hotRing);
    }
  }

  @override
  bool shouldRepaint(SkeletonPainter oldDelegate) =>
      !identical(oldDelegate.frame, frame) ||
      oldDelegate.videoSize != videoSize ||
      oldDelegate.highlight.length != highlight.length ||
      !oldDelegate.highlight.containsAll(highlight);
}
