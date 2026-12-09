import 'package:flutter/material.dart';

import '../../app/lumi_design.dart';
import 'package:video_player/video_player.dart';

import '../../coach/session_plan.dart';
import 'session_theme.dart';
import '../../coach/coach_identity.dart';

/// 演示视频静音，语音由训练会话负责；看完后进入机位引导。
class DemoPage extends StatefulWidget {
  const DemoPage({
    super.key,
    required this.exercise,
    required this.exerciseIndex,
    required this.exerciseCount,
    required this.onReady,
    required this.onClose,
    this.videoUrl,
    this.sideVideoUrl,
    this.coachName = coachDisplayName,
    this.videoBuilder,
  });

  final PlannedExercise exercise;
  final int exerciseIndex;
  final int exerciseCount;
  final VoidCallback onReady;
  final VoidCallback onClose;

  /// 正面演示视频；没有就显示占位，不假装有视频。
  final String? videoUrl;
  final String? sideVideoUrl;
  final String coachName;

  /// 测试用：替换真实视频播放器。
  final Widget Function(String url)? videoBuilder;

  @override
  State<DemoPage> createState() => _DemoPageState();
}

class _DemoPageState extends State<DemoPage> {
  bool _side = false;
  VideoPlayerController? _controller;
  int _loadGeneration = 0;
  bool _failed = false;

