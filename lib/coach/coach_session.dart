import 'dart:async';

import 'user_data_tools.dart';

import '../utils/lina_log.dart';
import '../voice/live/live_bridge.dart';
import 'coach_config.dart';
import 'orchestrator.dart';
import 'perception_event.dart';
import 'persona_prompts.dart';
import 'safety_keywords.dart';
import 'screen_awake.dart';
import 'session_sync.dart';
import 'training_state.dart';
import 'training_state_machine.dart';

/// 训练页与教练之间的唯一入口（8 状态单轨）。
///
/// 页面把感知事件交给 [onPerception]，把状态迁移交给 SessionFlow（注入同一个
/// 状态机），这里只管：安全词、硬错误阈值（4 预警 / 6 强制暂停，见 [CoachConfig]）、
/// 工具闸门、收音边界。强制暂停由代码触发，不由模型决定。
class CoachSession {
  CoachSession({
    required this.bridge,
    required this.machine,
    required this.orchestrator,
    ScreenAwake? screenAwake,
    this.config = const CoachConfig(),
    this.onSafety,
    this.onStateChanged,
    CoachDataTools? dataTools,
  }) : _dataTools = dataTools ?? CoachDataTools(),
       _awake = screenAwake ?? ScreenAwake() {
    _releaseData = SessionSync.observeCoach(
      machine,
      _dataTools.owner,
      () => {
        'stage': machine.state.name,
        if (machine.state == TrainingState.guiding ||
            machine.state == TrainingState.forcedPause) ...{
          'set': orchestrator.setIndex,
          'reps': orchestrator.repCount,
          'exercise_weight_kg': ?orchestrator.weightKg,
          'correction_paused':
              _correctionSuspended ||
              _safetyActive ||
              !machine.state.detectionAllowed ||
              (isRecognitionPaused?.call() ?? false),
          'set_observations': [
            for (final e in orchestrator.stats.errors.entries)
              {
                'label': e.key,
                'count': e.value.count,
                'disputed': e.value.disputed,
              },
          ],
        },
      },
    );
    _events = bridge.events.listen(_onBridgeEvent);
    machine.addListener(_onTransition);

    // 创建时就按当前状态设好收音和常亮：独立计数页直接以 guiding 起步、
    // 流程页在 prepareCameraGuide 建教练，都要在第一次转移之前就生效。
    _applyListenMode(machine.state);
    unawaited(_awake.update(machine.state));
  }

  void _onTransition(TrainingState from, TrainingState to) {
    if (from == TrainingState.prepareReadyCheck) invalidateReadyTurn();
    if (from == TrainingState.guiding) {
      orchestrator.discardPendingCues();
      if (bridge is TransientCueControl) {
        (bridge as TransientCueControl).discardTrainingCues();
      }
    }
    // 状态变了，之前问过的“要不要结束”就不算数了。
    _finishAskedAtTurn = null;
    // 说疼之后的暂停只在他明确恢复（强制暂停 -> 继续）时才解除；
    // 进休息或准备阶段时静默解除，避免他还在疼时计数悄悄重新开始。
    if (from == TrainingState.forcedPause && to == TrainingState.guiding) {
      _clearSafety(notifyCoach: true);
    } else if (to == TrainingState.resting ||
        to == TrainingState.prepareDemo ||
        to == TrainingState.prepareCameraGuide ||
        to == TrainingState.prepareReadyCheck ||
        to == TrainingState.prepareCountdown) {
      _clearSafety();
    }
    _applyListenMode(to);
    unawaited(_awake.update(to));
    onStateChanged?.call(to);
  }

  final CoachDataTools _dataTools;
  int _dataEpoch = 0;
  late final void Function() _releaseData;
  final LiveBridge bridge;
  final TrainingStateMachine machine;
  final Orchestrator orchestrator;
  final CoachConfig config;
  final ScreenAwake _awake;

  /// 用户说疼等安全词时回调，用于记入报告和统一记忆。
  final void Function(String userText)? onSafety;
  final void Function(TrainingState state)? onStateChanged;
  int _readyEpoch = 0;
  bool _readyPromptPlayed = false, _readyUserTurn = false;
  String? _confirmingCall;
  ToolCall? _earlyReadyCall;
  Timer? _earlyReadyExpiry, _readyEvidenceExpiry;

  void _clearEarlyReady() {
    _earlyReadyExpiry?.cancel();
    final pending = _earlyReadyCall;
    _earlyReadyCall = null;
    if (pending != null) {
      bridge.sendToolResult(pending.callId, {'ok': false, 'reason': '没有本轮用户确认'}, respond: false);
    }
  }

  bool get continuingReadyCall => _confirmingCall != null && bridge is LiveReadyContinuation;

  void invalidateReadyTurn() {
    _clearEarlyReady();
    _readyEvidenceExpiry?.cancel();
    _readyEpoch++;
    _readyPromptPlayed = _readyUserTurn = false;
  }

  /// 倒数未完成退回准备页且此前准备提示已播出时，允许用户直接再次开口确认（不强制必须走近点重听按钮）。
  void restoreReadyListening() {
    if (machine.state != TrainingState.prepareReadyCheck) return;
    _readyPromptPlayed = true;
    _readyUserTurn = false;
    if (bridge case final LiveReadyContinuation live) {
      live.listenForReadyAnswer();
    }
  }

  late final StreamSubscription<BridgeEvent> _events;
  bool _safetyActive = false;

  bool get safetyActive => _safetyActive;

