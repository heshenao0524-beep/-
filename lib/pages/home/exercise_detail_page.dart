import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import '../../api/business/exercise_api.dart';
import '../../api/system/dict/dict_service.dart';
import '../../app/app_session.dart';
import '../../app/app_tabs.dart';
import '../../app/home_refresh.dart';
import '../../app/modal.dart';
import '../../fitness/fitness_action.dart';
import '../../models/dict_item.dart';
import '../../models/exercise.dart';
import '../../models/exercise_point.dart';
import '../../models/plan_template.dart';
import '../../utils/app_logger.dart';
import '../../utils/media_url.dart';
import '../../utils/ui.dart';
import '../../widgets/exercise_demo_art.dart';
import '../../coach/session_plan.dart';
import '../session/session_page.dart';
import 'add_today_action_sheet.dart';
import 'exercise_video_page.dart';

/// 动作详情页。
///
/// 视觉稿：`design/LINA-商用布局-品牌焕新.html#detail`。
/// 结构：深色标题栏 → 动作演示区 → 名称 / 训练目标 / 三项数据 →
/// 动作要领、注意事项切换 → 底部固定操作。
///
/// 数据来源分两种：
/// - 今日动作列表：传 [PlanTemplateItem]，页面再按 exerciseId 拉完整动作资料；
/// - 动作库列表：已经有 [Exercise]，直接传 [exercise]，不再请求。
///
/// 动作要领 / 注意事项来自 App 接口
/// `GET /app/business/exercise/{id}/points`，与本页动作资料一起加载，
/// 页面不再本地拼装文案。
class ExerciseDetailPage extends StatefulWidget {
  const ExerciseDetailPage({
    super.key,
    this.item,
    this.exercise,
    this.api,
    this.dictLoader,
  }) : assert(item != null || exercise != null, 'item 和 exercise 至少传一个');

  /// 今日动作列表里的计划项，带今日组数 / 次数。
  final PlanTemplateItem? item;

  /// 动作库已经拿到的完整动作数据。
  final Exercise? exercise;

  /// 动作详情接口，默认走 [ExerciseApi.instance]；预览/测试时可以注入假实现。
  final ExerciseApi? api;

  /// 器械字典加载器，默认走 [DictService.instance]；预览/测试时可以注入假实现。
  final DictLoader? dictLoader;

  @override
  State<ExerciseDetailPage> createState() => _ExerciseDetailPageState();
}

class _ExerciseDetailPageState extends State<ExerciseDetailPage> {
  static const _gutter = 22.0;

  ExerciseApi get _api => widget.api ?? ExerciseApi.instance;

  DictLoader get _dictLoader => widget.dictLoader ?? DictService.instance.load;

  Exercise? _exercise;
  ExercisePoints? _points;
  List<DictItem> _equipmentOptions = const [];
  List<DictItem> _difficultyOptions = const [];
  VideoPlayerController? _videoController;
  bool _loading = false;
  bool _pointsLoading = false;
  bool _pointsRequested = false;
  String? _pointsError;
  bool _videoLoading = false;
  bool _videoFailed = false;
  String? _error;
  _DetailTab _tab = _DetailTab.steps;

  PlanTemplateItem? get _item => widget.item;

  bool get _aiEnabled {
    final exercise = _exercise;
    if (exercise != null && exercise.aiCoaching != null) {
      return exercise.aiEnabled;
    }
    return _item?.isAiCoaching ?? false;
  }

  String get _name {
    final name = _exercise?.name.trim() ?? '';
    if (name.isNotEmpty) return name;
    return _item?.displayName ?? '动作详情';
  }

  String get _english => _exercise?.nameEn?.trim() ?? '';

  String get _muscle {
    final name = _exercise?.primaryMuscleName?.trim() ?? '';
    if (name.isNotEmpty) return name;
    final code = _exercise?.primaryMuscle?.trim() ?? '';
    return code.isEmpty ? '—' : code;
  }

  String get _equipment {
    final raw = _exercise?.equipment?.trim() ?? '';
    if (raw.isEmpty) return '—';
    for (final item in _equipmentOptions) {
      if (item.value == raw || item.label == raw) {
        return item.label;
      }
    }
    return raw;
  }

  String get _difficulty {
    final raw = _exercise?.difficulty?.trim() ?? '';
    if (raw.isEmpty) return '—';
    for (final item in _difficultyOptions) {
      if (item.value == raw || item.label == raw) {
        return item.label;
      }
    }
    return raw;
  }