  String? get _url =>
      _side ? (widget.sideVideoUrl ?? widget.videoUrl) : widget.videoUrl;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _loadGeneration++;
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final url = _url;
    final generation = ++_loadGeneration;
    final previous = _controller;
    _controller = null;
    await previous?.dispose();
    if (!mounted || generation != _loadGeneration) return;
    _failed = false;
    if (url == null || url.isEmpty || widget.videoBuilder != null) {
      if (mounted) setState(() {});
      return;
    }
    final c = VideoPlayerController.networkUrl(
      Uri.parse(url),
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
    );
    _controller = c;
    try {
      await c.initialize();
      if (!mounted || generation != _loadGeneration) return;
      await c.setVolume(0);
      await c.setLooping(true);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {});
    } catch (_) {
      if (mounted && generation == _loadGeneration) setState(() => _failed = true);
    }
  }

  void _togglePlay() {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    setState(() => c.value.isPlaying ? c.pause() : c.play());
  }

  @override
  Widget build(BuildContext context) {
    final ex = widget.exercise;
    return Scaffold(
      backgroundColor: SessionColors.page,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: Row(
                children: [
                  RoundIconButton(
                    icon: Icons.close,
                    tooltip: '退出',
                    onPressed: widget.onClose,
                  ),
                  const Expanded(
                    child: Text(
                      '$coachDisplayName 实时指导',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: SessionColors.ink,
                      ),
                    ),
                  ),
                  const RoundIconButton(
                    icon: Icons.more_horiz,
                    onPressed: null,
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
                children: [
                  _coachCard(),
                  const SizedBox(height: 14),
                  _video(),
                  const SizedBox(height: 18),
                  _title(ex),
                  const SizedBox(height: 14),
                  _points(ex),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
              child: Column(
                children: [
                  LimeButton(title: '看完了，摆放手机', onPressed: widget.onReady),
                  const SizedBox(height: 10),
                  const Text(
                    '看完点按钮，我们把手机摆好再开始',
                    key: ValueKey('demo-hint'),
                    style: TextStyle(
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
    );
  }

  Widget _coachCard() => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: SessionColors.mint,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: SessionColors.line),
    ),
    child: Row(
      children: [
        const CoachOrb(size: 50),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.coachName,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: SessionColors.ink,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _video() {
    final url = _url;
    final c = _controller;
    Widget content;
    if (widget.videoBuilder != null && url != null && url.isNotEmpty) {
      content = widget.videoBuilder!(url);
    } else if (c != null && c.value.isInitialized) {
      content = GestureDetector(
        onTap: _togglePlay,
        child: Stack(
          fit: StackFit.expand,
          children: [
            FittedBox(
              fit: BoxFit.cover,
              clipBehavior: Clip.hardEdge,
              child: SizedBox(
                width: c.value.size.width,
                height: c.value.size.height,
                child: VideoPlayer(c),
              ),
            ),
            if (!c.value.isPlaying) const Center(child: _PlayDisc()),
          ],
        ),
      );
    } else {
      content = Center(
        child: Text(
          _failed
              ? '视频没加载出来'
              : (url == null || url.isEmpty ? '这个动作我还没有演示视频' : '视频加载中…'),
          key: const ValueKey('demo-video-state'),
          style: const TextStyle(color: SessionColors.forestSoft),
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(28),
      child: AspectRatio(
        aspectRatio: 1.35,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Lumi.subtle, Lumi.subtleHover],
                ),
              ),
            ),
            content,
            Positioned(left: 14, top: 14, child: _angleSwitch()),
            Positioned(left: 14, bottom: 14, child: _chip('标准动作 · 0.5 倍速可查看')),
          ],
        ),
      ),
    );
  }

  Widget _angleSwitch() => Container(
    padding: const EdgeInsets.all(3),
    decoration: BoxDecoration(
      color: SessionColors.forestSoft,
      borderRadius: BorderRadius.circular(18),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [_angle('正面', !_side), _angle('侧面', _side)],
    ),
  );

  Widget _angle(String text, bool on) => GestureDetector(
    onTap: () {
      if (on) return;
      setState(() => _side = !_side);
      _load();
    },
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      decoration: BoxDecoration(
        color: on ? Colors.white : Colors.transparent,
        borderRadius: BorderRadius.circular(15),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: on ? SessionColors.ink : Colors.white70,
        ),
      ),
    ),
  );

  Widget _chip(String text) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
    decoration: BoxDecoration(
      color: SessionColors.forestSoft,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Text(
      text,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 11,
        fontWeight: FontWeight.w700,
      ),
    ),
  );

  Widget _title(PlannedExercise ex) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              ex.name,
              key: const ValueKey('demo-title'),
              style: const TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.w700,
                color: SessionColors.ink,
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: SessionColors.mint,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Text(
              '第 ${widget.exerciseIndex + 1} / ${widget.exerciseCount} 个动作',
              key: const ValueKey('demo-progress'),
              style: const TextStyle(
                fontSize: 12,
                color: SessionColors.forestSoft,
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 6),
      Text(
        '${ex.reps} 次 × ${ex.sets} 组  ·  组间休息 ${ex.restSeconds} 秒',
        key: const ValueKey('demo-plan'),
        style: const TextStyle(fontSize: 15, color: SessionColors.inkSoft),
      ),
    ],
  );

  Widget _points(PlannedExercise ex) {
    if (ex.keyPoints.isEmpty) return const SizedBox.shrink();
    return SessionCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Column(
        children: [
          for (var i = 0; i < ex.keyPoints.length; i++) ...[
            if (i > 0) const Divider(height: 1, color: SessionColors.line),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: SessionColors.mint,
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Text(
                      '${i + 1}',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        color: SessionColors.forestSoft,
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          ex.keyPoints[i].title,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: SessionColors.ink,
                          ),
                        ),
                        if (ex.keyPoints[i].detail.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text(
                              ex.keyPoints[i].detail,
                              style: const TextStyle(
                                fontSize: 13,
                                color: SessionColors.inkSoft,
                                height: 1.35,
                              ),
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

class _PlayDisc extends StatelessWidget {
  const _PlayDisc();

  @override
  Widget build(BuildContext context) => Container(
    width: 68,
    height: 68,
    decoration: const BoxDecoration(
      color: Colors.white,
      shape: BoxShape.circle,
    ),
    child: const Icon(
      Icons.play_arrow_rounded,
      size: 34,
      color: SessionColors.ink,
    ),
  );
}