  /// 解除“说疼后暂停计数”。[notifyCoach] 时告诉教练记录已恢复（不让它开口）。
  void _clearSafety({bool notifyCoach = false}) {
    if (!_safetyActive) return;
    _safetyActive = false;
    if (!notifyCoach) return;
    bridge.sendObservation('[观察] 他恢复训练了，动作识别和计数重新开始', respond: false);
  }

  // ---- 硬错误阈值（config.warningErrors / config.forcePauseErrors）----

  /// 本组出现过错误的次数编号。连续段从当前次数往回数，做对一次就断。
  final Set<int> _errorReps = {};

  /// 本连续段已经预警过：同一连续段只预警一次。
  bool _warnedThisRun = false;

  /// 本连续段已经触发过强制暂停：恢复后做对一次才重新武装。
  bool _forcePauseTriggered = false;

  /// 当前连续错误次数，给提示词变量 {consecutive_errors} 用。
  int get consecutiveErrors => _consecutiveErrors;

  /// 从当前次数往回数连续出错了几次。
  int get _consecutiveErrors {
    var run = 0;
    // SDK 的纠错晚到：最新一次到顶点时它的错误通常还没来，不能因为它「暂时没错」
    // 就把前面连续的错误段清零（真机上连错 7 次，快照里连续错误一直是 0，强制暂停从没触发）。
    var start = orchestrator.repCount;
    if (start >= 1 && !_errorReps.contains(start)) start--;
    for (var rep = start; rep >= 1; rep--) {
      if (!_errorReps.contains(rep)) break;
      run++;
    }
    return run;
  }

  /// 感知事件入口。
  void onPerception(PerceptionEvent e, {bool contextOnly = false}) {
    if (e is ViewQualityEvent) {
      _onViewQuality(e);
      return;
    }
    if (_safetyActive) return; // 说疼之后暂停计数
    // 关键点长期低置信：纠错暂停（错误不记录），计数与会话保留（§8）。
    if (_correctionSuspended && e is RulePassEvent) return;
    if (_correctionSuspended && e is FormErrorEvent) {
      orchestrator.droppedFormErrors++;
      return;
    }
    final before = orchestrator.droppedFormErrors;
    final newlyEvaluated =
        e is RulePassEvent &&
        !orchestrator.stats.evaluatedReps.contains(e.repIndex);
    final repsBefore = orchestrator.repCount;
    orchestrator.onPerception(e, contextOnly: contextOnly);
    if (e is RulePassEvent &&
        newlyEvaluated &&
        orchestrator.stats.evaluatedReps.contains(e.repIndex)) {
      _sync?.reportEvent('rep_evaluated', {'rep': e.repIndex});
    }
    if (e is FormErrorEvent && orchestrator.droppedFormErrors == before) {
      _errorReps.add(e.repIndex);
      onErrorRecorded?.call(e.errorType, e.repIndex);
      _sync?.reportEvent('form_error', {
        'error': e.errorType,
        'rep': e.repIndex,
      });
      _pushProgress();
      _checkErrorThresholds();
    } else if (orchestrator.repCount > repsBefore) {
      // 计次关键事件异步上报，失败不阻塞。
      _sync?.reportEvent('rep', {'rep': orchestrator.repCount});
      _pushProgress();
    }
  }

  /// 本会话的快照同步器（由 SessionFlow 登记）；独立计数页没有流程时为 null。
  SessionSync? get _sync => SessionSync.forMachine(machine);

  /// 次数 / 连续错误 / 重量变化推进快照。
  void _pushProgress({bool includeCount = true}) {
    _sync?.updateProgress(
      rep: includeCount ? orchestrator.repCount : null,
      consecutiveErrors: consecutiveErrors,
      weightKg: orchestrator.weightKg,
    );
  }

  /// 关键点长期低置信（§8）：提示调整机位，暂停纠错但保留会话；恢复后解除。
  bool _correctionSuspended = false;
  bool get correctionSuspended => _correctionSuspended;

  void _onViewQuality(ViewQualityEvent e) {
    if (e.poor) {
      if (_correctionSuspended) return;
      _correctionSuspended = true;
      _sync?.reportEvent('view_quality', {'poor': true});
      if (machine.state != TrainingState.guiding) return;
      bridge.sendObservation(
        '[观察] 画面里关键点持续看不清，纠错先暂停了，训练还在继续\n'
        '[需要回应] 提醒他调整机位：把手机摆稳，让全身进画面',
        respond: true,
        priority: ObservationPriority.high,
        maxOutputTokens: 60,
      );
    } else {
      if (!_correctionSuspended) return;
      _correctionSuspended = false;
      _sync?.reportEvent('view_quality', {'poor': false});
      if (machine.state != TrainingState.guiding) return;
      bridge.sendObservation(
        '[观察] 画面清楚了，纠错重新开始',
        respond: true,
        priority: ObservationPriority.normal,
        maxOutputTokens: 40,
      );
    }
  }

  /// 这一组出得最多的错误，预警和强制暂停时告诉教练「主要是哪个」，她才说得具体。
  String? _mainError() {
    String? best;
    var most = 0;
    for (final e in orchestrator.stats.errors.entries) {
      if (e.value.count > most) {
        most = e.value.count;
        best = e.key;
      }
    }
    return best;
  }