  String get _target => _item?.targetLabel ?? '';

  String get _videoUrl => resolveMediaUrl(_exercise?.videoUrl);

  @override
  void initState() {
    super.initState();
    _exercise = widget.exercise;
    _loadDicts();
    if (_exercise == null) {
      _loadExercise();
    } else {
      _initPreviewVideo();
    }
    // 动作库入口直接有 id，今日动作入口也有计划项的 exerciseId，
    // 二者都可以立刻拉要领 / 注意事项，不必等动作资料返回。
    if (_exercise?.id != null || _item?.exerciseId != null) {
      _loadPoints();
    }
  }

  @override
  void dispose() {
    _videoController?.dispose();
    super.dispose();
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
            _DetailHeader(
              muscleLabel: _muscle == '—' ? '' : _muscle,
              onBack: () => Navigator.of(context).pop(),
            ),
            Expanded(
              child: SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.only(bottom: 24),
                child: Column(
                  children: [
                    _VideoStage(
                      controller: _videoController,
                      loading: _videoLoading,
                      failed: _videoFailed,
                      videoUrl: _videoUrl,
                      onPlay: _playVideo,
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        _gutter,
                        20,
                        _gutter,
                        0,
                      ),
                      child: _buildBody(),
                    ),
                  ],
                ),
              ),
            ),
            _BottomAction(
              aiEnabled: _aiEnabled,
              onPrimary: _startTraining,
              onManual: _startManual,
              onAddToday: _addToToday,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_loading) ...[
          const LinearProgressIndicator(
            minHeight: 2,
            color: _brand,
            backgroundColor: _line,
          ),
          const SizedBox(height: 16),
        ],
        if (_aiEnabled) ...[
          const _TinyBadge(text: 'AI 指导试点'),
          const SizedBox(height: 10),
        ],
        Text(
          _name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: _ink,
            fontSize: 25,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.5,
            height: 1.25,
          ),
        ),
        if (_english.isNotEmpty) ...[
          const SizedBox(height: 7),
          Text(
            _english.toUpperCase(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: _hint,
              fontSize: 8.5,
              fontWeight: FontWeight.w600,
              letterSpacing: 1.3,
            ),
          ),
        ],
        if (_target.isNotEmpty) ...[
          const SizedBox(height: 12),
          _TargetChip(label: _target),
        ],
        if (_error != null) ...[
          const SizedBox(height: 10),
          const Text(
            '动作资料加载失败，当前显示计划中的基础信息',
            style: TextStyle(color: _hint, fontSize: 10.5, height: 1.5),
          ),
        ],
        const SizedBox(height: 18),
        _DetailStats(
          muscle: _muscle,
          equipment: _equipment,
          difficulty: _difficulty,
        ),
        const SizedBox(height: 4),
        _DetailTabs(
          selected: _tab,
          onSelected: (tab) => setState(() => _tab = tab),
        ),
        const SizedBox(height: 16),
        if (_tab == _DetailTab.steps) ..._buildSteps() else ..._buildCautions(),
      ],
    );
  }

  List<Widget> _buildSteps() => _buildPointList(isAttention: false);

  List<Widget> _buildCautions() => _buildPointList(isAttention: true);

  /// 要领 / 注意事项都取自接口，空数据给占位提示，请求失败可重试。
  List<Widget> _buildPointList({required bool isAttention}) {
    if (_pointsLoading && _points == null) {
      return const [
        Padding(
          padding: EdgeInsets.symmetric(vertical: 28),
          child: Center(
            child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2, color: _brand),
            ),
          ),
        ),
      ];
    }
    if (_pointsError != null) {
      return [
        _PointsPlaceholder(
          icon: Icons.cloud_off_rounded,
          text: '要领 / 注意事项加载失败',
          actionText: '重新加载',
          onAction: _loadPoints,
        ),
      ];
    }
    final points = isAttention
        ? (_points?.attentions ?? const <ExercisePoint>[])
        : (_points?.keyPoints ?? const <ExercisePoint>[]);
    if (points.isEmpty) {
      return [
        _PointsPlaceholder(
          icon: isAttention
              ? Icons.verified_user_outlined
              : Icons.menu_book_outlined,
          text: isAttention ? '暂无注意事项' : '暂无动作要领',
        ),
      ];
    }
    return [
      for (var i = 0; i < points.length; i++)
        _StepTile(
          index: i + 1,
          data: _StepData(title: points[i].title, body: points[i].content),
        ),
    ];
  }

  void _playVideo() {
    final url = _videoUrl;
    if (url.isEmpty) {
      Modal.of(context).msg('该动作暂未配置演示视频');
      return;
    }
    _videoController?.pause();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ExerciseVideoPage(url: url, title: _name),
      ),
    );
  }

  Future<void> _startTraining() async {
    if (!_aiEnabled) {
      Modal.of(context).msg('训练准备页建设中~');
      return;
    }
    final exercise = _exercise;
    if (exercise == null) {
      Modal.of(context).msg('动作资料还未加载完成');
      return;
    }
    final String? actionId;
    try {
      actionId = await FitnessAction.idForExerciseCode(exercise.code);
    } catch (error) {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Modal.of(context).msg('动作配置加载失败：$error');
      }
      return;
    }
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    if (actionId == null) {
      Modal.of(context).msg('暂不支持此动作的评价（编码：${exercise.code}）');
      return;
    }
    _videoController?.pause();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SessionPage(
          videoPlanTitle: exercise.name,
          exercises: [_plannedExercise(exercise)],
          exerciseModels: [exercise],
          nickname: _nickname(),
        ),
      ),
    );
  }

  /// 昵称交给训练页，开场才叫得出名字；取不到（没登录、测试里没有会话）就不传。
  String? _nickname() {
    try {
      final name = AppSessionScope.of(context).name.trim();
      return name.isEmpty ? null : name;
    } catch (_) {
      return null;
    }
  }

  /// 这个动作在今天计划里的组数、次数和要领。缺的字段用默认值，不编造。
  PlannedExercise _plannedExercise(Exercise exercise) {
    final item = _item;
    final points = _points?.keyPoints ?? const <ExercisePoint>[];
    return PlannedExercise(
      name: exercise.name,
      code: exercise.code,
      sets: item?.targetSets ?? 3,
      reps: item?.targetReps ?? 12,
      keyPoints: [
        for (final p in points.take(3)) (title: p.title, detail: p.content),
      ],
    );
  }

  Future<void> _addToToday() async {
    final exercise = _exercise;
    if (exercise == null || exercise.id == null) {
      await Modal.of(context).alertError('动作资料还未加载完成', title: '无法加入');
      return;
    }
    final added = await showAddTodayActionSheet(context, exercise: exercise);
    if (!added || !mounted) {
      return;
    }
    HomeRefresh.trigger();
    AppTabs.index.value = AppTabs.home;
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  void _startManual() {
    Modal.of(context).msg('手动记录页建设中~');
  }

  // ======================= 请求 =======================

  Future<void> _loadExercise() async {
    final item = _item;
    if (item == null) return;
    final id = item.exerciseId;
    final code = item.exerciseCode?.trim() ?? '';
    if (id == null && code.isEmpty) return;

    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // 走 App 动作库接口（登录即可读），避免管理端详情接口的权限限制。
      final exercise = await _api.getLibraryExercise(id: id, code: code);
      if (exercise != null && mounted) {
        setState(() => _exercise = exercise);
        _initPreviewVideo();
        // 计划项没有 exerciseId（只有 code）时，等动作资料回来再拉要领。
        if (!_pointsRequested) {
          _loadPoints();
        }
      }
    } catch (error, stackTrace) {
      logUiError('加载动作详情失败（exerciseId=${id ?? code}）', error, stackTrace);
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  /// 加载动作要领 / 注意事项（App 自助接口 `/app/business/exercise/{id}/points`）。
  ///
  /// 动作库入口已经带 [Exercise]，今日动作入口直接有计划项的 exerciseId；
  /// 只有计划项仅带 code 时，才等动作资料返回后再拉。
  Future<void> _loadPoints() async {
    final exerciseId = _exercise?.id ?? _item?.exerciseId;
    if (exerciseId == null) return;
    _pointsRequested = true;

    setState(() {
      _pointsLoading = true;
      _pointsError = null;
    });
    try {
      final points = await _api.getExercisePoints(exerciseId);
      if (mounted) {
        setState(() => _points = points);
      }
    } catch (error, stackTrace) {
      logUiError('加载动作要领/注意事项失败（exerciseId=$exerciseId）', error, stackTrace);
      if (mounted) {
        setState(() => _pointsError = error.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _pointsLoading = false);
      }
    }
  }

  /// 器械、动作难度统一从后台字典翻译，字典缺失时原样显示编码。
  Future<void> _loadDicts() async {
    final DictLoader loader = _dictLoader;
    try {
      final results = await Future.wait([
        loader('exercise_equipment', refresh: false),
        loader('exercise_difficulty', refresh: false),
      ]);
      if (mounted) {
        setState(() {
          _equipmentOptions = results[0];
          _difficultyOptions = results[1];
        });
      }
    } catch (error, stackTrace) {
      logUiError('加载动作字典失败', error, stackTrace);
    }
  }

  /// 初始化演示视频的首帧预览；失败时回退到设计稿插画。
  Future<void> _initPreviewVideo() async {
    final url = _videoUrl;
    await _videoController?.dispose();
    _videoController = null;
    if (url.isEmpty) {
      if (mounted) {
        setState(() {
          _videoLoading = false;
          _videoFailed = false;
        });
      }
      return;
    }

    AppLogger.debug('动作演示视频地址：$url');
    final controller = VideoPlayerController.networkUrl(Uri.parse(url));
    if (mounted) {
      setState(() {
        _videoLoading = true;
        _videoFailed = false;
      });
    }
    try {
      await controller.initialize();
      await controller.setLooping(true);
      await controller.setVolume(0);
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() {
        _videoController = controller;
        _videoLoading = false;
      });
    } catch (error, stackTrace) {
      await controller.dispose();
      logUiError('初始化动作演示视频失败', error, stackTrace);
      if (mounted) {
        setState(() {
          _videoLoading = false;
          _videoFailed = true;
        });
      }
    }
  }
}

