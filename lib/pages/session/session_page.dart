import '../../utils/lina_log.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_session.dart';
import '../../app/training_activity.dart';
import '../../coach/coach_context.dart';
import '../../coach/coach_link.dart';
import '../../fitness/fitness_action.dart';
import '../../voice/realtime/realtime_bridge.dart'
    show CoachAudioEnd, CoachAudioStart, CoachTranscript;
import '../../coach/coach_runtime.dart';
import '../../coach/session_flow.dart';
import '../../coach/speech_gate.dart';
import '../../coach/session_plan.dart';
import '../../coach/training_state.dart';
import '../../coach/training_state_machine.dart';
import '../../memory/memory_models.dart';
import '../../memory/memory_provider.dart';
import '../../memory/memory_service.dart';
import '../../memory/profile_loader.dart';
import '../../memory/session_summary.dart';
import '../../models/exercise.dart';
import '../../utils/media_url.dart';
import '../counter/exercise_counter_screen.dart';
import 'demo_page.dart';
import 'forced_review_page.dart';
import 'live_overlay.dart';
import 'review_summary.dart';
import 'rest_in_place.dart';
import 'rest_review_page.dart';
import 'session_theme.dart';

/// 流程页交给做组页的回调。
class SetHooks {
  const SetHooks({required this.exercise, required this.embedded});

  final Exercise exercise;
  final EmbeddedSet embedded;
}

/// AI 实时训练流程页：把演示页、做组、动作暂停页、组间复盘页串起来，
/// 并持有教练运行时（整个训练期间只建立一次连接）。
///
/// 教练的语音边界由流程阶段决定：
/// - 演示页：教练不说话、不收音（muted）。
/// - 做组：正常。
/// - 动作暂停页、组间复盘页：教练不主动开口，只听用户意图（intentOnly）。
class SessionPage extends StatefulWidget {
  const SessionPage({
    super.key,
    required this.exercises,
    required this.exerciseModels,
    this.coachName = 'Lina',
    this.startCoach = CoachRuntime.start,
    this.startWorker,
    this.nickname,
    this.setBuilder,
    this.demoVideoBuilder,
    this.clock,
    this.memory,
    this.profileLoader,
    this.connectRetryDelays = const [
      Duration(seconds: 2),
      Duration(seconds: 4),
    ],
  });

  /// 教练第一次连不上时自动再试的间隔（共 1 + 这么多次）。
  /// 后端偶尔短暂失败，一次失败就整段没教练太可惜。
  final List<Duration> connectRetryDelays;

  /// 当天要做的动作（来自计划），已带组数、次数、休息和要领。
  final List<PlannedExercise> exercises;

  /// 与 [exercises] 一一对应的动作库实体，识别要用到 code 和视频。
  final List<Exercise> exerciseModels;

  final String coachName;
  final CoachStarter startCoach;
  final Future<dynamic> Function(Map<String, dynamic>)? startWorker;
  final String? nickname;

  /// 做组时的摄像头与识别页。默认是真实的训练页；测试传入替身，
  /// 避免在没有摄像头插件的环境里创建原生视图。
  final Widget Function(BuildContext context, SetHooks hooks)? setBuilder;

  /// 演示视频的画法。默认真实播放；测试可替换，用来检查拿到的地址。
  final Widget Function(String url)? demoVideoBuilder;

  /// 记忆服务。默认取当前登录用户的；测试传入内存版。
  final MemoryService? memory;

  /// 档案加载器（昵称、目标、伤病史）。默认读后端；测试传入替身。
  final ProfileLoader? profileLoader;

  /// 休息倒计时的时钟。默认真实时钟；测试传入固定时钟。
  final Duration Function()? clock;

  @override
  State<SessionPage> createState() => _SessionPageState();
}

class _SessionPageState extends State<SessionPage> {
  late final SessionFlow _flow;
  final ValueNotifier<CoachLink> _link = ValueNotifier(CoachLink.idle);
  CoachRuntime? _coach;
  bool _coachMuted = false;

  // 做组中的实时信息。
  int _reps = 0;
  String? _liveStatus;
  bool _liveOk = true;
  CoachBubble _bubble = const CoachBubble();
  final Map<String, List<int>> _setErrors = {};
  bool _forcedThisSet = false;

  /// 强制复盘：等教练把“停下、放下重量、看手机”说完再停识别。
  /// 教练 3 秒内没开口（不可用、被取消）就直接停；开口后最多等 8 秒。
  final SpeechGate _reviewGate = SpeechGate(
    noSpeechTimeout: Duration(seconds: 3),
    maxSpeech: Duration(seconds: 8),
  );
  bool _pendingReview = false;

  /// 暂停、恢复识别的遥控。每次进入做组都换新的，避免连着旧的训练页。
  EmbeddedSetController _setController = EmbeddedSetController();

  /// 续做时的起始次数（强制复盘后“继续训练”）。新的一组为 0。
  int _resumeFrom = 0;

  // 每次进入做组都换一个 key，强制重建训练页，保证识别状态是干净的。
  int _setEpoch = 0;

  StreamSubscription<dynamic>? _coachSub;