  /// 硬阈值：连续错误到预警线发一次预警观察；到强制暂停线由代码强制进入
  /// forcedPause（页面回调），不由模型决定。做对一次连续段清零、重新武装。
  void _checkErrorThresholds() {
    final run = _consecutiveErrors;
    if (run == 0) {
      _warnedThisRun = false;
      _forcePauseTriggered = false;
      return;
    }
    if (run >= config.forcePauseErrors && !_forcePauseTriggered) {
      _forcePauseTriggered = true;
      _sync?.reportEvent('forced_pause', {'consecutive_errors': run});
      bridge.sendObservation(
        orchestrator.builder.forcedPause(consecutive: run, main: _mainError()),
        respond: true,
        priority: ObservationPriority.high,
        maxOutputTokens: 60,
      );
      onForcePauseRequested?.call();
    } else if (run >= config.warningErrors && !_warnedThisRun) {
      _warnedThisRun = true;
      bridge.sendObservation(
        orchestrator.builder.errorWarning(consecutive: run, main: _mainError()),
        respond: true,
        priority: ObservationPriority.high,
        maxOutputTokens: 60,
      );
    }
  }

  void _discardStageSpeech() {
    if (bridge case final TransientCueControl c) {
      c.discardStageSpeech();
    }
  }

  /// 机位确认后（prepareReadyCheck）：发“准备好了吗”观察，让教练开口问。
  /// 每个动作调用一次：新动作开始，重量重新问，同一动作的各组之间不清。
  void askReady({
    required String exerciseName,
    required bool firstExerciseOfDay,
    required int targetReps,
    required int totalSets,
    String? nickname,
    String? partOfDay,
    String? todayBodyPart,
    String? lastTimeNote,
    String? bodyStatusNote,
    bool firstTimeUser = false,
    String? keyPoint,
    String? usualError,
    String? returningSet,
    void Function()? onPlaybackStart,
  }) {
    if (machine.state != TrainingState.prepareReadyCheck) return;
    _discardStageSpeech();
    invalidateReadyTurn();
    final epoch = _readyEpoch;
    if (returningSet == null) orchestrator.resetForNewExercise();
    orchestrator.targetReps = targetReps;
    bridge.sendObservation(
      returningSet != null
          ? '[观察] $returningSet。有上一组纠错记录时先简短总结并给一个具体调整提示。最后说“准备好了告诉我”，等本人表达愿意开始再调用确认工具。'
          : orchestrator.builder.readyCheck(
              exerciseName: exerciseName,
              firstExerciseOfDay: firstExerciseOfDay,
              targetReps: targetReps,
              totalSets: totalSets,
              nickname: nickname,
              partOfDay: partOfDay,
              todayBodyPart: todayBodyPart,
              lastTimeNote: lastTimeNote,
              bodyStatusNote: bodyStatusNote,
              firstTimeUser: firstTimeUser,
              keyPoint: keyPoint,
              usualError: usualError,
            ),
      respond: true,
      priority: ObservationPriority.high,
      maxOutputTokens: 90,
      onPlaybackStart: (_) {
        if (epoch != _readyEpoch ||
            machine.state != TrainingState.prepareReadyCheck) {
          return;
        }
        _readyPromptPlayed = true;
        if (bridge case final LiveReadyContinuation live) live.listenForReadyAnswer();
        onPlaybackStart?.call();
      },
    );
  }

  /// 示范页（prepareDemo）：教练主动开口，介绍这个动作。每个动作由页面调用一次。
  void introduceDemo({
    required String exerciseName,
    required bool switchingExercise,
    bool firstSession = false,
    List<String> keyPoints = const [],
    String? exerciseHistory,
    void Function()? onPlaybackStart,
  }) {
    if (machine.state != TrainingState.prepareDemo) return;
    _discardStageSpeech();
    bridge.sendObservation(
      orchestrator.builder.demoIntro(
        exerciseName: exerciseName,
        switchingExercise: switchingExercise,
        firstSession: firstSession,
        keyPoints: keyPoints,
        exerciseHistory: exerciseHistory,
      ),
      fromPage: true,
      respond: true,
      priority: ObservationPriority.high,
      // 不用小额输出 token 上限截断动作名；自然句长由演示阶段目标决定。
      onPlaybackStart: onPlaybackStart == null
          ? null
          : (_) => onPlaybackStart(),
    );
  }

  /// 机位引导页（prepareCameraGuide）：教练主动提醒摆放手机。每个动作由页面调用一次。
  void guideCamera({
    required String exerciseName,
    void Function()? onPlaybackStart,
  }) {
    if (machine.state != TrainingState.prepareCameraGuide) return;
    _discardStageSpeech();
    bridge.sendObservation(
      orchestrator.builder.cameraGuide(exerciseName: exerciseName),
      fromPage: true,
      respond: true,
      priority: ObservationPriority.high,
      maxOutputTokens: 60,
      onPlaybackStart: onPlaybackStart == null
          ? null
          : (_) => onPlaybackStart(),
    );
  }

  /// 他确认准备好了，页面已进入 prepareCountdown：让教练带倒数。
  void beginCountdown({
    void Function(String responseId)? onPlaybackStart,
    DateTime? expiresAt,
  }) {
    if (machine.state != TrainingState.prepareCountdown) return;
    if (bridge case final LiveReadyContinuation live when _confirmingCall != null) {
      // The function result is the only trigger. No second prompt or session.
      live.expectReadyAudio(_confirmingCall!, onPlaybackStart, expiresAt);
      return;
    }
    _discardStageSpeech();
    bridge.sendObservation(
      orchestrator.builder.countdown(),
      respond: true,
      priority: ObservationPriority.high,
      // 应答和倒数是同一次发声，不用小额 token 上限截断它。
      onPlaybackStart: onPlaybackStart,
      expiresAt: expiresAt,
    );
  }