enum _DetailTab { steps, cautions }

class _StepData {
  const _StepData({required this.title, required this.body});

  final String title;
  final String body;
}

// ────────────────────────────────────────────────────────────── 深色标题栏

class _DetailHeader extends StatelessWidget {
  const _DetailHeader({required this.muscleLabel, required this.onBack});

  final String muscleLabel;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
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
      child: SizedBox(
        height: 56,
        child: Stack(
          alignment: Alignment.center,
          children: [
            const Text(
              '动作详情',
              style: TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
            Positioned(
              left: 8,
              child: IconButton(
                onPressed: onBack,
                tooltip: '返回',
                icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
                color: Colors.white,
                style: IconButton.styleFrom(
                  fixedSize: const Size(38, 38),
                  padding: EdgeInsets.zero,
                  backgroundColor: const Color(0x14FFFFFF),
                  shape: const CircleBorder(),
                ),
              ),
            ),
            Positioned(
              right: 20,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 88),
                child: Text(
                  muscleLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    color: Color(0x94FFFFFF),
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 动作演示区

class _VideoStage extends StatelessWidget {
  const _VideoStage({
    required this.controller,
    required this.loading,
    required this.failed,
    required this.videoUrl,
    required this.onPlay,
  });

  final VideoPlayerController? controller;
  final bool loading;
  final bool failed;
  final String videoUrl;
  final VoidCallback onPlay;

  bool get _hasVideo => controller?.value.isInitialized ?? false;

  @override
  Widget build(BuildContext context) {
    final label = _hasVideo
        ? '动作演示 · 点击全屏播放'
        : videoUrl.isEmpty
        ? '动作演示 · 画面示意'
        : failed
        ? '演示视频加载失败 · 点击重试'
        : '动作演示 · 加载中…';

    return SizedBox(
      height: 239,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPlay,
        child: Stack(
          children: [
            if (_hasVideo) ...[
              const Positioned.fill(child: ColoredBox(color: Colors.black)),
              Positioned.fill(
                child: FittedBox(
                  fit: BoxFit.cover,
                  child: SizedBox(
                    width: controller!.value.size.width,
                    height: controller!.value.size.height,
                    child: VideoPlayer(controller!),
                  ),
                ),
              ),
              const Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [Color(0x00000000), Color(0x8C000000)],
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                    ),
                  ),
                ),
              ),
            ] else ...[
              const Positioned.fill(child: ColoredBox(color: _sky)),
              const Positioned.fill(
                child: CustomPaint(painter: _DotsPainter()),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 235,
                child: Center(
                  child: SizedBox(
                    width: 190,
                    height: 235,
                    child: Center(child: ExerciseDemoArt()),
                  ),
                ),
              ),
            ],
            Positioned(left: 26, top: 25, child: _PlayButton(onTap: onPlay)),
            if (loading)
              const Center(
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: _blue,
                  ),
                ),
              ),
            Positioned(
              left: 22,
              bottom: 28,
              child: Text(
                label,
                style: TextStyle(
                  color: _hasVideo ? Colors.white : _body,
                  fontSize: 9,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (_hasVideo)
              Positioned(
                left: 22,
                right: 22,
                bottom: 14,
                child: VideoProgressIndicator(
                  controller!,
                  allowScrubbing: false,
                  padding: EdgeInsets.zero,
                  colors: const VideoProgressColors(
                    playedColor: _brand,
                    bufferedColor: Colors.white38,
                    backgroundColor: Colors.white24,
                  ),
                ),
              )
            else
              const Positioned(
                left: 22,
                right: 22,
                bottom: 14,
                child: _VideoTrack(),
              ),
          ],
        ),
      ),
    );
  }
}

class _PlayButton extends StatelessWidget {
  const _PlayButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xE0FFFFFF),
      shape: const CircleBorder(),
      elevation: 0,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: const SizedBox(
          width: 45,
          height: 45,
          child: Icon(Icons.play_arrow_rounded, size: 26, color: _blue),
        ),
      ),
    );
  }
}