  @override
  void initState() {
    super.initState();
    assert(widget.exercises.length == widget.exerciseModels.length);
    _flow = SessionFlow(exercises: widget.exercises, clock: widget.clock)
      ..addListener(_onFlow);
    // 训练开始：对话页和电话此时不能改今天的计划。
    TrainingActivity.inProgress.value = true;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 提前取出并缓存：中途退出时 dispose 已经没有 context，还要写摘要。
    try {
      _memorySvc ??=
          widget.memory ??
          MemoryProvider.forUser(AppSessionScope.of(context).id);
    } catch (_) {
      // 没有登录会话（预览或测试）：不记忆，训练照常。
    }
  }

  @override
  void dispose() {
    TrainingActivity.inProgress.value = false;
    // 中途退出也记下这次练了什么。不等异步完成，写失败也无所谓。
    if (_doneSets.isNotEmpty && !_summarySaved) {
      unawaited(_saveSessionSummary(finishedAll: _finishedNormally));
    }
    _flow.removeListener(_onFlow);
    _flow.dispose();
    _reviewGate.cancel();
    _retryTimer?.cancel();
    _countdownTimer?.cancel();
    if (!(_retryDone?.isCompleted ?? true)) _retryDone!.complete();
    _wrapTimer?.cancel();
    _wrapSub?.cancel();
    _coachSub?.cancel();
    _coach?.stopTimers();
    unawaited(_coach?.dispose() ?? Future<void>.value());
    _link.dispose();
    super.dispose();
  }

  Exercise get _model => widget.exerciseModels[_flow.exerciseIndex];

  void _onFlow() {
    if (_flow.stage == SessionStage.done) {
      unawaited(_saveSessionSummary(finishedAll: _finishedNormally));
    }
    _applyVoiceBoundary();
    _maybeRemindRestEnding();
    if (mounted) setState(() {});
  }

  /// 休息还剩 10 秒：教练提醒一句准备下一组。每次休息一次；
  /// 用户加了休息时间、剩余又超过 10 秒，就重新等。休息本身不足 10 秒不提醒。
  static const restReminderAt = Duration(seconds: 10);
  bool _restReminded = false;

  void _maybeRemindRestEnding() {
    if (_flow.stage != SessionStage.rest) {
      _restReminded = false;
      return;
    }
    final left = _flow.restRemaining;
    if (left > restReminderAt) {
      _restReminded = false;
      return;
    }
    if (_restReminded || left <= Duration.zero) return;
    if (_flow.restTotal <= restReminderAt) return;
    _restReminded = true;
    final next = _flow.isLastSetOfExercise
        ? '下一个动作'
        : '第${_flow.setIndex + 1}组';
    _coach?.session.restEnding(secondsLeft: left.inSeconds, next: next);
  }

  /// 流程阶段决定教练的收音和说话边界。
  /// 状态机转移；被拒绝时记日志，方便查两个状态机对不上的情况。
  void _go(TrainingStateMachine m, TrainingState to) {
    final from = m.state;
    if (from == to) return;
    if (!m.tryGo(to)) {
      linaLog('session', '状态机拒绝转移：$from -> $to（流程阶段 ${_flow.stage.name}）');
    }
  }

  void _applyVoiceBoundary() {
    final c = _coach;
    if (c == null) return;
    final m = c.machine;
    switch (_flow.stage) {
      case SessionStage.demo:
        // 演示页静音：状态回到 noSession，监听模式 muted。
        _go(m, TrainingState.noSession);
      case SessionStage.inSet:
        // 由训练页启动一组。上一组结束后状态机停在 review，进入下一组要回到 ready，
        // 否则“看到你了”“开始”的回复都被当成休息中而不开口（第二组教练不说话）。
        if (m.state == TrainingState.review) _go(m, TrainingState.ready);
      case SessionStage.forcedReview:
      case SessionStage.rest:
        // 复盘类页面：不主动开口，只听意图。
        // 状态机要求 setEnd 之后才能进 review；教练还没收尾时先补上这一步。
        if (m.state == TrainingState.inSet) _go(m, TrainingState.setEnd);
        if (m.state == TrainingState.opening) _go(m, TrainingState.ready);
        if (m.state == TrainingState.ready) {
          _go(m, TrainingState.countdown);
          _go(m, TrainingState.inSet);
          _go(m, TrainingState.setEnd);
        }
        c.session.enterReview();
      case SessionStage.done:
        TrainingActivity.inProgress.value = false;
        _go(m, TrainingState.closing);
        _startFarewell();
    }
  }

  // ── 道别：整个训练结束时教练说一句再走 ─────────────────

  Future<void>? _farewell;
  bool _farewellPending = false;
  bool _finishedEarlyByRequest = false;

  /// 只发一次。教练不可用或静音时什么也不做（行为和以前一样）。
  void _startFarewell() {
    if (_farewell != null) return;
    final c = _coach;
    if (c == null || _link.value != CoachLink.ready || _coachMuted) return;
    final exercises = _doneSets.map((d) => d.exerciseIndex).toSet().length;
    final reps = _doneSets.fold<int>(0, (a, d) => a + d.result.reps);
    _farewellPending = true;
    _farewell = c.session
        .sayFarewell(
          exercises: exercises,
          sets: _doneSets.length,
          reps: reps,
          early: _finishedEarlyByRequest || !_finishedNormally,
        )
        .catchError((Object _) {})
        .whenComplete(() {
          _farewellPending = false;
          if (mounted) setState(() {});
        });
  }

  // ── 做组：由嵌入的训练页回调 ───────────────────────────