  bool _farewellSent = false;
  Completer<void>? _farewellDone;
  String? _farewellResponse;

  /// 整场训练结束（做完或提前结束）时让教练道别。每个会话只说一次。
  ///
  /// 教练静音/不可用、已经说过、他刚说了疼时什么都不做。
  /// 之后一直静音收音，他的杂音不会再触发回复；安全观察优先级更高，照样能打断它。
  /// 教练道别的音频播完或超过 [timeout] 时完成。
  Future<void> sayFarewell({
    required int exercises,
    required int sets,
    required int reps,
    required bool early,
    String? preWorkoutState,
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (_farewellSent || _safetyActive) return;
    _farewellSent = true;
    final done = _farewellDone = Completer<void>();
    _farewellResponse = null;
    _discardStageSpeech();
    // 先静音，再发观察：道别期间用户的声音不触发回复。
    _applyListenMode(machine.state);
    bridge.sendObservation(
      orchestrator.builder.farewell(
        exercises: exercises,
        sets: sets,
        reps: reps,
        early: early,
        preWorkoutState: preWorkoutState,
      ),
      respond: true,
      priority: ObservationPriority.high,
      maxOutputTokens: 80,
    );
    await done.future.timeout(timeout, onTimeout: () {});
    if (identical(_farewellDone, done)) _farewellDone = null;
  }

  void _finishFarewell() {
    final d = _farewellDone;
    if (d != null && !d.isCompleted) d.complete();
  }

  /// 倒计时结束、页面已进入 guiding：开始记录这一组。
  ///
  /// [continuing]：强制暂停后接着做同一组，前面几次的错误和用时保留。
  void startSet({
    required int targetReps,
    double? weightKg,
    bool continuing = false,
    int startFrom = 0,
  }) {
    _safetyActive = false;
    _awayTimer?.cancel();
    _awayTimer = null;
    _awayAnnounced = false;
    // 每次开始（含强制暂停后接着做）都重置连续错误段：暂停打断了连续性，
    // 阈值要重新武装。本组已记录的错误/用时由 orchestrator.stats 按 continuing 保留。
    _errorReps.clear();
    _warnedThisRun = false;
    _forcePauseTriggered = false;
    _correctionSuspended = false;
    orchestrator.startSet(
      targetReps: targetReps,
      weightKg: weightKg,
      continuing: continuing,
      startFrom: startFrom,
    );
    _pushProgress();
  }

  /// 一组结束：请教练收尾。状态迁移（guiding → resting）由页面在收尾播完后执行。
  void endSet({bool clean = false, int? reps, bool announce = true}) {
    orchestrator.endSet(clean: clean, reps: reps, announce: announce);
    if (machine.state == TrainingState.guiding) {
      // The flow, not the voice wrap-up, emits the single authoritative set_committed event.
      _pushProgress();
    }
  }

  /// 休息还剩不多：像真人教练一样提醒他准备下一组。
  /// 由休息倒计时页面通知；不是规定教练关心用户的次数。
  void restEnding({
    required int secondsLeft,
    required String next,
  }) {
    if (machine.state != TrainingState.resting || secondsLeft <= 0 || secondsLeft > 10) return;
    bridge.sendObservation(
      '[观察] 休息还剩$secondsLeft秒，接下来是$next\n'
      '[需要回应] 简短提醒剩余休息时间。',
      respond: true,
      priority: ObservationPriority.high,
      maxOutputTokens: 40,
      expiresAt: DateTime.now().add(Duration(seconds: secondsLeft)),
    );
  }

  /// 当前这次离开已经作为观察提交；这不代表教练说过话。
  bool _awayAnnounced = false;
  Timer? _awayTimer;

  void personAway(bool away) {
    if (machine.state != TrainingState.guiding) return;
    _sync?.reportEvent('person_away', {'away': away});
    if (away) {
      if (_awayAnnounced || _awayTimer != null) return;
      if (config.awayConfirm <= Duration.zero) {
        _announceAway();
      } else {
        _awayTimer = Timer(config.awayConfirm, () {
          _awayTimer = null;
          if (machine.state == TrainingState.guiding) _announceAway();
        });
      }
      return;
    }
    _awayTimer?.cancel();
    _awayTimer = null;
    if (!_awayAnnounced) return;
    _awayAnnounced = false;
    bridge.sendObservation(
      '[观察] 他回到镜头前了，这一组已经做了${orchestrator.repCount}次，下一次还没开始',
      respond: true,
      priority: ObservationPriority.normal,
    );
  }

  void _announceAway() {
    _awayAnnounced = true;
    bridge.sendObservation(
      '[观察] 镜头里看不到他了（第${orchestrator.repCount}次之后），这一组还没结束，计数停着',
      respond: true,
      priority: ObservationPriority.normal,
      expiresAt: DateTime.now().add(const Duration(seconds: 4)),
    );
  }

  /// 用户安全意图：任何有会话的状态都生效，立即打断当前语音。
  void _handleSafety(String text) {
    if (!machine.state.hasSession) return;
    if (machine.state == TrainingState.prepareCountdown) onCountdownCancelled?.call();
    _safetyActive = true;
    bridge.cancelCurrentResponse();
    if (machine.state == TrainingState.guiding) onPauseRequested?.call();
    onSafety?.call(text);
    bridge.sendObservation(
      '[观察] 他刚才说：$text。这可能是疼痛或不适\n'
      '[需要回应] 立刻建议他停下，关心他的情况，不要鼓励坚持',
      respond: true,
      priority: ObservationPriority.safety,
      maxOutputTokens: 80,
    );
  }

  /// 他在训练中说了话。
  ///
  /// 真人教练会先听人说话，报数可以晚一拍。所以他说话这一轮优先级高于报数：
  /// 报数会让位，她先回应他。她自己判断怎么回，我们只告诉她现在在什么状态。
  ListenMode _listenMode = ListenMode.full;

  /// 同一个语音回合里，工具可能比转写先到。新的开口立即解除去重。
  bool _toolHandledThisTurn = false;

  void _answerUser(String text) {
    final t = text.trim();
    if (t.isEmpty) return;
    // 全量收音时，服务端在他说完的那一刻就已经自动回他了，这里再要一条回复只会
    // 重复、或者把正在说的那句顶掉（真机上「累了就歇会儿」说了两遍、回复被吞）。
    // 只听意图时服务端自发的回复会被取消，才需要我们自己发观察让她回应、调工具。
    if (!_listenMode.intentOnlyInput ||
        (bridge is ForegroundTurnControl &&
            (bridge as ForegroundTurnControl).ownsSpokenTurns)) {
      return;
    }
    // 这句话刚由工具调用处理过（比如他说「准备好了」→ confirm_ready → 倒数），
    // 工具结果已经让教练开口了，转写晚到的那一条不能再顶掉它。
    if (_toolHandledThisTurn) {
      _toolHandledThisTurn = false;
      return;
    }
    final s = machine.state;
    if (s == TrainingState.completed) return;
    if (_farewellSent) return; // 已经道别，不再接话
    final where = switch (s) {
      TrainingState.guiding => '他正在做这一组（第${orchestrator.repCount}次）',
      TrainingState.resting => '他在组间休息',
      TrainingState.forcedPause => '这一组暂停着，等他选再试、跳过或结束',
      TrainingState.prepareCountdown => '正在倒数，马上开始这一组',
      TrainingState.prepareReadyCheck => '机位摆好了，等你问他准备好了吗',
      _ => '他在准备，这一组还没开始',
    };
    bridge.sendObservation(
      '[观察] $where，他对你说：“$t”\n'
      '[需要回应] 他在跟你说话。要靠工具才办得到的事（开始、暂停、继续、跳过动作、'
      '加休息、改重量、想结束训练），先调用工具再回他；结束训练的第一次调用会让你先问他',
      respond: true,
      priority: ObservationPriority.high,
      maxOutputTokens: s == TrainingState.guiding ? 60 : 120,
    );
  }

  void _onBridgeEvent(BridgeEvent e) {
    switch (e) {
      case UserSpeechStart():
        _toolHandledThisTurn = false;
        _readyUserTurn = machine.state == TrainingState.prepareReadyCheck && _readyPromptPlayed;
        _readyEvidenceExpiry?.cancel();
        if (_earlyReadyCall case final ToolCall pending when _readyUserTurn) {
          _earlyReadyExpiry?.cancel();
          _earlyReadyCall = null;
          _onToolCall(pending);
        }
      case UserTranscript():
        if (_readyUserTurn) {
          // This only expires old evidence; an actual tool is handled immediately.
          _readyEvidenceExpiry?.cancel();
          _readyEvidenceExpiry = Timer(const Duration(seconds: 2), () => _readyUserTurn = false);
        }
        if (SafetyKeywords.triggered(e.text)) {
          // 他说疼不算回答“要不要结束”，之前问过的也作废。
          _finishAskedAtTurn = null;
          _handleSafety(e.text);
        } else {
          _userTurns++;
          // 提问之后只有紧接着的这一次回答算数；再之后的话说明那次询问已经过期，
          // 模型要结束训练必须重新问。是不是同意由模型判断，这里不解析。
          final asked = _finishAskedAtTurn;
          if (asked != null && _userTurns > asked + 1) {
            _finishAskedAtTurn = null;
          }
          _answerUser(e.text);
        }
      case ToolCallEvent():
        _onToolCall(e.call);
      case CoachAudioStart():
        // 道别在排队时，先播完的是之前那句；道别开始之后的第一段音频才算。
        if (_farewellDone != null && _farewellResponse == null) {
          _farewellResponse = e.responseId;
        }
      case CoachAudioEnd():
        if (_farewellDone != null && e.responseId == _farewellResponse) {
          _finishFarewell();
        }
      case CoachTranscript():
        orchestrator.noteCoachUtterance(e.text);
      case ReconnectStarted():
        _dataEpoch++;
        invalidateReadyTurn();
      case Disconnected():
        _dataEpoch++;
        invalidateReadyTurn();
        _finishFarewell(); // 断线了不会再有音频，不让页面干等
      case LeakDetected():
        // 泄露：桥接层已取消回复，并会为他的话补发一次。不再往会话里塞一条提醒：
        // 它自己也带着标记，会让模型更想念标记。
        break;
      default:
        break;
    }
  }

  /// 页面注册：休息里他说开始下一组，页面走 resting → prepareCountdown。
  void Function()? onStartSetRequested;

  /// 页面注册：他说准备好了，页面走 prepareReadyCheck → prepareCountdown。
  void Function()? onReadyConfirmed;
  void Function()? onCountdownCancelled;

  /// 页面注册：他说跳过这个动作，页面走 forcedPause 中转到下一动作演示或结束。
  void Function()? onSkipActionRequested;

  /// 页面注册：连续错误达到强制暂停阈值，页面停掉识别并进入强制暂停页。
  /// 由代码触发，不由模型决定。
  void Function()? onForcePauseRequested;

  /// 页面注册：他说要结束训练（教练已确认）。
  void Function(bool early)? onFinishRequested;

  /// 他说“再给我半分钟”：在现在的休息上加。返回加完以后的休息总秒数。
  int? Function(int seconds)? onRestExtraRequested;

  /// 教练要暂停 / 恢复。页面真的停掉或恢复识别，计数才不会照涨。
  /// 返回 false 表示页面做不了，教练会被告知。
  bool Function()? onPauseRequested;
  bool Function()? onResumeRequested;

  /// 训练页的识别现在是不是被停着（比如切到后台）。状态机看不到这个。
  bool Function()? isRecognitionPaused;

  /// 教练要求记住偏好或身体状况。页面写入统一记忆（记忆关闭时会被忽略）。
  /// 返回 false 表示没能保存，教练会被告知。
  Future<bool> Function(String kind, String text)? onMemoryRequested;

  /// 教练要查某个动作的成长档案（只读）。返回 null 表示没有记录。
  Future<String?> Function(String exercise)? onExerciseHistoryRequested;

  /// 一次动作错误被记录（通过闸门后）。页面用它汇总本组错误。
  void Function(String type, int rep)? onErrorRecorded;

  /// 工具调用：先按 8 状态校验，不合法时把原因告诉教练，由它用自然的话转述。
  void _onToolCall(ToolCall call) {
    _toolHandledThisTurn = true;
    if (CoachDataTools.handles(call.name)) {
      final epoch = _dataEpoch;
      unawaited(
        _dataTools
            .handle(
              call.name,
              call.arguments,
              active: () => _dataEpoch == epoch,
            )
            .then((result) {
              if (_dataEpoch != epoch || !_dataTools.sameOwner) return;
              bridge.sendToolResult(call.callId, result, respond: true);
            }),
      );
      return;
    }
    final s = machine.state;
    Map<String, Object?> deny(String why) => {'ok': false, 'reason': why};
    Map<String, Object?> result;

    switch (call.name) {
      case 'get_current_workout':
        final (:set, :reps) = orchestrator.workoutProgress(_sync?.snapshot);
        final suspended =
            _correctionSuspended ||
            _safetyActive ||
            !s.detectionAllowed ||
            (isRecognitionPaused?.call() ?? false);
        final status = s == TrainingState.guiding && suspended
            ? '仍在这一组，当前暂停接收动作检测'
            : orchestrator.stageHint;
        result = {
          'ok': true,
          'stage': s.name,
          'stage_summary': status,
          'set': set,
          if (orchestrator.targetReps > 0)
            'target_reps': orchestrator.targetReps,
          if (s == TrainingState.guiding ||
              s == TrainingState.forcedPause ||
              s == TrainingState.resting) ...{
            'reps': reps,
            'reps_recorded': reps != null,
          },
          if (orchestrator.weightKg != null) 'weight_kg': orchestrator.weightKg,
          if (!suspended && orchestrator.latestEvent != null)
            'latest_observation': orchestrator.latestEvent,
          'every_rep_count': orchestrator.prefersEveryRepCount,
        };
      case 'adjust_weight':
        final kg = call.arguments['kg'];
        if (s == TrainingState.completed) {
          result = deny('训练已经结束了');
        } else if (kg is! num || kg <= 0 || kg > 500) {
          result = deny('重量不合理');
        } else {
          orchestrator.weightKg = kg.toDouble();
          _pushProgress(includeCount: false);
          result = {'ok': true};
        }
      case 'skip_action':
        if (s != TrainingState.guiding &&
            s != TrainingState.resting &&
            s != TrainingState.forcedPause) {
          result = deny('现在没有可以跳过的动作');
        } else if (onSkipActionRequested == null) {
          result = deny('现在跳不了');
        } else {
          onSkipActionRequested!();
          result = {'ok': true};
        }
      case 'pause':
        // 用户主动暂停：guiding → forcedPause（没有独立的 paused 状态，
        // 用户暂停和错误强制暂停共用 forcedPause，页面按来源区分文案）。
        if (s == TrainingState.prepareCountdown &&
            onCountdownCancelled != null) {
          onCountdownCancelled!();
          result = {'ok': machine.state == TrainingState.prepareReadyCheck};
        } else if (s == TrainingState.forcedPause) {
          result = deny('已经是暂停的');
        } else if (s != TrainingState.guiding) {
          result = deny('现在没有在做的一组，没有可暂停的');
        } else if (onPauseRequested == null) {
          result = machine.pause() ? {'ok': true} : deny('没能暂停');
        } else if (!onPauseRequested!()) {
          result = deny('没能暂停');
        } else {
          result = machine.state == TrainingState.forcedPause
              ? {'ok': true}
              : deny('没能暂停');
        }
      case 'resume':
        result = _resume(call.callId, deny);
      case 'start_set':
        if (s == TrainingState.forcedPause ||
            (s == TrainingState.guiding &&
                (isRecognitionPaused?.call() ?? false))) {
          // 暂停页里说“再试 / 继续”，意思就是接着做。
          result = _resume(call.callId, deny);
        } else if (s != TrainingState.resting) {
          result = deny('现在不是开始下一组的时候');
        } else if (onStartSetRequested == null) {
          result = deny('现在开始不了');
        } else {
          onStartSetRequested!();
          result = {'ok': true};
        }
      case 'confirm_ready':
        if (s == TrainingState.forcedPause) {
          result = deny('当前在暂停页，若用户要接着做完本组请调用 resume');
        } else if (s == TrainingState.resting) {
          result = deny('当前在组间休息，若用户要开始下一组请调用 start_set');
        } else if (s != TrainingState.prepareReadyCheck) {
          result = deny('现在不在等他确认准备好');
        } else if (bridge case final LiveReadyContinuation live when
            _readyPromptPlayed && !_readyUserTurn && !_safetyActive &&
            _earlyReadyCall == null && live.recentlySentReadyAudio && live.ownsReadyCall(call.callId)) {
          // Foreground function and *first* ASR delta are independent. In live
          // traces the function arrived 48 ms first. Match either order, with
          // no wait on the usual path and never start on silence or stale calls.
          _earlyReadyCall = call;
          _earlyReadyExpiry = Timer(const Duration(milliseconds: 800), _clearEarlyReady);
          return;
        } else if (!_readyPromptPlayed || !_readyUserTurn || _safetyActive ||
            (bridge is LiveReadyContinuation && !(bridge as LiveReadyContinuation).ownsReadyCall(call.callId))) {
          bridge.sendToolResult(call.callId, {'ok': false, 'reason': '没有本轮用户确认'}, respond: false);
          return;
        } else {
          _readyUserTurn = false;
          _confirmingCall = call.callId;
          try {
            if (onReadyConfirmed == null) {
              machine.tryGo(TrainingState.prepareCountdown);
            } else {
              onReadyConfirmed!();
            }
            if (machine.state == TrainingState.prepareCountdown && continuingReadyCall) {
              bridge.sendToolResult(call.callId, {
                'ok': true,
                'next': '训练页已进入倒数阶段。若刚才还没开口应答可简短接半句（若已说过“好”或“我们开始”则绝不要重复应答句），直接先明显停顿约一秒钟给他上手握好器械的时间，再放慢语速、按一秒一拍的从容慢节奏稳稳数出：“三…… 二…… 一…… 开始。”（“三”、“二”、“一”、“开始”每两个词之间都要留出约一秒的清晰停顿，绝不能连读快报，也不能省略倒数）。',
              });
              return;
            }
            result = machine.state == TrainingState.prepareCountdown ? {'ok': true} : deny('没能开始倒计时');
          } finally {
            _confirmingCall = null;
          }
        }
      case 'dispute_error':
        final name = '${call.arguments['error'] ?? ''}'.trim();
        if (name.isEmpty || name.length > 20) {
          result = deny('没听清是哪个问题');
        } else if (s == TrainingState.completed) {
          result = deny('训练已经结束了');
        } else {
          final label = orchestrator.dispute(name);
          _sync?.reportEvent('error_disputed', {'error': label});
          result = {'ok': true, 'error': label};
        }
      case 'extend_rest':
        final sec = call.arguments['seconds'];
        if (sec is! num || sec < 5 || sec > 300) {
          result = deny('加的时间不合理');
        } else {
          final total = onRestExtraRequested?.call(sec.toInt());
          result = total == null
              ? deny('现在加不了休息时间')
              : {'ok': true, 'total': total};
        }
      case 'end_session':
        if (!s.hasSession) {
          result = deny('现在没有训练');
        } else if (_finishAskedAtTurn == null ||
            _userTurns == _finishAskedAtTurn) {
          // 结束训练不能撤回：先问他，他回答之后再调用一次才执行。
          _finishAskedAtTurn = _userTurns;
          result = deny('还没有得到他的确认。先问他是不是要结束，他明确说结束之后再调用一次');
        } else {
          _finishAskedAtTurn = null;
          onFinishRequested?.call(true);
          result = {'ok': true};
        }
      case 'set_rep_count_preference':
        final everyRep = call.arguments['every_rep'];
        final scope = call.arguments['scope'];
        if (!s.hasSession) {
          result = deny('现在没有训练');
        } else if (everyRep is! bool || (scope != 'set' && scope != 'session')) {
          result = deny('缺少明确的报数偏好或生效范围');
        } else if (scope == 'set' &&
            s != TrainingState.guiding &&
            s != TrainingState.forcedPause) {
          result = deny('当前没有正在练的组；若用户指接下来整场，可设置本场偏好');
        } else {
          orchestrator.setRepCountPreference(
            everyRep,
            thisSetOnly: scope == 'set',
          );
          result = {'ok': true, 'every_rep': everyRep, 'scope': scope};
        }
      case 'save_preference':
      case 'save_body_status':
        final text = '${call.arguments['text'] ?? ''}'.trim();
        if (text.isEmpty) {
          result = deny('没有要记的内容');
        } else if (onMemoryRequested == null) {
          result = deny('现在不能保存');
        } else {
          final kind = call.name == 'save_preference' ? 'preference' : 'body';
          // 异步保存：不阻塞教练继续说话；失败也必须回传结果，否则这次调用会一直悬着。
          unawaited(_saveMemory(call, kind, text));
          return;
        }
      case 'recall_exercise_history':
        // 只读，异步查；不管成败都回传，教练必须能如实告诉他结果。
        unawaited(_recallHistory(call));
        return;
      default:
        result = deny('不支持这个操作');
    }
    linaLog('coach', '工具 ${call.name} → $result（$s → ${machine.state}）');
    final transition = switch ((s, machine.state)) {
      (TrainingState.guiding, TrainingState.forcedPause) => call.name == 'pause',
      (TrainingState.forcedPause, TrainingState.guiding) =>
        call.name == 'resume' || call.name == 'start_set',
      _ => false,
    };
    if (transition &&
        result['ok'] == true &&
        bridge is WorkoutTransitionFeedback) {
      (bridge as WorkoutTransitionFeedback).sendToolResult(
        call.callId,
        result,
        respond: !_safetyActive,
        continueTransition: true,
      );
      return;
    }
    bridge.sendToolResult(
      call.callId,
      result,
      respond: _toolNeedsReply(call.name, result),
    );
  }

  /// 他说过几次话。结束训练要隔着他的一次回答才算确认过。
  int _userTurns = 0;
  int? _finishAskedAtTurn;

  bool _continuingResumeCall = false;
  /// 仅在当前有声调用同步触发页面恢复时为真；点按钮不继承这段声音。
  bool get continuingResumeCall => _continuingResumeCall;

  /// 恢复：页面真的恢复识别，forcedPause → guiding 接着做。
  Map<String, Object?> _resume(
    String callId,
    Map<String, Object?> Function(String) deny,
  ) {
    final stalled =
        machine.state == TrainingState.guiding &&
        (isRecognitionPaused?.call() ?? false);
    if (machine.state != TrainingState.forcedPause && !stalled) {
      return deny('现在没有暂停');
    }
    if (onResumeRequested == null) {
      return machine.resume() ? {'ok': true} : deny('没能恢复');
    }
    final feedback = bridge;
    _continuingResumeCall = !_safetyActive && feedback is WorkoutTransitionFeedback &&
        (feedback as WorkoutTransitionFeedback).hasPlayableCall(callId);
    try {
      if (!onResumeRequested!()) return deny('现在没有在做的一组，没有可恢复的');
    } finally {
      _continuingResumeCall = false;
    }
    // 识别被停着的那种恢复，状态机没有变化，监听器不会触发。
    if (machine.state == TrainingState.guiding) _clearSafety(notifyCoach: true);
    return machine.state == TrainingState.guiding ? {'ok': true} : deny('没能恢复');
  }

  Future<void> _recallHistory(ToolCall call) async {
    final result = await recallExerciseResult(
      onExerciseHistoryRequested,
      call.arguments,
    );
    // 他问了才查，结果要让教练说出来，休息和暂停里也一样。
    bridge.sendToolResult(call.callId, result, respond: true);
  }

  Future<void> _saveMemory(ToolCall call, String kind, String text) async {
    var ok = false;
    try {
      ok = await onMemoryRequested!(kind, text);
    } catch (_) {
      ok = false;
    }
    bridge.sendToolResult(
      call.callId,
      ok ? {'ok': true} : {'ok': false, 'reason': '没有保存成功'},
      // 成功不打断训练；失败且教练可以说话时才让它知道。
      respond: !ok && _speechAllowed,
    );
  }

  /// 记账型工具成功时不让教练再开口；失败或需要告诉用户结果时才说。
  bool _toolNeedsReply(String tool, Map<String, Object?> result) {
    // end_session 成功后页面会让教练说结束语（sayFarewell），不再另说一句，
    // 否则她会先回一句工具结果、再说一遍道别。被拒绝（还没得到确认）时仍要开口去问他。
    // Live 的准备确认已经直接交还前台并返回。其他桥由页面发起倒数，不再要一条回复。
    const silentWhenOk = {
      'adjust_weight',
      'end_session',
      'confirm_ready',
      'start_set',
      'skip_action',
    };
    if (silentWhenOk.contains(tool) && result['ok'] == true) return false;
    const replyEvenWhenPausedOrResting = {
      'get_current_workout',
      'set_rep_count_preference',
      'pause',
      'resume',
      'extend_rest',
      'dispute_error',
    };
    if (result['ok'] == true && replyEvenWhenPausedOrResting.contains(tool)) {
      return !_safetyActive &&
          machine.state != TrainingState.prepareCountdown &&
          machine.state != TrainingState.completed;
    }
    // 没做成的要让他知道，哪怕是在休息或暂停里：他是开口让你做的，不是你主动说话。
    if (result['ok'] != true) return true;
    return _speechAllowed;
  }

  /// 休息、强制暂停、结束后教练不主动说话。
  bool get _speechAllowed => machine.state.coachMaySpeakUnprompted;

  /// 结束静音。Live 在演示、摆机位、组中、休息和暂停原生接话；
  /// 准备确认与倒数保留流程闸门，旧协议按原有的意图模式处理。
  void _applyListenMode(TrainingState s) {
    final mode = switch (s) {
      _ when _farewellSent => ListenMode.muted,
      TrainingState.completed || TrainingState.resting => ListenMode.muted,
      // 示范页教练要开场介绍动作：只听意图，她自己要说的话照常出声。
      TrainingState.prepareDemo => ListenMode.intentOnly,
      TrainingState.prepareCountdown => ListenMode.countdown,
      TrainingState.prepareCameraGuide ||
      TrainingState.forcedPause => ListenMode.intentOnly,
      _ => ListenMode.full,
    };
    _listenMode = mode;
    bridge.setListenMode(mode);
  }

  Future<void> dispose() async {
    _releaseData();
    _dataEpoch++;
    orchestrator.discardPendingCues();
    invalidateReadyTurn();
    machine.removeListener(_onTransition);
    _awayTimer?.cancel();
    _finishFarewell();
    await _events.cancel();
    await _awake.release();
  }
}