class _VideoTrack extends StatelessWidget {
  const _VideoTrack();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 2,
      decoration: const BoxDecoration(
        color: Color(0x382E7CF6),
        borderRadius: BorderRadius.all(Radius.circular(2)),
      ),
      child: Align(
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: 0.3,
          child: Container(
            height: 2,
            decoration: const BoxDecoration(
              gradient: _ctaGradient,
              borderRadius: BorderRadius.all(Radius.circular(2)),
            ),
          ),
        ),
      ),
    );
  }
}

class _DotsPainter extends CustomPainter {
  const _DotsPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0x422E7CF6);
    for (var x = 9.0; x < size.width; x += 18) {
      for (var y = 9.0; y < size.height; y += 18) {
        canvas.drawCircle(Offset(x, y), 1, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DotsPainter oldDelegate) => false;
}

// ────────────────────────────────────────────────────────────── 详情内容

class _TinyBadge extends StatelessWidget {
  const _TinyBadge({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: _mint,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: const TextStyle(
          color: _brandInk,
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          height: 1,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}

class _TargetChip extends StatelessWidget {
  const _TargetChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: _mint,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.flag_rounded, size: 14, color: _brandInk),
          const SizedBox(width: 6),
          Text(
            '今日目标 · $label',
            style: const TextStyle(
              color: _brandInk,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _DetailStats extends StatelessWidget {
  const _DetailStats({
    required this.muscle,
    required this.equipment,
    required this.difficulty,
  });

  final String muscle;
  final String equipment;
  final String difficulty;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 16),
      decoration: const BoxDecoration(
        border: Border(
          top: BorderSide(color: _line),
          bottom: BorderSide(color: _line),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: _Stat(label: '主要肌群', value: muscle),
          ),
          Expanded(
            child: _Stat(label: '所需器械', value: equipment),
          ),
          Expanded(
            child: _Stat(label: '动作难度', value: difficulty),
          ),
        ],
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            color: _hint,
            fontSize: 9.5,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: _ink,
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }
}

class _DetailTabs extends StatelessWidget {
  const _DetailTabs({required this.selected, required this.onSelected});

  final _DetailTab selected;
  final ValueChanged<_DetailTab> onSelected;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: _line)),
      ),
      child: Row(
        children: [
          _DetailTabButton(
            label: '动作要领',
            selected: selected == _DetailTab.steps,
            onTap: () => onSelected(_DetailTab.steps),
          ),
          const SizedBox(width: 24),
          _DetailTabButton(
            label: '注意事项',
            selected: selected == _DetailTab.cautions,
            onTap: () => onSelected(_DetailTab.cautions),
          ),
        ],
      ),
    );
  }
}

