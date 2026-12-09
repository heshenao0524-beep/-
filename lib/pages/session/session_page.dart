import '../../utils/lina_log.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_session.dart';
import '../../app/training_activity.dart';
import '../../coach/coach_context.dart';
import '../../coach/coach_link.dart';
import '../../fitness/fitness_action.dart';
import '../../voice/live/live_bridge.dart'
    show
        CoachAudioEnd,
        CoachCountdownProgress,
        CoachAudioStart,
        CoachReplyComplete,
        CoachTranscript,
        UserTranscript;
import '../../coach/coach_runtime.dart';
import '../../coach/countdown_cues.dart';
import '../../coach/session_flow.dart';
import '../../coach/session_sync.dart';
import '../../coach/training_journal.dart';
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
import '../../video/session_recorder.dart';
import '../../video/training_video_store.dart';
import '../counter/exercise_counter_screen.dart';
import 'camera_guide_page.dart';
import 'demo_page.dart';
import 'forced_pause_page.dart';
import 'live_overlay.dart';
import 'review_summary.dart';
import 'rest_in_place.dart';
import 'rest_review_page.dart';
import 'plan_video_review_page.dart';
import 'session_theme.dart';
import '../../coach/coach_identity.dart';

/// 流程页交给做组页的回调。
class SetHooks {
  const SetHooks({required this.exercise, required this.embedded});

  final Exercise exercise;
  final EmbeddedSet embedded;
}

/// AI 实时训练流程页：按 8 状态单轨渲染（演示 → 机位 → 准备好了吗 → 倒计时 →
/// 实时指导 → 休息 / 强制暂停 → 结束），并持有教练运行时（整场只建一次连接）。
///
/// 状态的唯一来源是 [_machine]，页面与 [SessionFlow]、教练运行时共用同一个实例。
/// 教练的收音和开口边界由状态机转移自动设定（见 CoachSession），页面不再手动切换。
class SessionPage extends StatefulWidget {
  const SessionPage({
    super.key,
    required this.exercises,
    required this.exerciseModels,
    this.coachName = coachDisplayName,
    this.startCoach = CoachRuntime.start,
    this.startWorker,
    this.nickname,
    this.setBuilder,
    this.demoVideoBuilder,
    this.clock,
    this.memory,
    this.profileLoader,
    this.videoRecorder,
    this.videoPlanTitle,
    this.videoArchiveId,
    this.restored,
    this.connectRetryDelays = const [
      Duration(seconds: 2),
      Duration(seconds: 4),
    ],
  });

  /// 教练第一次连不上时自动再试的间隔（共 1 + 这么多次）。
  final List<Duration> connectRetryDelays;

  /// 当天要做的动作（来自计划），已带组数、次数、休息和要领。
  final List<PlannedExercise> exercises;

  /// 与 [exercises] 一一对应的动作库实体，识别要用到 code 和视频。
  final List<Exercise> exerciseModels;

  final String coachName;
  final CoachStarter startCoach;
  final Future<dynamic> Function(Map<String, dynamic>)? startWorker;
  final String? nickname;

  /// 做组时的摄像头与识别页。默认是真实的训练页；测试传入替身。
  final Widget Function(BuildContext context, SetHooks hooks)? setBuilder;

  /// 演示视频的画法。默认真实播放；测试可替换。
  final Widget Function(String url)? demoVideoBuilder;

  /// 记忆服务。默认取当前登录用户的；测试传入内存版。
  final MemoryService? memory;

  /// 档案加载器（昵称、目标、伤病史）。默认读后端；测试传入替身。
  final ProfileLoader? profileLoader;

  /// 休息倒计时的时钟。默认真实时钟；测试传入固定时钟。
  final Duration Function()? clock;

  /// 训练录像器。默认按 consent 闸门录真实视频；测试传入替身或关闭授权。
  final SessionRecorder? videoRecorder;
  final String? videoPlanTitle;
  final String? videoArchiveId;
  final RecordJson? restored;

  @override
  State<SessionPage> createState() => _SessionPageState();
}

class _SessionPageState extends State<SessionPage> {
  /// 状态唯一来源：页面、流程、教练运行时共用。
  late final TrainingStateMachine _machine;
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

  /// 强制暂停的来源：用户主动暂停（文案区别于错误强制暂停）。
  bool _forcedByUser = false;

  /// 错误达阈值强制暂停：等教练把“停下、放下重量、看手机”说完再切页。
  /// 教练 3 秒内没开口就直接切；开口后最多等 8 秒。
  final SpeechGate _pauseGate = SpeechGate(
    noSpeechTimeout: Duration(seconds: 3),
    maxSpeech: Duration(seconds: 8),
  );
  bool _pendingForcePause = false;

  /// 暂停、恢复识别的遥控。每次进入做组都换新的，避免连着旧的训练页。
  EmbeddedSetController _setController = EmbeddedSetController();

  /// 续做时的起始次数（强制暂停后“再试”）。新的一组为 0。
  int _resumeFrom = 0;

  // 每次进入做组都换一个 key，强制重建训练页，保证识别状态是干净的。
  int _setEpoch = 0;

  /// 倒数 3、2、1：倒计时页的大数字。null 表示没在倒数。
  int? _countdown;
  bool _cdVerified = false;

  // 确认后先接话，倒数的四个节拍只跟本轮教练语音走，
  // 只在本轮语音含有顺序倒数后进入训练。没有声音就停在准备页。
  _CdMode _cdMode = _CdMode.finished;
  int _cdRun = 0;
  int _cdStep = -1, _cdLiveScheduled = -1;
  Timer? _cdWait;
  final List<Timer> _cdBeats = [];
  String? _cdRid;
  final Stopwatch _cdClock = Stopwatch();

  /// 等教练开口的最长时间（真机上首包约 1.1–1.4 秒）。
  static const _cdAudioWait = Duration(seconds: 5);

  /// 交给播放器到出声的缓冲，数字比声音略晚一点点跳。
  static const _cdSinkLatency = Duration(milliseconds: 100);

  /// 本次准备询问的发起与实际播放分开记录。
  int _readyAskedFor = -1;
  String? _returningSet;
  bool _readyAudible = false;
  int _readyAttempt = 0;
  Timer? _readyWatch;
  bool _readyNeedsRetry = false;

  void _resetReady() {
    _coach?.session.invalidateReadyTurn();
    _readyWatch?.cancel();
    _readyWatch = null;
    _readyAttempt++;
    _readyAskedFor = -1;
    _readyAudible = false;
    _readyNeedsRetry = false;
  }

  /// 示范页、摆放手机页的开场：每个动作各说一次。
  int _demoSpokenFor = -1;
  int? _loadingDemoFor;
  int _cameraSpokenFor = -1;
  Timer? _stageWatch;
  Future<bool>? _instructionHandoff;

  StreamSubscription<dynamic>? _coachSub;

  // ── 训练录像：guiding 录制，离开收尾，completed 后上传 ──
  late final SessionRecorder _recorder;
  late final TrainingVideoUploader _uploader;

  /// 本次训练的录像目录名（文件按 session/动作/组组织）。
  late final String _videoSessionId =
      widget.videoArchiveId ?? 's${DateTime.now().microsecondsSinceEpoch}';

  /// 上一次流程状态：进出 guiding 的边沿触发录像开始/收尾。
  late TrainingState _lastFlowState;