  void _onCount(int reps) {
    if (!mounted) return;
    setState(() => _reps = reps);
  }

  void _onStatus(String text, bool ok) {
    if (!mounted) return;
    if (_liveStatus == text && _liveOk == ok) return;
    setState(() {
      _liveStatus = text;
      _liveOk = ok;
    });
  }

  /// 训练页报告一组停止。reason 是训练页的原因，如 user_stop、target_lost。
  /// 做不到这么多次的，不算一组：不复盘、不休息，回到这一组开始前重新来。
  /// 真机：开始没几秒就结束，三组全进了复盘，一次都没做成。
  static const minRepsForSet = 2;

  void _onSetStopped(String reason, int reps) {
    if (!mounted || _flow.stage != SessionStage.inSet) return;
    linaLog('session', '这一组停了：原因 $reason，$reps 次');
    // 做够了次数、或他自己说做不动了 / 点了结束，都按他的意思算一组；
    // 其他原因（出错、相机、刚开始就断）且没做几次的，当作没开始。
    // review：教练判断要复盘（start_review）。不能因为次数少就把它吞掉。
    // 识别进程卡死：这一组的次数不可信，不能当成正常一组记下，也不让教练夸。
    // 一律作废，留在这一组重新开始，并明确告诉用户。
    if (reason == 'worker_timeout') {
      linaLog('session', '识别进程无响应，这一组作废（已数 $reps 次），重新来');
      _pendingReview = false;
      _reviewGate.cancel();
      _restartThisSet(reps);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          key: ValueKey('worker-timeout-notice'),
          content: Text('识别进程无响应，这一组没有记录，请重新开始这一组'),
        ),
      );
      return;
    }
    final byUser =
        reason == 'user_stop' || reason == 'coach_end' || reason == 'review';
    if (reps < minRepsForSet && !byUser) {
      linaLog('session', '这一组只做了 $reps 次就停了（$reason），不算，重新来');
      _restartThisSet(reps);
      return;
    }
    if (_pendingReview) {
      _pendingReview = false;
      _reviewGate.cancel();
      _flow.forceReview(atRep: reps);
      return;
    }
    _finishSet(reps, stoppedEarly: reason != 'target_reached');
  }

  /// 一组结束：先让教练说完收尾话再进复盘页（方案：播完再跳页）。
  /// 教练不可用、没开口或太久没说完时，超时也要进，不能让用户卡在这一页。
  void _finishSet(int reps, {required bool stoppedEarly}) {
    if (_finishing) return;
    final c = _coach;
    if (c == null || _link.value != CoachLink.ready) {
      _commitSet(reps, stoppedEarly: stoppedEarly);
      return;
    }
    _finishing = true;
    // 做得好的话收尾话是夸一句让他放松，不是“去看复盘”。
    c.onSetStopped(
      reps: reps,
      // 整个训练的最后一组一律进复盘页（SessionFlow 里也是这样定的），
      // 不能告诉教练“留在训练画面”。
      clean:
          isCleanSet(_buildResult(reps, stoppedEarly: stoppedEarly)) &&
          !_flow.isLastOfAll,
    );
    void go() {
      if (!_finishing) return;
      _finishing = false;
      _wrapTimer?.cancel();
      _wrapSub?.cancel();
      if (mounted) _commitSet(reps, stoppedEarly: stoppedEarly);
    }

    _wrapSub = c.bridge.events.listen((e) {
      if (e is CoachAudioEnd) go();
    });
    // 兜底：收尾话最多等这么久。
    _wrapTimer = Timer(_wrapUpTimeout, go);
  }

  bool _finishing = false;
  Timer? _wrapTimer;
  StreamSubscription<dynamic>? _wrapSub;
  static const _wrapUpTimeout = Duration(seconds: 5);

  SetResult _buildResult(int reps, {required bool stoppedEarly}) {
    final model = widget.exercises[_flow.exerciseIndex];
    return SetResult(
      setIndex: _flow.setIndex,
      reps: reps,
      targetReps: model.reps,
      weightKg: _coach?.session.orchestrator.weightKg,
      errors: {for (final e in _setErrors.entries) e.key: List.of(e.value)},
      stoppedEarly: stoppedEarly && reps < model.reps,
      forcedReview: _forcedThisSet,
    );
  }

  void _commitSet(int reps, {required bool stoppedEarly}) {
    final model = widget.exercises[_flow.exerciseIndex];
    final result = _buildResult(reps, stoppedEarly: stoppedEarly);
    _doneSets.add((exerciseIndex: _flow.exerciseIndex, result: result));
    unawaited(_recordHistory(model, result));
    // 做得很好：不跳复盘页，留在训练画面休息；问题多才进复盘页。
    final praise = _bubble; // 收尾夸的那句，休息画面上还要显示
    _flow.finishSet(result, restInPlace: isCleanSet(result));
    _resetSetState();
    if (_flow.restInPlace) _bubble = praise;
  }

  /// 本次训练已完成的组，用来生成摘要。
  final List<({int exerciseIndex, SetResult result})> _doneSets = [];
  bool _summarySaved = false;

  /// 记一组历史。记忆关闭或写入失败都不影响训练。
  Future<void> _recordHistory(PlannedExercise ex, SetResult r) async {
    if (r.reps <= 0) return;
    try {
      final s = ReviewSummary.from(r);
      await _mem.recordSet(
        SetHistory(
          date: DateTime.now(),
          exerciseCode: ex.code,
          exerciseName: ex.name,
          setIndex: r.setIndex,
          reps: r.reps,
          targetReps: r.targetReps,
          weightKg: r.weightKg,
          mainError: s.mainError,
          errorCount: r.repsWithErrors,
          stoppedEarly: r.stoppedEarly,
          // 全部问题都记，成长档案靠它看出哪个改好了。
          errors: {for (final e in r.errors.entries) e.key: e.value.length},
          disputed: [
            for (final e in r.errors.keys)
              if (_coach?.session.orchestrator.stats.isDisputed(e) ?? false) e,
          ],
        ),
      );
    } catch (_) {}
  }

  /// 训练结束：写一句话摘要，并标记首次引导已完成。只写一次。
  ///
  /// [finishedAll] 必须在调用时同步算好传入：中途退出时流程对象马上会被销毁，
  /// 不能在异步里再去读它。
  Future<void> _saveSessionSummary({required bool finishedAll}) async {
    if (_summarySaved) return;
    _summarySaved = true;
    try {
      final text = SessionSummaryBuilder.build(
        plan: widget.exercises,
        sets: List.of(_doneSets),
        finishedAll: finishedAll,
      );
      if (text != null) {
        await _mem.addSummary(text, MemorySource.training);
      }
      if (_doneSets.isNotEmpty) await _mem.markFirstTimeDone();
    } catch (_) {}
  }

  /// 是否走完了全部动作（不是中途提前结束）。
  bool get _finishedNormally =>
      _doneSets.length >= widget.exercises.fold<int>(0, (a, e) => a + e.sets);

  void _resetSetState() {
    _seenAnnounced = false;
    _setStarted = false;
    _countdownTimer?.cancel();
    _countdownTimer = null;
    _countdown = null;
    _reviewGate.cancel();
    _pendingReview = false;
    _paused = false;
    _setController = EmbeddedSetController();
    _resumeFrom = 0;
    _reps = 0;
    _setErrors.clear();
    _forcedThisSet = false;
    _bubble = const CoachBubble();
  }

  @override
  Widget build(BuildContext context) {
    // 没练完时，系统返回键/手势和关闭按钮走同一个退出确认；练完直接放行。
    return PopScope(
      canPop: _flow.stage == SessionStage.done && !_farewellPending,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmExit();
      },
      child: _stageView(),
    );
  }

  Widget _stageView() {
    switch (_flow.stage) {
      case SessionStage.demo:
        return _demo();
      case SessionStage.inSet:
        return _inSet();
      case SessionStage.forcedReview:
        return _forced();
      case SessionStage.rest:
        return _flow.restInPlace ? _restInPlace() : _rest();
      case SessionStage.done:
        return _done();
    }
  }

  Widget _demo() {
    final ex = _flow.exercise;
    return DemoPage(
      exercise: ex,
      exerciseIndex: _flow.exerciseIndex,
      exerciseCount: widget.exercises.length,
      coachName: widget.coachName,
      // 后端给的是相对路径（profile/upload/...），要拼上域名才能播。
      videoUrl: resolveMediaUrl(_model.videoUrl),
      videoBuilder: widget.demoVideoBuilder,
      onReady: _onDemoReady,
      onClose: _confirmExit,
    );
  }

  /// 演示页点“看完了，摆放手机”。第一次时建立教练会话并开场；
  /// 之后换动作只说“这组是××”。教练起不来时训练照常，只是没有语音。
  Future<void> _onDemoReady() async {
    _flow.startFromDemo();
    await _ensureCoach();
  }

  Future<void>? _ensuring;

  /// 同一时刻只跑一次：重新连接按钮和演示页“看完了”同时触发时共用同一个 Future，
  /// 不会建出两个教练运行时。
  Future<void> _ensureCoach() =>
      _ensuring ??= _ensureCoachImpl().whenComplete(() => _ensuring = null);

  Future<void> _ensureCoachImpl() async {
    final existing = _coach;
    if (existing != null) {
      // 同一个教练连着带下一个动作：先换成这个动作的识别配置。
      final action = await _actionFor(_model);
      if (!mounted) return;
      if (action != null && existing.switchAction(action)) {
        // 上一个动作不支持教练时亮过警告，这个动作换成功了就恢复在线。
        if (_exerciseUnsupported) {
          _exerciseUnsupported = false;
          _link.value = CoachLink.ready;
          if (mounted) setState(() {});
        }
        _announceExercise();
        return;
      }
      linaLog('session', '动作 ${_model.code} 认不出动作节奏，这个动作没有教练');
      // 没有开场也没有换提示词，Lina 对这个动作保持安静；
      // 把状态亮出来，并且不让“重新连接”假装能修好它。
      _exerciseUnsupported = true;
      // 适配器还是上一个动作的，用它数这个动作会用错相位名：先暂停感知。
      existing.suspendPerception();
      _link.value = CoachLink.unavailable;
      if (mounted) setState(() {});
      return;
    }
    // 上一个动作没连上教练，不代表这个也不行：每个动作都再试一次。
    // 之前一次不可用就整段放弃，连续做多个动作时后面的动作都没有教练。
    final model = _model;
    final actionId = await _actionFor(model);
    if (actionId == null || !mounted) {
      linaLog('session', '不启用教练：动作 ${model.code} 找不到识别配置');
      _link.value = CoachLink.unavailable;
      _exerciseUnsupported = true;
      if (mounted) setState(() {});
      return;
    }
    _exerciseUnsupported = false;
    final ctx = await _buildContext();
    if (!mounted) return;
    CoachRuntime? runtime;
    for (var attempt = 0; ; attempt++) {
      runtime = await widget.startCoach(
        action: actionId,
        link: _link,
        prompt: ctx.prompt,
        facts: ctx.facts,
      );
      if (!mounted) {
        await runtime?.dispose();
        return;
      }
      if (runtime != null || attempt >= widget.connectRetryDelays.length) break;
      linaLog('session', '教练没连上，${attempt + 1} 次失败，稍后自动再试');
      await _retryWait(widget.connectRetryDelays[attempt]);
      if (!mounted) return;
    }
    _coach = runtime;
    runtime?.session.orchestrator.growth = ctx.exerciseGrowth;
    _attachCoach(runtime);
    setState(() {});
  }

  /// 教练运行时需要的动作配置（相位标签）。取不到就不启用教练。
  Future<Map<String, dynamic>?> _actionFor(Exercise model) async {
    try {
      final id = await FitnessAction.idForExerciseCode(model.code);
      if (id == null) {
        linaLog('session', '动作编码 ${model.code} 没有对应的识别动作');
        return null;
      }
      return (await FitnessAction.load(id)).action;
    } catch (e) {
      linaLog('session', '读取动作配置失败 ${model.code}：$e');
      return null;
    }
  }

  MemoryService? _memorySvc;

  /// 没有登录会话时用 id 为空的服务：读到空、写入被忽略，不会抛异常。
  MemoryService get _mem => _memorySvc ??= MemoryProvider.forUser('');

  CoachContextLoader? _ctxLoader;

  /// 读档案和记忆，合成提示词输入和开场事实。任何一步失败都退回空，训练照常。
  /// 读取逻辑和识别页单独使用时共用 [CoachContextLoader]，Lina 在哪个入口都认识他。
  Future<CoachContext> _buildContext() {
    final loader = _ctxLoader ??= CoachContextLoader(
      memory: _mem,
      profileLoader: widget.profileLoader,
      fallbackNickname: widget.nickname,
    );
    final ex = _flow.exercise;
    return loader.load(
      exerciseName: ex.name,
      exerciseCode: ex.code,
      todayPlan: widget.exercises.map((e) => e.name).join('、'),
      firstExerciseOfDay: _flow.exerciseIndex == 0,
      targetReps: ex.reps,
      totalSets: ex.sets,
    );
  }

  /// 用最新的档案和记忆重建重连提示词输入。失败就保留旧的。
  Future<void> _refreshCoachPrompt() async {
    try {
      final ctx = await _buildContext();
      if (!mounted) return;
      _coach?.prompt = ctx.prompt;
    } catch (_) {}
  }

  /// 换到后面的动作：让教练只说“这组是××”。
  Future<void> _announceExercise() async {
    final c = _coach;
    if (c == null) return;
    final ctx = await _buildContext();
    if (!mounted) return;
    c.session.orchestrator.growth = ctx.exerciseGrowth;
    c.prompt = ctx.prompt; // 换了动作，重连提示词跟着换
    c.session.begin(
      exerciseName: ctx.facts.exerciseName,
      firstExerciseOfDay: ctx.facts.firstExerciseOfDay,
      targetReps: ctx.facts.targetReps,
      totalSets: ctx.facts.totalSets,
      nickname: ctx.facts.nickname,
      partOfDay: ctx.facts.partOfDay,
      todayBodyPart: ctx.facts.todayBodyPart,
      lastTimeNote: ctx.facts.lastTimeNote,
      bodyStatusNote: ctx.facts.bodyStatusNote,
      firstTimeUser: ctx.facts.firstTimeUser,
    );
  }

  /// 把教练的回调接到流程：工具、转写、动作错误。
  void _attachCoach(CoachRuntime? c) {
    if (c == null) return;
    final session = c.session;
    // 开口之前就按了静音的，连上以后也要生效。
    c.setCoachMuted(_coachMuted);
    // 训练页真正开始一组时（他说准备好 / 点开始之后），按钮变回暂停。
    c.machine.addListener((from, to) {
      if (to == TrainingState.inSet && !_setStarted && mounted) {
        setState(() => _setStarted = true);
      }
    });
    session.onStartSetRequested = () {
      // 他说“准备好了 / 开始 / 继续”：
      // 复盘页 → 下一组；暂停页 → 接着做；训练页还没开始 → 开始这一组。
      if (_flow.stage == SessionStage.rest) {
        _goNext();
      } else if (_flow.stage == SessionStage.forcedReview) {
        _continueAfterForced();
      } else if (_flow.stage == SessionStage.inSet) {
        if (_paused) {
          _togglePause();
        } else {
          _startNow();
        }
      }
    };
    // 教练判断要强制复盘：本次动作结束后停下识别，进动作暂停页。
    // 不立刻跳页，让教练先把“停下、放下重量、看手机”说完。
    session.onReviewRequested = () {
      _pendingReview = true;
      _forcedThisSet = true;
      _reviewGate.arm(() {
        if (mounted && _pendingReview && _flow.stage == SessionStage.inSet) {
          // 教练说完了：停止识别，由训练页回报停止原因 review。
          _setController.stop('review');
        }
      });
    };
    session.onMemoryRequested = (kind, text) async {
      // 没有登录用户时服务不会保存任何内容，如实告诉教练没存上。
      if (_mem.userId.isEmpty) return false;
      try {
        if (kind == 'preference') {
          await _mem.addPreference(text, source: MemorySource.training);
        } else {
          await _mem.addBodyStatus(text, source: MemorySource.training);
        }
        // 新存的记忆要进重连提示词。
        unawaited(_refreshCoachPrompt());
        return true;
      } catch (_) {
        return false;
      }
    };
    session.onExerciseHistoryRequested = _mem.exerciseHistory;
    session.onRestExtended = _flow.setRestSeconds;
    session.onRestExtraRequested = _flow.extendRestBy;
    // 训练页的识别被系统停了（比如切到后台）：状态机看不到，问页面。
    session.isRecognitionPaused = () => _setController.isPaused;
    // 他说数错了，以他说的为准：屏幕、记录、教练的报数三处一起改。
    // 先改屏幕：训练页已经在停止中就改不了，教练这边也不能动。
    session.onRepCountCorrected = (n) {
      if (!mounted || !_setController.setCount(n)) return false;
      c.correctRepCount(n);
      _trimSetErrors(n);
      return true;
    };
    // 教练要结束这一组：让训练页停下，之后走“一组结束”，页面决定去哪、教练收尾。
    session.onEndSetRequested = () {
      if (mounted) _setController.stop('coach_end');
    };
    // 暂停和继续要真的停掉 / 恢复识别，不然语音说了暂停计数还在涨。
    // 只在做组中有效；休息页、复盘页没有可暂停的识别，不假装做了。
    session.onPauseRequested = () {
      if (!mounted || _flow.stage != SessionStage.inSet || !_setStarted) {
        return false;
      }
      if (!_paused) _togglePause();
      return true;
    };
    session.onResumeRequested = () {
      if (!mounted || _flow.stage != SessionStage.inSet) return false;
      if (_paused) {
        _togglePause();
      } else {
        // 被系统停了识别（页面没有按过暂停）：直接恢复。
        _setController.resume();
        c.session.resume();
      }
      return true;
    };
    session.onFinishRequested = (early) {
      if (!mounted) return;
      if (_flow.stage == SessionStage.inSet) {
        // 做到一半的这一组也算：记进成绩和历史，再停掉摄像头、结束。
        _setController.stop('finish');
        if (_reps >= minRepsForSet) _commitSet(_reps, stoppedEarly: true);
      }
      _finishedEarlyByRequest = true;
      _flow.finishEarly();
    };
    session.onErrorRecorded = (type, rep) {
      final reps = _setErrors.putIfAbsent(type, () => []);
      if (!reps.contains(rep)) reps.add(rep);
      if (mounted) setState(() {});
    };
    _coachSub = c.bridge.events.listen((e) {
      if (e is CoachTranscript && mounted) {
        setState(() => _bubble = CoachBubble(line: e.text));
      } else if (e is CoachAudioStart) {
        _reviewGate.onSpeechStart();
      } else if (e is CoachAudioEnd) {
        _reviewGate.onSpeechEnd();
      }
    });
  }

  /// 他说数错了、实际只做了 [n] 次：第 n 次以后的错误不属于这一组。
  void _trimSetErrors(int n) {
    for (final reps in _setErrors.values) {
      reps.removeWhere((r) => r > n);
    }
    _setErrors.removeWhere((_, reps) => reps.isEmpty);
    if (mounted) setState(() {});
  }

  /// 做组：嵌入的训练页负责摄像头、识别、计数；覆盖层负责信息和按钮。
  Widget _inSet() {
    final ex = _flow.exercise;
    return Scaffold(
      backgroundColor: SessionColors.darkStage,
      body: Stack(
        fit: StackFit.expand,
        children: [
          KeyedSubtree(
            key: ValueKey(
              'set-${_flow.exerciseIndex}-${_flow.setIndex}-$_setEpoch',
            ),
            child: _setView(ex),
          ),
          if (_countdown != null)
            Positioned.fill(
              child: IgnorePointer(
                child: Center(
                  child: Text(
                    '$_countdown',
                    key: const ValueKey('countdown'),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 140,
                      fontWeight: FontWeight.w900,
                      shadows: [Shadow(blurRadius: 24, color: Colors.black54)],
                    ),
                  ),
                ),
              ),
            ),
          LiveOverlay(
            exerciseName: ex.name,
            reps: _reps,
            targetReps: ex.reps,
            setIndex: _flow.setIndex,
            totalSets: ex.sets,
            link: _link.value,
            exerciseUnsupported: _exerciseUnsupported,
            bubble: _bubble,
            status: _liveStatus,
            statusOk: _liveOk,
            paused: _paused,
            muted: _coachMuted,
            consecutiveErrors: _consecutiveErrors(),
            onPause: _togglePause,
            onToggleMute: _toggleMute,
            onClose: _confirmExit,
            onEndSet: _endSetByUser,
            onStart: _setStarted ? null : _startNow,
            onReconnect: _exerciseUnsupported ? null : _reconnectCoach,
          ),
        ],
      ),
    );
  }

  Widget _setView(PlannedExercise ex) {
    final embedded = EmbeddedSet(
      runtime: () => _coach,
      targetReps: ex.reps,
      startFromRep: _resumeFrom,
      controller: _setController,
      onCount: _onCount,
      onSetStopped: _onSetStopped,
      onStatus: _onStatus,
      onSeen: _onSeen,
      onStarted: _onCounterStarted,
      onAway: _onAway,
      onAwayTooLong: _onAwayTooLong,
    );
    final builder = widget.setBuilder;
    if (builder != null) {
      return Builder(
        builder: (context) =>
            builder(context, SetHooks(exercise: _model, embedded: embedded)),
      );
    }
    return ExerciseCounterScreen(
      exercise: _model,
      startCoach: widget.startCoach,
      embedded: embedded,
    );
  }

  Timer? _retryTimer;
  Completer<void>? _retryDone;

  /// 等一会儿再试。页面销毁时取消，不留下没触发的定时器。
  Future<void> _retryWait(Duration d) {
    final done = _retryDone = Completer<void>();
    _retryTimer = Timer(d, () {
      if (!done.isCompleted) done.complete();
    });
    return done.future;
  }

  bool _reconnecting = false;

  /// 当前动作教练认不出（没有识别配置或切换失败）：重连也修不好，
  /// 只提示“Lina 不讲解这个动作”，下一个动作换成功后清掉。
  bool _exerciseUnsupported = false;

  /// 用户点“重新连接”：没有教练就重新建立；有教练但自动重连用完了，就再试一轮。
  /// 重连后教练从当前进度接着说，不重新开场。
  Future<void> _reconnectCoach() async {
    if (_reconnecting || _exerciseUnsupported) return;
    _reconnecting = true;
    try {
      final c = _coach;
      if (c != null) {
        linaLog('session', '用户点重新连接（教练还在，重连）');
        await c.reconnectNow();
      } else {
        linaLog('session', '用户点重新连接（重新建立教练）');
        _link.value = CoachLink.connecting;
        await _ensureCoach();
      }
    } finally {
      _reconnecting = false;
    }
  }

  void _onCounterStarted() {
    // 教练观察里的组号：之前一直是第 1 组。
    _coach?.session.orchestrator.setIndex = _flow.setIndex;
    if (!mounted || _setStarted) return;
    setState(() => _setStarted = true);
  }

  bool _seenAnnounced = false;

  /// 镜头里看到他了：教练说一句，等他准备好。每组只说一次。
  void _onSeen() {
    if (_seenAnnounced || _setStarted) return;
    _seenAnnounced = true;
    _coach?.session.personSeen();
  }

  /// 这一组真的开始数了（识别器已经在跑）。点按钮、教练调用开始都不改它，
  /// 只有训练页确认开始才算：之前点一下就当成开始，识别器没认出人时按钮消失、什么都没发生。
  bool _setStarted = false;

  /// 倒数 3、2、1：屏幕中间的大数字。null 表示没在倒数。
  int? _countdown;
  Timer? _countdownTimer;

  /// 他说准备好了，或点了开始：屏幕倒数 3、2、1，然后让训练页开始数。
  void _startNow() {
    if (_setStarted || _countdown != null) return;
    linaLog('session', '他准备好了，倒数后开始这一组');
    setState(() => _countdown = 3);
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      final left = (_countdown ?? 0) - 1;
      if (left <= 0) {
        t.cancel();
        _countdownTimer = null;
        if (mounted) setState(() => _countdown = null);
        _setController.go();
      } else if (mounted) {
        setState(() => _countdown = left);
      }
    });
  }

  /// 他离开画面 / 回来了。这一组不结束，只告诉教练，让她像真人一样招呼他。
  void _onAway(bool away) {
    _coach?.session.personAway(away);
  }

  /// 离开超过 15 秒：暂停这一组（不是结束，不进复盘）。回来说“继续”接着做。
  void _onAwayTooLong() {
    if (!mounted || _paused) return;
    linaLog('session', '离开画面太久，暂停这一组');
    _togglePause();
  }

  bool _paused = false;

  /// 暂停：真正停掉识别（不再喂帧，次数冻结），同时让教练安静。
  /// 恢复：从下一次动作重新对齐，暂停前没做完的那一次不算。
  void _togglePause() {
    final c = _coach;
    setState(() => _paused = !_paused);
    if (_paused) {
      _setController.pause();
      c?.session.pause();
    } else {
      _setController.resume();
      c?.session.resume();
    }
  }

  void _toggleMute() {
    setState(() => _coachMuted = !_coachMuted);
    // 静音只影响教练的声音，计数和纠错继续。
    _coach?.setCoachMuted(_coachMuted);
  }

  void _endSetByUser() {
    _onSetStopped('user_stop', _reps);
  }

  /// 当前连续同类错误的次数，只用来显示。强制复盘由教练判断，不是数到几次就触发。
  /// 只算“现在还连着”的那一段：最近一次错误离现在超过一次动作，就说明他改过来了，
  /// 不再显示。错误是下一次顶点才报的，所以差一次以内还算连着。
  int _consecutiveErrors() {
    var best = 0;
    for (final reps in _setErrors.values) {
      if (reps.isEmpty) continue;
      final sorted = List<int>.of(reps)..sort();
      if (_reps - sorted.last > 1) continue;
      var run = 1;
      for (var i = sorted.length - 1; i > 0; i--) {
        if (sorted[i] != sorted[i - 1] + 1) break;
        run++;
      }
      if (run > best) best = run;
    }
    return best;
  }

  /// 动作暂停页：错误取本组出现最多的那个。
  Widget _forced() {
    final ex = _flow.exercise;
    String? error;
    var errorReps = const <int>[];
    for (final e in _setErrors.entries) {
      if (e.value.length > errorReps.length) {
        error = e.key;
        errorReps = List.of(e.value)..sort();
      }
    }
    return ForcedReviewPage(
      exerciseName: ex.name,
      setIndex: _flow.setIndex,
      doneReps: _flow.resumeFromRep,
      targetReps: ex.reps,
      error: error,
      errorReps: errorReps,
      coachLine: _lastCoachLine,
      onBack: () => _flow.resumeAfterForcedReview(),
      onContinue: _continueAfterForced,
      onRestart: _restartAfterForced,
    );
  }

  void _continueAfterForced() {
    // 从暂停的次数接着做：识别器重建后从 0 数起，显示和教练的次数加上这个起点。
    _resumeFrom = _flow.resumeFromRep;
    _reps = _resumeFrom;
    _paused = false;
    _setController = EmbeddedSetController();
    _setEpoch++;
    _flow.resumeAfterForcedReview();
  }

  /// 这一组没做成：留在这一组，重新开始。计数器重建，教练说一句“咱们重新来”。
  void _restartThisSet(int reps) {
    _resetSetState();
    _paused = false;
    _setController = EmbeddedSetController();
    _setEpoch++;
    _coach?.session.redoSet(reps: reps);
    setState(() {});
  }

  void _restartAfterForced() {
    _resetSetState();
    _setEpoch++;
    _flow.restartSet();
  }

  /// 组间复盘页。休息倒计时到点只更新屏幕，教练不说话。
  Widget _rest() {
    return RestReviewPage(
      flow: _flow,
      onNext: _goNext,
      onBack: null,
      onClose: _confirmExit,
    );
  }

  /// 这一组做得很好：留在训练画面休息，只显示倒计时和这一组的成绩。
  /// 教练保持安静，剩 10 秒提醒一句。
  Widget _restInPlace() {
    final r = _flow.lastResult;
    return RestInPlace(
      flow: _flow,
      // 只写成绩。好不好由教练在旁边的那句话里说，这里不写评语。
      summary: r == null ? '' : '${r.reps} / ${r.targetReps}',
      coachBubble: _bubble,
      onNext: _goNext,
      onClose: _confirmExit,
    );
  }

  void _goNext() {
    _resetSetState();
    _setEpoch++;
    _flow.next();
  }

  Widget _done() {
    final results = _flow.results;
    final total = results.fold<int>(0, (a, r) => a + r.reps);
    return Scaffold(
      backgroundColor: SessionColors.page,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 32),
              const CoachOrb(size: 64),
              const SizedBox(height: 20),
              const Text(
                '今天的训练完成了',
                key: ValueKey('done-title'),
                style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w900,
                  color: SessionColors.ink,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '共 ${results.length} 组，累计 $total 次',
                key: const ValueKey('done-summary'),
                style: const TextStyle(
                  fontSize: 15,
                  color: SessionColors.inkSoft,
                ),
              ),
              const Spacer(),
              LimeButton(title: '完成', onPressed: _confirmExit),
            ],
          ),
        ),
      ),
    );
  }

  String? get _lastCoachLine => _bubble.line.isEmpty ? null : _bubble.line;

  /// 等道别说完，最多 [_farewellMaxWait]。没有在道别时立刻返回。
  Future<void> _awaitFarewell() async {
    final f = _farewell;
    if (f == null || !_farewellPending) return;
    await f.timeout(_farewellMaxWait, onTimeout: () {});
  }

  static const _farewellMaxWait = Duration(seconds: 8);

  bool _exitDialogOpen = false;
  bool _leaving = false;

  /// 退出前确认：没练完直接退会丢掉后面的训练。练完（done）不问。
  /// 连点两次不会叠出两个对话框。
  Future<void> _confirmExit() async {
    if (!mounted) return;
    if (_flow.stage == SessionStage.done) {
      // 她还在道别：等说完（sayFarewell 自带超时）再走，不打断。
      if (_leaving) return;
      _leaving = true;
      await _awaitFarewell();
      if (!mounted) return;
      Navigator.of(context).pop();
      return;
    }
    if (_exitDialogOpen) return;
    _exitDialogOpen = true;
    bool? leave;
    try {
      leave = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('要退出今天的训练吗？'),
          content: const Text('退出后，今天剩下的动作不会继续。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('继续训练'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('退出'),
            ),
          ],
        ),
      );
    } finally {
      _exitDialogOpen = false;
    }
    if (leave == true && mounted) {
      // 对话框开着的时候训练可能刚好练完、Lina 正在道别：等她说完再走（最多 8 秒）。
      // 训练中途退出时没有道别在播，这里不会多等。
      if (_flow.stage == SessionStage.done) {
        await _awaitFarewell();
        if (!mounted) return;
      }
      // PopScope 在未练完时拦截 maybePop，这里直接 pop，dispose 照旧。
      Navigator.of(context).pop();
    }
  }
}