class _DetailTabButton extends StatelessWidget {
  const _DetailTabButton({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(6)),
      child: Stack(
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 9),
            child: Text(
              label,
              style: TextStyle(
                color: selected ? _brandInk : _hint,
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
              ),
            ),
          ),
          if (selected)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                height: 3,
                decoration: BoxDecoration(
                  gradient: _ctaGradient,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PointsPlaceholder extends StatelessWidget {
  const _PointsPlaceholder({
    required this.icon,
    required this.text,
    this.actionText,
    this.onAction,
  });

  final IconData icon;
  final String text;
  final String? actionText;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final action = onAction;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 26),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 30, color: _hint),
            const SizedBox(height: 10),
            Text(
              text,
              style: const TextStyle(
                color: _hint,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (actionText != null && action != null) ...[
              const SizedBox(height: 4),
              TextButton(
                onPressed: action,
                style: TextButton.styleFrom(
                  foregroundColor: _brandInk,
                  minimumSize: Size.zero,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  actionText!,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _StepTile extends StatelessWidget {
  const _StepTile({required this.index, required this.data});

  final int index;
  final _StepData data;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 24,
            child: Text(
              index.toString().padLeft(2, '0'),
              style: const TextStyle(
                color: _brandInk,
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                height: 1.6,
              ),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  data.title,
                  style: const TextStyle(
                    color: _ink,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  data.body,
                  style: const TextStyle(
                    color: _body,
                    fontSize: 11.5,
                    height: 1.8,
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

// ────────────────────────────────────────────────────────────── 底部操作

class _BottomAction extends StatelessWidget {
  const _BottomAction({
    required this.aiEnabled,
    required this.onPrimary,
    required this.onManual,
    required this.onAddToday,
  });

  final bool aiEnabled;
  final VoidCallback onPrimary;
  final VoidCallback onManual;
  final VoidCallback onAddToday;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.fromLTRB(
        22,
        12,
        22,
        MediaQuery.paddingOf(context).bottom + 12,
      ),
      decoration: const BoxDecoration(
        color: Color(0xF7FFFFFF),
        border: Border(top: BorderSide(color: _line)),
        boxShadow: [
          BoxShadow(
            color: Color(0x140E1726),
            blurRadius: 20,
            offset: Offset(0, -4),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _GradientButton(
            label: aiEnabled ? '开始 AI 指导' : '开始训练',
            onTap: onPrimary,
          ),
          InkWell(
            onTap: onAddToday,
            borderRadius: BorderRadius.circular(8),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.add_circle_outline_rounded, size: 16),
                  SizedBox(width: 5),
                  Text(
                    '加入今日动作',
                    style: TextStyle(
                      color: _brandInk,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),
          // if (aiEnabled)
          //   InkWell(
          //     onTap: onManual,
          //     borderRadius: BorderRadius.circular(8),
          //     child: const Padding(
          //       padding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          //       child: Text(
          //         '仅手动记录',
          //         style: TextStyle(
          //           color: _body,
          //           fontSize: 11.5,
          //           fontWeight: FontWeight.w600,
          //         ),
          //       ),
          //     ),
          //   ),
        ],
      ),
    );
  }
}

class _GradientButton extends StatelessWidget {
  const _GradientButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          height: 49,
          decoration: BoxDecoration(
            gradient: _ctaGradient,
            borderRadius: BorderRadius.circular(16),
            boxShadow: const [
              BoxShadow(
                color: Color(0x8C00C48C),
                blurRadius: 30,
                offset: Offset(0, 16),
                spreadRadius: -14,
              ),
            ],
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.2,
                ),
              ),
              const SizedBox(width: 24),
              const Icon(
                Icons.arrow_forward_rounded,
                size: 20,
                color: Colors.white,
              ),
            ],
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
const _brand = Color(0xFF00C48C);
const _brandInk = Color(0xFF00A87A);
const _blue = Color(0xFF2E7CF6);
const _mint = Color(0xFFE8F9F3);
const _sky = Color(0xFFEAF2FE);

/// 品牌青绿 → 品牌蓝，用于主按钮、选中下划线、进度条。
const _ctaGradient = LinearGradient(
  colors: [_brand, _blue],
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
);

/// 深色标题栏：与首页品牌顶栏同一套深色渐变。
const _heroGradient = LinearGradient(
  colors: [Color(0xFF0B1424), Color(0xFF132238), Color(0xFF16304A)],
  stops: [0, 0.58, 1],
  begin: Alignment(-0.2, -1),
  end: Alignment(0.2, 1),
);