  @override
  void initState() {
    super.initState();
    assert(widget.exercises.length == widget.exerciseModels.length);
    final old = widget.restored;
    final snap = old == null ? null : journalSnapshot(old);
    final initial = switch (snap?.status) {
      'resting' => TrainingState.resting,
      'guiding' || 'forcedpause' => TrainingState.forcedPause,
      'preparereadycheck' ||
      'preparecountdown' => TrainingState.prepareReadyCheck,
      'preparecameraguide' => TrainingState.prepareCameraGuide,
      _ => TrainingState.prepareDemo,
    };
    _machine = TrainingStateMachine(initial: initial);
    if (initial == TrainingState.forcedPause && old != null) {
      _reps = snap!.currentRep;
      _resumeFrom = _reps;
      _forcedThisSet = true;
      for (final e in journalEvents(old).where(
        (e) =>
            e['type'] == 'form_error' &&
            e['action_index'] == snap.currentActionIndex &&
            e['set'] == snap.currentSet &&
            e['attempt'] == old['attempt'],
      )) {
        final reps = _setErrors.putIfAbsent(e['error'], () => []);
        if (!reps.contains(e['rep'])) reps.add(e['rep']);
      }
    }
    _flow = SessionFlow(
      machine: _machine,
      exercises: widget.exercises,
      clock: widget.clock,
      sync: SessionSync(
        videoArchiveId: _videoSessionId,
        restored: widget.restored,
        models: [
          for (final m in widget.exerciseModels)
            {
              ...m.toJson(),
              'rules': [for (final r in m.rules) r.toJson()],
            },
        ],
      ),
    )..addListener(_onFlow);
    _lastFlowState = initial;
    _recorder =
        widget.videoRecorder ?? SessionRecorder(store: TrainingVideoStore());
    _uploader = TrainingVideoUploader(store: _recorder.store);
    if (widget.videoRecorder == null) unawaited(MemoryProvider.loadSettings());
    _link.addListener(_onLinkChanged);
    // 教练在进入页面时就连，不等点「看完了」：示范页、摆放手机页她才能开口。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_ensureCoach());
    });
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
    _stageWatch?.cancel();
    _resetReady();
    _flow.removeListener(_onFlow);
    _flow.dispose();
    _pauseGate.cancel();
    _retryTimer?.cancel();
    for (final cancel in List.of(_contextTimeoutCancels)) {
      cancel();
    }
    _contextTimeoutCancels.clear();
    _cancelCountdown();
    if (!(_retryDone?.isCompleted ?? true)) _retryDone!.complete();
    _wrapTimer?.cancel();
    _wrapSub?.cancel();
    _coachSub?.cancel();
    unawaited(_recorder.dispose());
    _link.removeListener(_onLinkChanged);
    // A pending startup can still publish its last connection state before closing.
    unawaited(
      Future.wait<void>([
        ?_coach?.dispose(),
        ?_ensuring,
      ]).whenComplete(_link.dispose),
    );
    super.dispose();
  }

  Exercise get _model => widget.exerciseModels[_flow.exerciseIndex];

  void _onFlow() {
    final s = _flow.state;
    final prev = _lastFlowState;
    _lastFlowState = s;
    if (prev != s) {
      _stageWatch?.cancel();
      if (prev == TrainingState.prepareDemo) _loadingDemoFor = null;
      final keepWrapUp =
          prev == TrainingState.guiding && s == TrainingState.resting;
      final keepPauseSpeech =
          (prev == TrainingState.guiding && s == TrainingState.forcedPause) ||
          (prev == TrainingState.forcedPause && s == TrainingState.guiding &&
              _coach?.session.continuingResumeCall == true);
      final keepAnchoredCountdown =
          prev == TrainingState.prepareCountdown &&
          s == TrainingState.guiding &&
          _cdRid != null;
      if (prev == TrainingState.prepareDemo ||
          prev == TrainingState.prepareCameraGuide) {
        _bubble = const CoachBubble();
        final handoff = _coach?.leaveInstructionPage();
        if (handoff != null && !identical(handoff, _instructionHandoff)) {
          _instructionHandoff = handoff;
          unawaited(handoff.then((available) {
            if (!mounted || !identical(_instructionHandoff, handoff)) return;
            _instructionHandoff = null;
            if (!available || _leaving) return;
            // Read the current stage now: camera setup may already be over.
            _maybeSpeakStage();
            unawaited(_maybeAskReady());
            if (_flow.state == TrainingState.completed) _startFarewell();
          }));
        }
      } else if (!(prev == TrainingState.prepareReadyCheck &&
              s == TrainingState.prepareCountdown && _coach?.session.continuingReadyCall == true) &&
          !keepWrapUp && !keepPauseSpeech && !keepAnchoredCountdown) {
        _coach?.discardStageSpeech();
      }
    }
    // 进入 guiding：登记本组录像目标（consent 未开启时录像器内部直接忽略）。
    if (s == TrainingState.guiding && prev != TrainingState.guiding) {
      _recorder.arm(
        sessionId: _videoSessionId,
        planTitle: widget.videoPlanTitle,
        exerciseCode: _model.code,
        exerciseName: _flow.exercise.name,
        setIndex: _flow.setIndex,
        attempt: _setEpoch,
        errors: () => _setErrors,
      );
    }
    // 离开 guiding（休息 / 暂停 / 结束）：停录并收尾，错误记录随片段登记。
    if (prev == TrainingState.guiding && s != TrainingState.guiding) {
      unawaited(_recorder.stop());
    }
    if (s == TrainingState.completed) {
      TrainingActivity.inProgress.value = false;
      unawaited(_saveSessionSummary(finishedAll: _finishedNormally));
      // 上传本次录像（内部再次确认 consent）；失败不阻塞报告，本地保留待下次。
      if (prev != s) {
        unawaited(_recorder.stop().then((_) => _uploader.uploadPending()));
      }
      _startFarewell();
    }
    if (prev == TrainingState.prepareReadyCheck && s != prev) _resetReady();
    if (s == TrainingState.prepareDemo) _returningSet = null;
    if (s == TrainingState.prepareDemo && prev != s && _coach != null) {
      final i = _flow.exerciseIndex;
      _loadingDemoFor = i;
      _applyContext(_basicContext()); // 不能串用上一个动作的历史。
      // 给已授权的本动作记忆一个有界窗口，慢档案不阻塞带教，回来也不重播。
      unawaited(
        _boundedContextWait(
          _refreshCoachPrompt(),
          const Duration(milliseconds: 350),
          () {},
        ).then((_) {
          if (!mounted || _loadingDemoFor != i) return;
          _loadingDemoFor = null;
          if (_flow.exerciseIndex == i &&
              _flow.state == TrainingState.prepareDemo) {
            _maybeSpeakStage();
          }
        }),
      );
    } else if (s == TrainingState.prepareDemo && prev != s && _coach == null) {
      unawaited(_ensureCoach());
    }
    if (s == TrainingState.prepareReadyCheck) {
      unawaited(_maybeAskReady());
    }
    if (s == TrainingState.prepareDemo ||
        s == TrainingState.prepareCameraGuide) {
      _maybeSpeakStage();
    }
    _maybeRemindRestEnding();
    if (mounted) setState(() {});
  }

  void _onLinkChanged() {
    if (mounted) setState(() {});
    // 教练可能在机位确认之后才连上：连上就补问“准备好了吗”。
    if (_link.value == CoachLink.ready) {
      unawaited(_maybeAskReady());
      _maybeSpeakStage();
    } else {
      _resetReady();
      // Timed subtitles from the lost connection cannot start the set.
      if (_flow.state == TrainingState.prepareCountdown) _countdownUnavailable();
    }
  }

  /// 动作要领写成一条一句，带教时提一条用。后端没给要领就是空，不编。
  static List<String> _keyPointLines(PlannedExercise ex) => [
    for (final k in ex.keyPoints)
      if (k.title.trim().isNotEmpty)
        k.detail.trim().isEmpty
            ? k.title.trim()
            : '${k.title.trim()}：${k.detail.trim()}',
  ];

  /// 示范页、摆放手机页：教练连上了就主动开口，每个动作各一次。
  /// 教练可能晚于页面连上，所以进入阶段和连上两个时机都会调用。
  void _maybeSpeakStage({bool retry = false}) {
    final c = _coach;
    if (c == null || _link.value != CoachLink.ready || _coachMuted ||
        _instructionHandoff != null) {
      return;
    }
    final i = _flow.exerciseIndex;
    final name = _flow.exercise.name;
    final stage = _flow.state;
    void watch() {
      _stageWatch?.cancel();
      _stageWatch = Timer(const Duration(seconds: 8), () {
        if (!mounted ||
            _flow.state != stage ||
            _flow.exerciseIndex != i ||
            _link.value != CoachLink.ready ||
            _coachMuted) {
          return;
        }
        if (!retry) {
          _maybeSpeakStage(retry: true);
        } else {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            const SnackBar(
              content: Text('暂时听不到 $coachDisplayName，可继续查看屏幕上的指导。'),
            ),
          );
        }
      });
    }

    void played() {
      if (mounted && _flow.state == stage && _flow.exerciseIndex == i) {
        _stageWatch?.cancel();
      }
    }

    switch (_flow.state) {
      case TrainingState.prepareDemo:
        if (_loadingDemoFor == i) return;
        if (!retry && _demoSpokenFor == i) return;
        watch();
        _demoSpokenFor = i;
        c.session.introduceDemo(
          onPlaybackStart: played,
          exerciseName: name,
          switchingExercise: i != 0,
          firstSession: _currentContext?.facts.firstTimeUser ?? false,
          keyPoints: _keyPointLines(_flow.exercise),
          exerciseHistory: _currentContext?.exerciseGrowth,
        );
      case TrainingState.prepareCameraGuide:
        if (!retry && _cameraSpokenFor == i) return;
        watch();
        _cameraSpokenFor = i;
        c.session.guideCamera(exerciseName: name, onPlaybackStart: played);
      default:
        break;
    }
  }

  /// 下一组的重点：刚做完这组出得最多的错误，没有错误就取动作要领里的一条。
  String? _nextSetFocus() {
    final o = _coach?.session.orchestrator;
    if (o == null) return null;
    String? best;
    var most = 0;
    for (final e in o.stats.errors.entries) {
      if (e.value.count > most) {
        most = e.value.count;
        best = e.key;
      }
    }
    if (best != null) return '改掉「$best」（上一组出现了$most次）';
    return o.keyPoints.isEmpty ? null : o.keyPoints.first;
  }

  /// 休息还剩 10 秒：教练提醒一句准备下一组（休息里唯一一次主动开口）。
  static const restReminderAt = Duration(seconds: 10);
  bool _restReminded = false;

  void _maybeRemindRestEnding() {
    if (_flow.state != TrainingState.resting) {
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
    _coach?.session.restEnding(
      secondsLeft: left.inSeconds,
      next: next,
      focus: _nextSetFocus(),
    );
  }

  // ── 道别：整个训练结束时教练说一句再走 ─────────────────

  Future<void>? _farewell;
  bool _farewellPending = false;
  bool _finishedEarlyByRequest = false;

  /// 只发一次。教练不可用或静音时什么也不做。
  void _startFarewell() {
    if (_leaving || _farewell != null || _instructionHandoff != null) return;
    final c = _coach;
    if (c == null || _link.value != CoachLink.ready || _coachMuted) return;
    final exercises = _doneSets.map((d) => d.exerciseIndex).toSet().length;
    final reps = _doneSets.fold<int>(0, (a, d) => a + d.result.reps);
    final preParts = <String>[
      if (c.prompt.userReportedState != '无' &&
          c.prompt.userReportedState.trim().isNotEmpty)
        c.prompt.userReportedState.trim(),
      if (c.prompt.periodStatus != '无' &&
          c.prompt.periodStatus.trim().isNotEmpty)
        '身体特殊时期',
    ];
    _farewellPending = true;
    _farewell = c.session
        .sayFarewell(
          exercises: exercises,
          sets: _doneSets.length,
          reps: reps,
          early: _finishedEarlyByRequest || !_finishedNormally,
          preWorkoutState: preParts.isEmpty ? null : preParts.join('、'),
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
    if (_flow.state == TrainingState.guiding) {
      _flow.sync.updateProgress(rep: reps);
    }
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

  /// 训练页报告一组停止。做不到这么多次的（非用户主动），不算一组：重新倒数再来。
  static const minRepsForSet = 2;

  void _onSetStopped(String reason, int reps) {
    if (!mounted || _flow.state != TrainingState.guiding) return;
    linaLog('session', '这一组停了：原因 $reason，$reps 次');
    // 识别进程卡死：这一组的次数不可信，作废重来，明确告诉用户。
    if (reason == 'worker_timeout') {
      linaLog('session', '识别进程无响应，这一组作废（已数 $reps 次），重新来');
      _restartThisSet(reps);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          key: ValueKey('worker-timeout-notice'),
          content: Text('识别进程无响应，这一组没有记录，请重新开始这一组'),
        ),
      );
      return;
    }
    final byUser = reason == 'user_stop';
    if (reps < minRepsForSet && !byUser) {
      linaLog('session', '这一组只做了 $reps 次就停了（$reason），不算，重新来');
      _restartThisSet(reps);
      return;
    }
    _finishSet(reps, stoppedEarly: reason != 'target_reached');
  }

  /// 一组结束：先让教练说完收尾话再进休息页。教练不可用或太久没说完时超时也要进。
  void _finishSet(int reps, {required bool stoppedEarly}) {
    if (_finishing) return;
    final c = _coach;
    if (c == null || _link.value != CoachLink.ready) {
      _commitSet(reps, stoppedEarly: stoppedEarly);
      return;
    }
    _finishing = true;
    // 立刻让界面有反应：收尾语音要说几秒才会切页，这几秒里点了没动静用户会以为没点上。
    if (mounted) setState(() {});
    // 用户已主动停下收组：待触发的强制暂停不再需要，先解除，
    // 免得收尾话的音频结束被暂停闸门当成“教练说完停下”而误切到暂停页。
    _pendingForcePause = false;
    _pauseGate.cancel();
    c.onSetStopped(
      reps: reps,
      clean: _canRestInPlace(_buildResult(reps, stoppedEarly: stoppedEarly)),
    );
    void go() {
      if (!_finishing) return;
      _finishing = false;
      _wrapTimer?.cancel();
      _wrapSub?.cancel();
      if (mounted) _commitSet(reps, stoppedEarly: stoppedEarly);
    }

    _wrapSub = c.bridge.events.listen((e) {
      // 收尾回复生成完（文字和音频都已到手机）就切页，不等音频播完：
      // 那句话可能要说十秒，用户点了「结束本组」不能干等。晚到的字幕照样会更新到休息页上。
      if (e is CoachAudioEnd || e is CoachReplyComplete) go();
    });
    _wrapTimer = Timer(_wrapUpTimeout, go);
  }

  bool _finishing = false;
  Timer? _wrapTimer;
  StreamSubscription<dynamic>? _wrapSub;
  static const _wrapUpTimeout = Duration(milliseconds: 2500);

  SetResult _buildResult(int reps, {required bool stoppedEarly}) {
    final model = widget.exercises[_flow.exerciseIndex];
    final errors = <String, List<int>>{};
    for (final e in _setErrors.entries) {
      // 实时纠错可能发生在做到一半时，只把计入本组的动作写进复盘。
      final countedReps = e.value.where((n) => n > 0 && n <= reps).toList();
      if (countedReps.isNotEmpty) errors[e.key] = countedReps;
    }
    final recovered = _restoredEvidence;
    final evaluated = {
      ...?_coach?.session.orchestrator.stats.evaluatedReps,
      ...recovered
          .where(
            (e) => e['type'] == 'form_error' || e['type'] == 'rep_evaluated',
          )
          .map((e) => e['rep'] as int),
    };
    return SetResult(
      setIndex: _flow.setIndex,
      reps: reps,
      targetReps: model.reps,
      weightKg: _coach?.session.orchestrator.weightKg,
      evaluatedReps: evaluated.where((i) => i > 0 && i <= reps).length,
      errors: errors,
      disputed: {
        for (final e in errors.keys)
          if (_coach?.session.orchestrator.stats.isDisputed(e) ?? false) e,
        for (final e in recovered)
          if (e['type'] == 'error_disputed') e['error'] as String,
      }.toList(),
      stoppedEarly: stoppedEarly && reps < model.reps,
      forcedPause: _forcedThisSet,
    );
  }

  Iterable<RecordJson> get _restoredEvidence => widget.restored == null
      ? const []
      : journalEvents(widget.restored!).where(
          (e) =>
              e['action_index'] == _flow.exerciseIndex &&
              e['set'] == _flow.setIndex &&
              e['attempt'] == _flow.sync.attempt,
        );

  bool _canRestInPlace(SetResult result) =>
      !_flow.isLastOfAll && result.errors.isEmpty && isCleanSet(result);

  void _commitSet(int reps, {required bool stoppedEarly}) {
    final model = widget.exercises[_flow.exerciseIndex];
    final result = _buildResult(reps, stoppedEarly: stoppedEarly);
    if (_flow.state != TrainingState.guiding &&
        _flow.state != TrainingState.forcedPause) {
      return;
    }
    final praise = _bubble; // 收尾夸的那句，休息画面上还要显示。
    _flow.finishSet(result, restInPlace: _canRestInPlace(result));
    unawaited(_recordHistory(model, result));
    _resetSetState();
    if (_flow.restInPlace) _bubble = praise;
  }

  /// 本次训练已完成的组，用来生成摘要。
  List<({int exerciseIndex, SetResult result})> get _doneSets =>
      _flow.committed;
  bool _summarySaved = false, _savingSummary = false;

  /// 记一组历史。记忆关闭或写入失败都不影响训练。
  Future<void> _recordHistory(PlannedExercise ex, SetResult r) async {
    if (r.reps <= 0) return;
    try {
      final s = ReviewSummary.from(r);
      final memory = _mem;
      final fact = SetHistory(
        factId:
            '${_flow.sync.snapshot.sessionId}:${_flow.exerciseIndex}:${r.setIndex}:${_flow.sync.attempt}',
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
        errors: {for (final e in r.errors.entries) e.key: e.value.length},
        disputed: r.disputed,
      );
      if (await _flow.sync.finishLocalWrites()) await memory.recordSet(fact);
    } catch (_) {}
  }

  /// 训练结束：写一句话摘要，并标记首次引导已完成。只写一次。
  Future<void> _saveSessionSummary({required bool finishedAll}) async {
    if (_summarySaved || _savingSummary) return;
    _savingSummary = true;
    try {
      final text = SessionSummaryBuilder.build(
        plan: widget.exercises,
        sets: List.of(_doneSets),
        finishedAll: finishedAll,
      );
      final memory = _mem;
      if (!await _flow.sync.finishLocalWrites()) return;
      if (text != null) {
        await memory.addSummary(
          text,
          MemorySource.training,
          trainingId: _flow.sync.snapshot.sessionId,
        );
      }
      if (_doneSets.isNotEmpty) await memory.markFirstTimeDone();
      _summarySaved = true;
    } catch (_) {
    } finally {
      _savingSummary = false;
    }
  }

  /// 是否走完了全部动作（不是中途提前结束）。
  bool get _finishedNormally =>
      _flow.endReason == 'completed' &&
      _doneSets.length >= widget.exercises.fold<int>(0, (a, e) => a + e.sets);

  void _resetSetState() {
    _cancelCountdown();
    _cdMode = _CdMode.finished;
    _countdown = null;
    _pauseGate.cancel();
    _pendingForcePause = false;
    _setController = EmbeddedSetController();
    _resumeFrom = 0;
    _reps = 0;
    _setErrors.clear();
    _forcedThisSet = false;
    _forcedByUser = false;
    _bubble = const CoachBubble();
  }

  @override
  Widget build(BuildContext context) {
    // 没练完时，系统返回键/手势和关闭按钮走同一个退出确认；练完直接放行。
    return PopScope(
      canPop:
          _flow.state == TrainingState.completed &&
          !_farewellPending &&
          _flow.sync.saveState.value != '保存中' &&
          _flow.sync.saveState.value != '本机保存失败',
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmExit();
      },
      child: _stateView(),
    );
  }

  /// 按状态机当前状态渲染对应页面（8 状态单轨）。
  Widget _stateView() {
    switch (_flow.state) {
      case TrainingState.prepareDemo:
        return _demo();
      case TrainingState.prepareCameraGuide:
        return _cameraGuide();
      case TrainingState.prepareReadyCheck:
      case TrainingState.prepareCountdown:
        return _guiding();
      case TrainingState.guiding:
        return _guiding();
      case TrainingState.resting:
        return _flow.restInPlace ? _restInPlace() : _rest();
      case TrainingState.forcedPause:
        return _forcedPause();
      case TrainingState.completed:
        return _done();
    }
  }

  // ── prepareDemo ───────────────────────────────────────

  Widget _demo() {
    final ex = _flow.exercise;
    return DemoPage(
      exercise: ex,
      exerciseIndex: _flow.exerciseIndex,
      exerciseCount: widget.exercises.length,
      coachName: widget.coachName,
      videoUrl: resolveMediaUrl(_model.videoUrl),
      videoBuilder: widget.demoVideoBuilder,
      onReady: _onDemoReady,
      onClose: _confirmExit,
    );
  }

  /// 演示页点“看完了，摆放手机”→ 机位引导。第一次建立教练会话，之后换动作只切换配置。
  Future<void> _onDemoReady() async {
    _flow.demoFinished();
    await _ensureCoach();
  }

  // ── prepareCameraGuide ────────────────────────────────

  Widget _cameraGuide() => CameraGuidePage(
    exerciseName: _flow.exercise.name,
    onConfirm: _onCameraReady,
    onSkip: _onCameraReady,
    onClose: _confirmExit,
  );

  /// 机位确认或跳过 → 准备好了吗。教练在这一页之后问“准备好了吗”。
  void _onCameraReady() {
    _flow.cameraConfirmed();
  }

  // ── prepareReadyCheck ─────────────────────────────────

  /// 每次进入准备阶段都要询问；只有本轮已交给播放器的询问能开启倒计时。
  Future<void> _maybeAskReady({bool retry = false}) async {
    final c = _coach;
    if (_instructionHandoff != null) return;
    if (c == null || _link.value != CoachLink.ready || _coachMuted) return;
    if (_flow.state != TrainingState.prepareReadyCheck) return;
    if (!retry && _readyAskedFor == _flow.exerciseIndex) return;
    _readyAskedFor = _flow.exerciseIndex;
    _readyNeedsRetry = false;
    final attempt = ++_readyAttempt;
    _readyWatch?.cancel();
    _readyWatch = Timer(const Duration(seconds: 8), () {
      if (!mounted || attempt != _readyAttempt || _readyAudible) return;
      if (retry) {
        setState(() => _readyNeedsRetry = true);
      } else {
        unawaited(_maybeAskReady(retry: true));
      }
    });
    final ctx = _currentContext ?? _basicContext();
    c.session.askReady(
      returningSet: _returningSet,
      onPlaybackStart: () {
        if (!mounted || attempt != _readyAttempt) return;
        _readyAudible = true;
        _readyWatch?.cancel();
        if (_readyNeedsRetry) setState(() => _readyNeedsRetry = false);
      },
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
      keyPoint: _keyPointLines(_flow.exercise).firstOrNull,
      usualError: (ctx.exerciseGrowth ?? '').trim().isEmpty
          ? null
          : ctx.exerciseGrowth,
    );
  }

  /// 他语音确认准备好（confirm_ready 工具）→ 3-2-1 倒计时。
  void _confirmReady() {
    if (_flow.state != TrainingState.prepareReadyCheck ||
        !_readyAudible ||
        _coachMuted ||
        _link.value != CoachLink.ready) {
      return;
    }
    _readyNeedsRetry = false;
    _flow.confirmReady();
    _startCountdown();
  }

  // ── prepareCountdown ──────────────────────────────────

  bool _cdFromReadyContinuation = false;

  /// 倒数 3、2、1：教练语音带倒数，页面显示大数字，到 0 进入实时指导。
  void _startCountdown() {
    _cancelCountdown();
    // 从准备画面进倒数：摄像头已经开着，不换 key，不重建。

    _resumeFrom = 0;
    _cdVerified = false;
    _cdStep = _cdLiveScheduled = -1;
    _cdRid = null;
    final coach = _coach;
    _cdFromReadyContinuation = coach?.session.continuingReadyCall ?? false;
    // 收到确认不等于已经播了倒数。
    final voiceLed =
        coach != null &&
        _link.value == CoachLink.ready &&
        !_coachMuted &&
        !coach.voiceDegraded;
    if (!voiceLed) {
      _countdownUnavailable();
      return;
    }
    setState(() => _countdown = null);
    _cdMode = _CdMode.waiting;
    final requestedAt = coach.nowMs;
    final run = _cdRun;
    _cdWait = Timer(_cdAudioWait, () {
      if (mounted && run == _cdRun) _countdownUnavailable();
    });
    coach.session.beginCountdown(
      expiresAt: DateTime.now().add(_cdAudioWait),
      onPlaybackStart: (rid) {
        if (mounted && run == _cdRun && _cdMode == _CdMode.waiting) {
          linaLog(
            'coach',
            '准备应答首包已送播 rid=$rid，确认后${coach.nowMs - requestedAt}ms',
          );
          _onCountdownAudio(rid);
        }
      },
    );
  }

  void _cancelCountdown() {
    _cdWait?.cancel();
    _cdWait = null;
    for (final t in _cdBeats) {
      t.cancel();
    }
    _cdBeats.clear();
    _cdRun++;
  }

  void _countdownUnavailable() {
    if (_flow.state != TrainingState.prepareCountdown) return;
    _cancelCountdown();
    _cdFromReadyContinuation = false;
    _cdMode = _CdMode.finished;
    _countdown = null;
    final linkStillReady = _link.value == CoachLink.ready && !_coachMuted;
    // Do not speak again until the user chooses to retry, and never start a set silently.
    _readyAskedFor = _flow.exerciseIndex;
    _readyNeedsRetry = true;
    _machine.tryGo(TrainingState.prepareReadyCheck);
    if (linkStillReady) {
      _readyAudible = true;
      _coach?.session.restoreReadyListening();
    }
    if (mounted) setState(() {});
  }

  /// 倒数结束，进入 guiding，训练页认出人就开始数。只会执行一次。
  void _cdFinish() {
    if (_cdMode == _CdMode.finished) return;
    _cancelCountdown();
    _cdMode = _CdMode.finished;
    if (mounted) setState(() => _countdown = null);
    _flow.countdownFinished();
  }

  void _onCountdownAudio(String rid) {
    // 只认倒数观察自己的第一包；准备问句、打断回复都不驱动数字。
    _cdWait?.cancel();
    _cdWait = null;
    final run = _cdRun;
    _cdWait = Timer(const Duration(seconds: 16), () {
      if (mounted && run == _cdRun) _countdownUnavailable();
    });
    _cdMode = _CdMode.anchored;
    _cdRid = rid;
    _cdClock
      ..reset()
      ..start();

  }

  // Native subtitles carry the server timeline. Never start a visual countdown
  // on the acknowledgement alone, or advance on text ahead of its audio.
  void _onCdProgress(CoachCountdownProgress e) {
    if (_cdMode != _CdMode.anchored || e.responseId != _cdRid) return;
    final step = liveCountdownStep(e.text);
    if (step == null || step != _cdLiveScheduled + 1 || (step == 3 && e.offsetMs < 800)) return;
    _cdLiveScheduled = step;
    final run = _cdRun;
    final delay = Duration(milliseconds: e.offsetMs) + _cdSinkLatency - _cdClock.elapsed;
    _cdBeats.add(Timer(delay.isNegative ? Duration.zero : delay, () {
      if (!mounted || run != _cdRun) return;
      if (step == 3) _cdVerified = true;
      _cdApply(step);
    }));
  }

  /// 没有可用的逐拍时间戳时，用同一条回复的完整文字与音长校准。
  void _onCdReplyComplete(CoachReplyComplete e) {
    if (_cdMode != _CdMode.anchored || e.responseId != _cdRid) return;
    if (_cdLiveScheduled >= 3) {
      _cdFromReadyContinuation = false;
      _cdVerified = true;
      _cdWait?.cancel();
      return;
    }
    final cues = countdownCues(e.text, e.audioMs);
    if (cues == null) {
      // 双工连接上 confirm_ready 工具调用前后的垫话（如“好，那我们就开始。”）可能先独立成段落定；
      // 用户本轮已明确确认准备好，若该衔接段尚未包含 3、2、1，则立即补发一次显式倒数引导，避免误退回准备页。
      final coach = _coach;
      if (_cdFromReadyContinuation &&
          _flow.state == TrainingState.prepareCountdown &&
          coach != null &&
          _link.value == CoachLink.ready &&
          !_coachMuted &&
          !coach.voiceDegraded) {
        _cdFromReadyContinuation = false;
        _cdWait?.cancel();
        _cdMode = _CdMode.waiting;
        _cdStep = _cdLiveScheduled = -1;
        _cdRid = null;
        final requestedAt = coach.nowMs;
        final run = ++_cdRun;
        _cdWait = Timer(_cdAudioWait, () {
          if (mounted && run == _cdRun) _countdownUnavailable();
        });
        coach.session.beginCountdown(
          expiresAt: DateTime.now().add(_cdAudioWait),
          onPlaybackStart: (rid) {
            if (mounted && run == _cdRun && _cdMode == _CdMode.waiting) {
              linaLog(
                'coach',
                '准备确认垫话后显式倒数首包已送播 rid=$rid，耗时${coach.nowMs - requestedAt}ms',
              );
              _onCountdownAudio(rid);
            }
          },
        );
        return;
      }
      _countdownUnavailable();
      return;
    }
    _cdFromReadyContinuation = false;
    _cdVerified = true;
    _cdWait?.cancel();
    _cdSchedule(cues);
  }

  /// [at]：数字 3、2、1 和进训练，相对教练开口那一刻的时间。已经过去的立刻按顺序执行。
  void _cdSchedule(List<Duration> at) {
    for (final t in _cdBeats) {
      t.cancel();
    }
    _cdBeats.clear();
    final run = _cdRun;
    for (var k = 0; k < at.length; k++) {
      final step = k;
      final delay = at[k] + _cdSinkLatency - _cdClock.elapsed;
      _cdBeats.add(
        Timer(delay.isNegative ? Duration.zero : delay, () {
          if (mounted && run == _cdRun) _cdApply(step);
        }),
      );
    }
  }

  /// 0 → 数字 3，1 → 数字 2，2 → 数字 1，3 → 进训练。只往前走，不回头。
  void _cdApply(int step) {
    if (step <= _cdStep || (step >= 3 && !_cdVerified)) return;
    _cdStep = step;
    if (step >= 3) {
      _cdFinish();
    } else {
      setState(() => _countdown = 3 - step);
    }
  }

  // ── guiding ───────────────────────────────────────────

  /// 实时指导：嵌入的训练页负责摄像头、识别、计数；覆盖层负责信息和按钮。
  /// 不渲染骨骼线（训练页初始化时 setShowOverlays(false)）。
  Widget _guiding() {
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
            child: _setView(
              ex,
              autoStart: _flow.state == TrainingState.guiding && !_finishing,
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
            // 断网只显示状态；本地继续计数和纠错，不合成教练声音。
            status: _readyStatus ?? _coach?.degradedHint ?? _liveStatus,
            statusOk: _coach?.voiceDegraded != true && _liveOk,
            paused: _setController.isPaused,
            muted: _coachMuted,
            consecutiveErrors: _coach?.session.consecutiveErrors ?? 0,
            onPause: _onOverlayPause,
            onToggleMute: _toggleMute,
            onClose: _confirmExit,
            onEndSet: _endSetByUser,
            onStart: null,
            onReconnect: _exerciseUnsupported ? null : _reconnectCoach,
            // 准备、倒数阶段暂停和结束本组都还没有对象，只留静音。
            preparing: _flow.state != TrainingState.guiding || _finishing,
          ),
          if (_flow.state == TrainingState.prepareReadyCheck &&
              _exerciseUnsupported &&
              !_flow.isLastExercise)
            Center(
              child: FilledButton(
                onPressed: _skipAction,
                child: const Text('跳过这个动作'),
              ),
            ),
          if (_flow.state == TrainingState.prepareReadyCheck &&
              _readyNeedsRetry)
            Center(
              child: FilledButton(
                onPressed: () {
                  setState(_resetReady);
                  unawaited(_maybeAskReady());
                },
                child: const Text('重听准备提示'),
              ),
            ),
          if (_flow.state == TrainingState.prepareCountdown &&
              _countdown != null)
            _countdownNumber(),
        ],
      ),
    );
  }

  /// 摆好手机后训练界面一直开着，准备阶段只在状态条上提示一句，没有按钮。
  String? get _readyStatus {
    if (_finishing) return '这一组结束了，$coachDisplayName 在帮你总结…';
    if (_flow.state == TrainingState.prepareCountdown && _countdown == null) {
      return '已确认，跟 $coachDisplayName 倒数';
    }
    if (_flow.state == TrainingState.prepareReadyCheck) {
      if (_coachMuted) return '打开 $coachDisplayName 的声音，听她确认准备';
      if (_link.value == CoachLink.reconnecting ||
          _link.value == CoachLink.connecting ||
          _link.value == CoachLink.idle) {
        return '正在连接 $coachDisplayName，连好后再确认准备';
      }
      if (_link.value == CoachLink.microphoneUnavailable) {
        return '请允许麦克风权限后点恢复收音，或退出训练';
      }
      if (_link.value == CoachLink.unavailable) {
        return _exerciseUnsupported
            ? '当前动作暂不支持语音带练，可退出训练'
            : '请重新连接 $coachDisplayName，或退出训练';
      }
      return _readyNeedsRetry
          ? '语音未完成，本组尚未开始。可点「重听准备提示」'
          : '这组准备好了吗？可以直接告诉 $coachDisplayName';
    }
    return null;
  }

  /// 3、2、1 的大数字直接叠在训练界面上，不换页。
  Widget _countdownNumber() => IgnorePointer(
    child: Center(
      child: Text(
        '$_countdown',
        key: const ValueKey('countdown-number'),
        style: const TextStyle(
          color: Colors.white,
          fontSize: 160,
          fontWeight: FontWeight.w700,
          height: 1,
          shadows: [Shadow(blurRadius: 30, color: Colors.black54)],
        ),
      ),
    ),
  );

  Widget _setView(PlannedExercise ex, {bool autoStart = true}) {
    final epoch = _setEpoch;
    final index = _flow.exerciseIndex;
    final set = _flow.setIndex;
    bool current() =>
        mounted &&
        epoch == _setEpoch &&
        index == _flow.exerciseIndex &&
        set == _flow.setIndex;
    final embedded = EmbeddedSet(
      autoStart: autoStart,
      runtime: () => current() ? _coach : null,
      targetReps: ex.reps,
      startFromRep: _resumeFrom,
      controller: _setController,
      recorder: _recorder,
      onCount: (n) {
        if (current() && _flow.state == TrainingState.guiding && !_finishing) {
          _onCount(n);
        }
      },
      onSetStopped: (reason, n) {
        if (current()) _onSetStopped(reason, n);
      },
      onStatus: _onStatus,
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

  void _onCounterStarted() {
    // 教练观察里的组号跟流程一致。
    _coach?.session.orchestrator.setIndex = _flow.setIndex;
  }

  /// 他离开画面 / 回来了。这一组不结束，只告诉教练。
  void _onAway(bool away) => _coach?.session.personAway(away);

  /// 离开超过 15 秒：强制暂停这一组，回来在暂停页点“再试”接着做。
  void _onAwayTooLong() {
    if (!mounted || _flow.state != TrainingState.guiding) return;
    linaLog('session', '离开画面太久，暂停这一组');
    _forcedByUser = false;
    _forcedThisSet = true;
    _flow.forcePause(atRep: _reps);
  }

  /// 覆盖层暂停按钮：退后台导致识别就地暂停时点它是恢复；否则是用户主动暂停。
  void _onOverlayPause() {
    if (_setController.isPaused) {
      _setController.resume();
    } else {
      _pauseByUser();
    }
  }

  /// 用户主动暂停（按钮或 pause 工具）：guiding → forcedPause，切到暂停页。
  bool _pauseByUser() {
    if (!mounted || _flow.state != TrainingState.guiding) return false;
    _forcedByUser = true;
    _forcedThisSet = true;
    // 暂停页上不留暂停之前教练说的那句（比如「我这边看不到你了」），
    // 和「你让我先停一下」并排对不上。她接下来说的话照常显示。
    _bubble = const CoachBubble();
    _flow.forcePause(atRep: _reps);
    return true;
  }

  void _toggleMute() {
    setState(() => _coachMuted = !_coachMuted);
    _coach?.setCoachMuted(_coachMuted);
    if (_flow.state == TrainingState.prepareReadyCheck) {
      _resetReady();
      if (!_coachMuted) unawaited(_maybeAskReady());
    }
  }

  void _endSetByUser() => _onSetStopped('user_stop', _reps);

  // ── forcedPause ───────────────────────────────────────

  Widget _forcedPause() {
    final ex = _flow.exercise;
    String? error;
    var errorReps = const <int>[];
    for (final e in _setErrors.entries) {
      if (e.value.length > errorReps.length) {
        error = e.key;
        errorReps = List.of(e.value)..sort();
      }
    }
    return ForcedPausePage(
      exerciseName: ex.name,
      setIndex: _flow.setIndex,
      doneReps: _flow.sync.snapshot.recordedRep,
      targetReps: ex.reps,
      error: _forcedByUser ? null : error,
      errorReps: errorReps,
      coachLine: _lastCoachLine,
      byUser: _forcedByUser,
      onContinue: _resumeAfterForced,
      onSkip: _skipAction,
      onEnd: _confirmFinishEarly,
    );
  }

  /// 再试：从暂停的次数接着做（forcedPause → guiding），训练页重建后自动开始。
  void _resumeAfterForced() {
    if (_flow.state != TrainingState.forcedPause) return;
    _resumeFrom = _flow.resumeFromRep;
    _reps = _resumeFrom;
    _setController = EmbeddedSetController();
    _setEpoch++;
    _flow.continueAfterForcedPause();
  }

  /// 这一组没做成（次数太少 / 识别卡死）：经强制暂停中转回到倒计时，重新来。
  void _restartThisSet(int reps) {
    // 先收尾录像（错误记录同步快照），再清空组内状态。
    unawaited(_recorder.stop());
    _resetSetState();
    _flow.forcePause(atRep: reps); // guiding → forcedPause（中转，不渲染）
    _setEpoch++;
    _returningSet = '刚才做了$reps次，这次不算一组，准备从第一下重新来';
    _flow.restartSet();
  }

  /// 跳过当前动作：下一个动作回演示页；没有下一个就结束。
  void _skipAction() {
    if (!mounted) return;
    final s = _flow.state;
    if (s != TrainingState.guiding &&
        s != TrainingState.resting &&
        !(s == TrainingState.prepareReadyCheck && _exerciseUnsupported) &&
        s != TrainingState.forcedPause) {
      return;
    }
    // 先收尾录像（错误记录同步快照），再清空组内状态。
    unawaited(_recorder.stop());
    _resetSetState();
    _flow.skipAction();
    if (_flow.state == TrainingState.prepareDemo) _setEpoch++;
  }

  /// 结束今天的训练（end_session 工具已确认，或暂停页点结束）。
  /// 暂停页的「结束训练」要先确认：它在屏幕上的位置和训练页的「结束本组」几乎重合，
  /// 一次误触就会结束整次训练（真机上我自己就点到过）。
  Future<void> _confirmFinishEarly() async {
    if (!mounted || _exitDialogOpen) return;
    _exitDialogOpen = true;
    bool? ok;
    try {
      ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('要结束今天的训练吗？'),
          content: const Text('已经完成的会保存，剩下的动作不会继续。'),
          actions: [
            TextButton(
              key: const ValueKey('finish-cancel'),
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('继续训练'),
            ),
            TextButton(
              key: const ValueKey('finish-confirm'),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('结束'),
            ),
          ],
        ),
      );
    } finally {
      _exitDialogOpen = false;
    }
    if (ok == true && mounted) _finishEarly();
  }

  void _finishEarly() {
    if (!mounted) return;
    // 组中或强制暂停里做到一半的这一组也算：记进成绩和历史（暂停页结束同样保留次数）。
    if ((_flow.state == TrainingState.guiding ||
            _flow.state == TrainingState.forcedPause) &&
        _reps > 0) {
      _commitSet(_reps, stoppedEarly: true);
    }
    _finishedEarlyByRequest = true;
    _flow.finishEarly();
  }

  // ── resting ───────────────────────────────────────────

  Widget _rest() => RestReviewPage(
    flow: _flow,
    onNext: _goNext,
    onBack: null,
    onClose: _confirmExit,
  );

  Widget _restInPlace() {
    final r = _flow.lastResult;
    return RestInPlace(
      flow: _flow,
      summary: r == null ? '' : '${r.reps} / ${r.targetReps}',
      coachBubble: _bubble,
      onNext: _goNext,
      onClose: _confirmExit,
    );
  }

  /// 休息页“开始下一组 / 下一个动作”。下一组重新确认，换动作回演示页。
  void _goNext() {
    if (_flow.state != TrainingState.resting) return;
    _resetSetState();
    _setEpoch++;
    _returningSet = '接下来是${_flow.exercise.name}第${_flow.setIndex + 1}组';
    _flow.next();
  }

  // ── completed ─────────────────────────────────────────

  Future<TrainingVideoPlan?>? _completedVideo;
  Future<TrainingVideoPlan?> _findCompletedVideo() async {
    await _recorder.stop();
    return _recorder.store.planForExecution(_videoSessionId);
  }

  Widget _done() {
    // 用页面权威的已完成组记录（含暂停页结束时保留的半组），与道别、摘要一致。
    final results = _doneSets.map((d) => d.result).toList();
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
              Text(
                _finishedNormally ? '今天的训练完成了' : '本次训练已结束',
                key: ValueKey('done-title'),
                style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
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
              ValueListenableBuilder<String>(
                valueListenable: _flow.sync.saveState,
                builder: (_, state, _) => state == '本机保存失败'
                    ? TextButton(
                        onPressed: _flow.sync.retryLocal,
                        child: const Text('本机保存失败，点此重试'),
                      )
                    : Text(state),
              ),
              const Spacer(),
              FutureBuilder<TrainingVideoPlan?>(
                future: _completedVideo ??= _findCompletedVideo(),
                builder: (context, snapshot) {
                  final plan = snapshot.data;
                  if (plan == null) {
                    if (snapshot.connectionState != ConnectionState.done) {
                      return const SizedBox.shrink();
                    }
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        snapshot.hasError
                            ? '本机录像清单暂时无法读取'
                            : MemoryProvider.settings.videoConsent
                            ? '本次没有可回放的录像'
                            : '训练视频未开启，本次没有新录像',
                        style: const TextStyle(color: SessionColors.inkSoft),
                      ),
                    );
                  }
                  return TextButton.icon(
                    icon: const Icon(Icons.play_circle_outline),
                    label: const Text('回放本次计划录像'),
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => PlanVideoReviewPage(plan: plan),
                      ),
                    ),
                  );
                },
              ),
              LimeButton(title: '完成', onPressed: _confirmExit),
            ],
          ),
        ),
      ),
    );
  }

  String? get _lastCoachLine => _bubble.line.isEmpty ? null : _bubble.line;

  // ── 教练运行时 ────────────────────────────────────────

  Future<void>? _ensuring;

  /// 同一时刻只跑一次：重连按钮和演示页“看完了”同时触发时共用同一个 Future。
  Future<void> _ensureCoach() =>
      _ensuring ??= _ensureCoachImpl().whenComplete(() => _ensuring = null);

  Future<void> _ensureCoachImpl() async {
    final existing = _coach;
    if (existing != null) {
      // 同一个教练连着带下一个动作：先换成这个动作的识别配置。
      final action = await _actionFor(_model);
      if (!mounted) return;
      if (action != null && existing.switchAction(action)) {
        if (_exerciseUnsupported) {
          _exerciseUnsupported = false;
          _link.value = existing.effectiveLink;
          if (mounted) setState(() {});
        }
        return;
      }
      linaLog('session', '动作 ${_model.code} 认不出动作节奏，这个动作没有教练');
      _exerciseUnsupported = true;
      existing.suspendPerception();
      _link.value = CoachLink.unavailable;
      if (mounted) setState(() {});
      return;
    }
    // 每个动作都再试一次连接：之前一次不可用不代表后面也不行。
    final model = _model;
    final actionId = await _actionFor(model);
    if (!mounted) return;
    if (actionId == null) {
      linaLog('session', '不启用教练：动作 ${model.code} 找不到识别配置');
      _link.value = CoachLink.unavailable;
      _exerciseUnsupported = true;
      if (mounted) setState(() {});
      return;
    }
    _exerciseUnsupported = false;
    final exerciseIndex = _flow.exerciseIndex;
    final loading = _buildContext();
    final ctx = await _boundedContextWait(
      loading,
      const Duration(milliseconds: 350),
      _basicContext,
    );
    if (!mounted || exerciseIndex != _flow.exerciseIndex) return;
    CoachRuntime? runtime;
    for (var attempt = 0; ; attempt++) {
      runtime = await widget.startCoach(
        action: actionId,
        link: _link,
        prompt: ctx.prompt,
        facts: ctx.facts,
        machine: _machine,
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
    _applyContext(ctx);
    unawaited(
      loading.then((loaded) {
        if (!mounted ||
            exerciseIndex != _flow.exerciseIndex ||
            _currentContext != ctx ||
            identical(ctx, loaded)) {
          return;
        }
        _applyContext(loaded, notifySession: true);
      }),
    );
    _attachCoach(runtime);
    setState(() {});
    // 教练可能在机位确认之后才连上：连上就补问准备好了吗。
    unawaited(_maybeAskReady());
    // 连接期间 _coach 还是空的，_onLinkChanged 里的开场会被跳过，这里补一次。
    _maybeSpeakStage();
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
  final List<void Function()> _contextTimeoutCancels = [];

  /// 带组件销毁感知的有界等待：页面在等待期间退出时立即取消定时器并收口，绝不遗留悬挂定时器。
  Future<T> _boundedContextWait<T>(
    Future<T> future,
    Duration limit,
    T Function() onTimeout,
  ) {
    final done = Completer<T>();
    late final Timer timer;
    late final void Function() cancelHook;
    void finish(T value) {
      timer.cancel();
      _contextTimeoutCancels.remove(cancelHook);
      if (!done.isCompleted) done.complete(value);
    }
    cancelHook = () => finish(onTimeout());
    timer = Timer(limit, () => finish(onTimeout()));
    _contextTimeoutCancels.add(cancelHook);
    future.then(
      finish,
      onError: (_) => finish(onTimeout()),
    );
    return done.future;
  }

  /// 读档案和记忆，合成提示词输入和开场事实。任何一步失败都退回空，训练照常。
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
      firstExerciseOfDay: _flow.exerciseIndex == 0,
      targetReps: ex.reps,
      totalSets: ex.sets,
    );
  }

  CoachContext? _currentContext;

  CoachContext _basicContext() {
    final base = CoachContext.build(
      profile: UserProfile(nickname: widget.nickname),
      memory: const MemorySnapshot(firstTimeUser: false),
      exerciseName: _flow.exercise.name,
      firstExerciseOfDay: _flow.exerciseIndex == 0,
      targetReps: _flow.exercise.reps,
      totalSets: _flow.exercise.sets,
      partOfDay: partOfDayOf(DateTime.now()),
    );
    final prevPrompt = _currentContext?.prompt;
    if (prevPrompt == null) return base;
    // 换动作只清掉上一个动作专属的成长史，同一位学员的伤病、偏好、今日状态与生理期不能被冲掉。
    return CoachContext(
      prompt: prevPrompt.copyWith(
        currentAction: _flow.exercise.name,
        totalSets: '${_flow.exercise.sets}',
      ),
      facts: base.facts,
    );
  }

  void _applyContext(CoachContext ctx, {bool notifySession = false}) {
    _currentContext = ctx;
    final c = _coach;
    if (c == null) return;
    c.session.orchestrator.setIndex = _flow.setIndex;
    c.prompt = ctx.prompt;
    c.session.orchestrator.growth = ctx.exerciseGrowth;
    c.session.orchestrator.keyPoints = _keyPointLines(_flow.exercise);
    if (notifySession) {
      final extras = <String>[
        if (ctx.prompt.experienceLevel != '无')
          '经验等级：${ctx.prompt.experienceLevel}',
        if (ctx.prompt.userReportedState != '无')
          '今日临时状态：${ctx.prompt.userReportedState}',
        if (ctx.prompt.periodStatus != '无')
          '生理期状态（私下参考）：${ctx.prompt.periodStatus}',
      ];
      c.bridge.sendObservation(
        '当前动作：${ctx.facts.exerciseName}。带教偏好：${ctx.prompt.coachingPreferences}。'
        '训练目标：${ctx.prompt.goal}；注意事项：${ctx.prompt.injuryNotes}'
        '${extras.isEmpty ? '' : '；${extras.join('；')}'}。以他今天的要求为先，不用念出档案。',
        respond: false,
      );
    }
  }

  /// 用最新的档案和记忆重建重连提示词输入。失败就保留旧的。
  Future<void> _refreshCoachPrompt() async {
    try {
      final index = _flow.exerciseIndex;
      final ctx = await _buildContext();
      if (!mounted || index != _flow.exerciseIndex) return;
      _applyContext(ctx, notifySession: true);
    } catch (_) {}
  }

  /// 把教练的回调接到流程：工具、转写、动作错误。
  void _attachCoach(CoachRuntime? c) {
    if (c == null) return;
    final session = c.session;
    c.setCoachMuted(_coachMuted);
    // 休息里他说开始下一组：走 resting → 倒计时 / 下一动作演示。
    session.onStartSetRequested = () {
      if (_flow.state == TrainingState.resting) _goNext();
    };
    // 他说准备好了：prepareReadyCheck → 倒计时。
    session.onReadyConfirmed = _confirmReady;
    session.onCountdownCancelled = () {
      if (_flow.state != TrainingState.prepareCountdown) return;
      _cancelCountdown();
      _cdMode = _CdMode.finished;
      _countdown = null;
      _returningSet = '他刚让你等等，这组还没开始，给他时间';
      _machine.tryGo(TrainingState.prepareReadyCheck);
    };
    // 他说跳过这个动作。
    session.onSkipActionRequested = _skipAction;
    // 连续错误达硬阈值：等教练把“停下”说完再切到强制暂停页（代码触发，非模型决定）。
    session.onForcePauseRequested = () {
      _pendingForcePause = true;
      _forcedByUser = false;
      _forcedThisSet = true;
      _pauseGate.arm(() {
        if (mounted &&
            _pendingForcePause &&
            _flow.state == TrainingState.guiding) {
          _pendingForcePause = false;
          _flow.forcePause(atRep: _reps);
        }
      });
    };
    session.onMemoryRequested = (kind, text) async {
      if (_mem.userId.isEmpty) return false;
      try {
        if (!(await _mem.snapshot()).enabled) return false;
        if (kind == 'preference') {
          await _mem.addPreference(text, source: MemorySource.training);
        } else {
          await _mem.addBodyStatus(text, source: MemorySource.training);
        }
        unawaited(_refreshCoachPrompt());
        return true;
      } catch (_) {
        return false;
      }
    };
    session.onExerciseHistoryRequested = _mem.exerciseHistory;
    session.onRestExtraRequested = _flow.extendRestBy;
    session.isRecognitionPaused = () => _setController.isPaused;
    // 用户主动暂停：guiding → forcedPause。
    session.onPauseRequested = _pauseByUser;
    // 恢复：暂停页接着做，或退后台后就地恢复识别。
    session.onResumeRequested = () {
      if (!mounted) return false;
      if (_flow.state == TrainingState.forcedPause) {
        _resumeAfterForced();
        return true;
      }
      if (_flow.state == TrainingState.guiding && _setController.isPaused) {
        _setController.resume();
        return true;
      }
      return false;
    };
    session.onFinishRequested = (_) {
      if (mounted) _finishEarly();
    };
    session.onErrorRecorded = (type, rep) {
      final reps = _setErrors.putIfAbsent(type, () => []);
      if (!reps.contains(rep)) reps.add(rep);
      if (mounted) setState(() {});
    };
    _coachSub = c.bridge.events.listen((e) {
      // A broadcast already enqueued before the old transport was retired can
      // still reach this UI listener. It is not a subtitle for the new page.
      if (_instructionHandoff != null && e is CoachTranscript) return;
      if (e is UserTranscript &&
          e.text.trim().isNotEmpty &&
          (_flow.state == TrainingState.prepareDemo ||
              _flow.state == TrainingState.prepareCameraGuide)) {
        _stageWatch?.cancel(); // 他已经开口交流，别用开场重试打断问答。
      }
      if (e is CoachTranscript && mounted) {
        setState(() => _bubble = CoachBubble(line: e.text));
      } else if (e is CoachAudioStart) {
        _pauseGate.onSpeechStart();
      } else if (e is CoachCountdownProgress) {
        _onCdProgress(e);
      } else if (e is CoachReplyComplete) {
        if (mounted && _flow.state == TrainingState.prepareReadyCheck &&
            _readyAudible && !_readyNeedsRetry && !_coachMuted &&
            _link.value == CoachLink.ready && countdownCues(e.text, e.audioMs) != null) {
          // The model counted without a successful confirmation. Offer another
          // question; neither its voice nor the user's transcript starts a set.
          setState(() => _readyNeedsRetry = true);
        } else {
          _onCdReplyComplete(e);
        }
      } else if (e is CoachAudioEnd) {
        _pauseGate.onSpeechEnd();
      }
    });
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

  /// 当前动作教练认不出：重连也修不好，只提示，下一个动作换成功后清掉。
  bool _exerciseUnsupported = false;

  /// 用户点“重新连接”：没有教练就重新建立；有教练但自动重连用完了就再试一轮。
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

  /// 等道别说完，最多 [_farewellMaxWait]。没有在道别时立刻返回。
  Future<void> _awaitFarewell() async {
    final f = _farewell;
    if (f == null || !_farewellPending) return;
    await f.timeout(_farewellMaxWait, onTimeout: () {});
  }

  static const _farewellMaxWait = Duration(seconds: 8);

  bool _exitDialogOpen = false;
  bool _leaving = false;

  /// 退出前确认：没练完直接退会丢掉后面的训练。练完（completed）不问。
  Future<void> _confirmExit() async {
    if (!mounted) return;
    if (_flow.state == TrainingState.completed) {
      if (_leaving) return;
      _leaving = true;
      await _awaitFarewell();
      if (!await _flow.sync.finishLocalWrites()) {
        _leaving = false;
        return;
      }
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
      _leaving = true;
      if (_flow.state != TrainingState.completed) _finishEarly();
      if (_flow.state == TrainingState.completed) {
        await _awaitFarewell();
        if (!await _flow.sync.finishLocalWrites()) {
          _leaving = false;
          return;
        }
        if (!mounted) return;
      }
      Navigator.of(context).pop();
    }
  }
}

/// 倒数的驱动方式。
enum _CdMode { waiting, anchored, finished }
