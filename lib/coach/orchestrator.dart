import 'dart:async';

import '../utils/lina_log.dart';
import '../voice/live/live_bridge.dart';
import 'action_coverage.dart';
import 'coach_config.dart';
import 'cue_scheduler.dart';
import 'observation_builder.dart';
import 'perception_event.dart';
import 'set_stats.dart';
import 'training_state.dart';
import 'training_state_machine.dart';

/// 编排器：把感知事件变成观察，只在边界内给教练开口机会。
///
/// 代码只管：8 状态单轨、纠错闸门、开口时机、报数以系统为准。
/// 说不说、说什么交给教练（提示词）；日志绝不进入观察内容。
class Orchestrator {
  Orchestrator({
    required this.bridge,
    required this.machine,
    this.config = const CoachConfig(),
    this.builder = const ObservationBuilder(),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final LiveBridge bridge;
  final TrainingStateMachine machine;
  final CoachConfig config;
  final ObservationBuilder builder;
  final DateTime Function() _clock;

  late SetStats stats = _newStats();
  int setIndex = 1;
  int targetReps = 12;
  double? weightKg;

  /// 系统数出的次数。报数以它为准。
  int repCount = 0;

  /// 当前动作的成长档案，换动作时由页面更新。
  String? growth;

  final List<String> _recent = [];

  /// 已被闸门丢弃的动作错误数，用于日志和验收。
  int droppedFormErrors = 0;

  /// 合并 SDK 同一批结果；下一个微任务提交，不等待计数。
  final List<FormErrorEvent> _pendingCorrections = [];

  /// 收尾可能抢在纠错回复前，保留最近提交的事实供收尾使用。
  List<FormErrorEvent> _lastSubmittedCorrections = const [];
  DateTime? _submittedAt;

  /// 这个动作形态检测能到什么程度，由教练运行时按动作 id 设置。
  ActionCoverage coverage = ActionCoverage.live;

  /// 这个动作的要领（一条一句），组中带教用。
  List<String> keyPoints = const [];

  late final CueScheduler _cues = CueScheduler(minGapReps: config.minGapReps);

  /// 每种错误上次让她开口的时间：同一种错误隔一会儿再提，不连环催。
  final Map<String, DateTime> _errorSpokenAt = {};
  int _setEpoch = 0;

  /// 等待同一项后续正式 PASS 的问题和次数。
  final Map<String, int> _lastIssueRep = {};

  /// 在顶点播报前就已确认改正的项（repIndex -> ruleLabel），供 CueScheduler 走 fixed 正向反馈。
  final Map<int, String> _recoveredByRep = {};

  /// 正在等待异步腕部模型（最长 300ms）补齐裁决的次数，避免先夸“没错”紧接着报塌腕。
  final Set<int> _wristPendingReps = {};

  /// 用户明确说「我没犯这个错」的那些问题。这一组里不再提，只记着他不认。
  final Set<String> _disputed = {};

  /// 他不认这个问题：本组后面不再提，已经排着要说的也撤掉。
  /// [name] 是他说的名字（可能不是完整标签），按包含关系对上已出现过的标签；
  /// 对不上就按原话记。返回实际记下的标签。
  String dispute(String name) {
    final n = name.trim();
    String label = n;
    for (final k in stats.errors.keys) {
      if (k.contains(n) || n.contains(k)) {
        label = k;
        break;
      }
    }
    _disputed.add(label);
    stats.dispute(label);
    _pendingCorrections.removeWhere((e) => e.errorType == label);
    linaLog('coach', '用户反驳：$label，本组不再提');
    return label;
  }

  /// 最近一条感知事件（错误或正面反馈），给提示词变量 {latest_event} 用。
  String? _latestEvent;

  /// 连续做对的次数：出现错误清零，干净的一次加一。
  int _consecutiveCorrect = 0;

  SetStats _newStats() => SetStats();

  String? get latestEvent => _latestEvent;

  int get consecutiveCorrect => _consecutiveCorrect;

  /// 当前状态的一句话说明，给观察与重连快照用。只陈述事实。
  String get stageHint => switch (machine.state) {
    TrainingState.prepareDemo => '正在看动作演示，未开始检测',
    TrainingState.prepareCameraGuide => '正在摆放手机机位，未开始检测',
    TrainingState.prepareReadyCheck => '机位已确认，等他回答准备好了吗',
    TrainingState.prepareCountdown => '正在倒数3、2、1，马上开始',
    TrainingState.guiding => '正在做这一组，检测进行中',
    TrainingState.resting => '组间休息中，不做纠正',
    TrainingState.forcedPause => '这一组已暂停，等他选再试、跳过或结束',
    TrainingState.completed => '训练已结束',
  };

  /// 记录教练说过的话，观察里会带最近几句，帮助教练换说法。
  void noteCoachUtterance(String text) {
    _recent.add(text);
    while (_recent.length > config.recentUtterances) {
      _recent.removeAt(0);
    }
  }

  /// 开始一组。
  ///
  /// [continuing]：强制暂停后接着做同一组。前面做过的次数的错误和用时还属于这一组，
  /// 不能清掉，否则组末告诉教练“完成12次”却只列得出后几次。
  void startSet({
    required int targetReps,
    double? weightKg,
    bool continuing = false,
  }) {
    this.targetReps = targetReps;
    this.weightKg = weightKg ?? this.weightKg;
    repCount = 0;
    discardPendingCues();
    if (!continuing) {
      stats = _newStats();
      _errorSpokenAt.clear();
    }
    _consecutiveCorrect = 0;
    _lastIssueRep.clear();
    _recoveredByRep.clear();
    _latestEvent = null;
    _disputed.clear();
    _cues.reset();
  }

  /// 离开指导或销毁会话时，旧组的定时器、待说的纠错与迟到的播放回执都失效。
  void discardPendingCues() {
    _setEpoch++;
    _holdTimer?.cancel();
    _holdTimer = null;
    _heldPeak = null;
    _heldImprovements.clear();
    _recoveredByRep.clear();
    _wristPendingReps.clear();
    _pendingCorrections.clear();
    _lastSubmittedCorrections = const [];
  }

  /// 换了一个新动作：上一个动作报的重量不带到这个动作的组里。
  void resetForNewExercise() {
    weightKg = null;
  }

  /// 感知事件入口。
  void onPerception(PerceptionEvent e) {
    switch (e) {
      case FormErrorEvent():
        _onFormError(e);
      case RepPhaseEvent():
        _onRepPhase(e);
      case RulePassEvent():
        if (!machine.state.acceptsFormErrors) return;
        stats.evaluatedReps.add(e.repIndex);
        final issue = _lastIssueRep[e.ruleLabel];
        if (issue == null ||
            issue >= e.repIndex ||
            _disputed.contains(e.ruleLabel)) {
          return;
        }
        _lastIssueRep.remove(e.ruleLabel);
        final fact = '第${e.repIndex}次，刚才的「${e.ruleLabel}」这项通过了检查';
        if (_heldPeak?.repIndex == e.repIndex) {
          // SDK 的正式判定和结束事件常在同一帧。合进那一次的观察，
          // 免得刚告诉她“改正了”，下一条普通报数又指示她“别再提”。
          _heldImprovements.add(fact);
          return;
        }
        if (e.repIndex > repCount) {
          // 改正信号早于该次顶点到达：记下交给本次 CueScheduler 的 recoveredFrom 正反馈。
          _recoveredByRep[e.repIndex] = e.ruleLabel;
          return;
        }
        _latestEvent = fact;
        bridge.sendObservation(
          '[观察] 第$setIndex组，$_latestEvent。只对这项变化给反馈，不推断整个动作都标准。',
          respond: true,
          priority: ObservationPriority.coaching,
          expiresAt: _clock().add(config.errorObservationTtl),
        );
      case PersonEvent():
        break; // 检测不到人在页面侧处理
      case ViewQualityEvent():
        break; // 低置信提示与纠错暂停由 CoachSession 处理（§8）
    }
  }

  /// 纠错闸门：只有 guiding 才记录动作错误，其他状态直接丢弃并计数。
  /// resting 不做纠正；准备阶段根本不开检测。
  void _onFormError(FormErrorEvent e) {
    final where = e.side == null ? '' : '（${e.side}）';
    if (!machine.state.acceptsFormErrors) {
      droppedFormErrors++;
      linaLog(
        'coach',
        '纠错丢弃：${e.errorType}$where 第${e.repIndex}次，状态 ${machine.state.name} 不收',
      );
      return;
    }
    stats.addError(e.errorType, e.repIndex, side: e.side);
    if (_disputed.contains(e.errorType)) {
      // 他说过没犯：记录照留（复盘要看），但不再拿它去打扰他。
      linaLog('coach', '纠错静音：${e.errorType} 第${e.repIndex}次，他已经反驳过');
      return;
    }
    if (e.repIndex > (_lastIssueRep[e.errorType] ?? 0)) {
      _lastIssueRep[e.errorType] = e.repIndex;
    }
    _consecutiveCorrect = 0;
    final side = switch (e.side) {
      'left' => '（左侧）',
      'right' => '（右侧）',
      _ => '',
    };
    _latestEvent = '第${e.repIndex}次出现${e.errorType}$side';
    final last = _errorSpokenAt[e.errorType];
    if (last != null && _clock().difference(last) < config.errorCooldown) {
      // 本次已有判定，只是不重复刚播的提醒，不必再等 verdictWait。
      _finishVerdictBatch(e.repIndex);
      return;
    }
    if (_pendingCorrections.any(
      (x) =>
          x.repIndex == e.repIndex &&
          x.errorType == e.errorType &&
          x.side == e.side,
    )) {
      return;
    }
    final first = _pendingCorrections.isEmpty;
    _pendingCorrections.add(e);
    if (first) scheduleMicrotask(_sendCorrections);
  }

  List<FormErrorEvent> _takeCorrections() {
    final errors = List<FormErrorEvent>.of(_pendingCorrections);
    _pendingCorrections.clear();
    return errors;
  }

  void _sendCorrections() {
    final errors = _takeCorrections();
    if (errors.isEmpty || !machine.state.acceptsFormErrors) return;
    _lastSubmittedCorrections = errors;
    final now = _clock();
    _submittedAt = now;
    final epoch = _setEpoch;
    String? improvement;
    if (errors.any((e) => e.repIndex == _heldPeak?.repIndex)) {
      improvement = _takeHeldImprovement();
      _holdTimer?.cancel();
      _holdTimer = null;
      _heldPeak = null;
    }
    linaLog(
      'coach',
      '纠错提交：第$setIndex组 ${errors.map((e) => '第${e.repIndex}次 ${e.errorType}').join('、')}',
    );
    bridge.sendObservation(
      builder.correction(setIndex: setIndex, errors: errors, improvement: improvement),
      respond: true,
      priority: ObservationPriority.coaching,
      onPlaybackStart: (_) {
        if (epoch != _setEpoch || !machine.state.acceptsFormErrors) return;
        for (final error in errors) {
          _errorSpokenAt[error.errorType] = _clock();
        }
      },
      maxOutputTokens: config.errorReplyTokens,
      expiresAt: now.add(config.errorObservationTtl),
    );
  }

  String? _errorAt(int rep) {
    for (final e in stats.errors.entries) {
      if (!e.value.disputed && e.value.reps.contains(rep)) return e.key;
    }
    return null;
  }

  void _onRepPhase(RepPhaseEvent e) {
    if (machine.state != TrainingState.guiding) return;
    switch (e.phase) {
      case RepPhase.peak:
        // 做到目标这一组就停了，不会有更多次；超出的只可能是识别的误差，不报。
        if (targetReps > 0 && e.repIndex > targetReps) return;
        // 这个编号已经给过教练了（恢复后重新对齐、迟到的确认）：不再报第二遍，
        // 同一个次数不会出现两次。
        if (e.repIndex <= repCount) return;
        if (_pendingCorrections.isNotEmpty && _pendingCorrections.every((c) => c.repIndex < e.repIndex)) {
          _sendCorrections();
        }
        repCount = e.repIndex;
        // 向心时长随顶点事件一起到（适配器在顶点算出来），要在报数前记下，
        // 这样本次的用时也在本次的观察里。
        final ms = e.concentricMs;
        if (ms != null) stats.addConcentric(e.repIndex, ms);
        _releaseHeldPeak(); // 上一次还压着没说（这一次已经到顶点了）：先交出去
        // 顶点只是这一次动作的最高点，纠错要等回位、SDK 确认这一次才出（常常晚 1~2 秒）。
        // 这时就说「这一次没问题 / 改对了」，紧跟着的纠错会推翻它（真机上连续几次先夸后报错）。
        // 还没有错误的一次先等确认；已有错误时由独立的纠错轮次说。
        if (_errorAt(e.repIndex) != null) return;
        if (config.verdictWait > Duration.zero) {
          _heldPeak = e;
          _holdTimer = Timer(config.verdictWait, _releaseHeldPeak);
          return;
        }
        _settlePeak(e);
      case RepPhase.end:
        // 这一次确认了，纠错（如果有）紧跟着在同一批里到：让它们先进来再交给教练。
        _finishVerdictBatch(e.repIndex);
        // SDK 确认这一次时，适配器带来被认下的那一次的发力时长。顶点是第一次翻转时报的，
        // 被拒绝的尝试可能占了它。这里只改记录，不再报一遍。
        final ms = e.concentricMs;
        if (ms != null && e.repIndex <= repCount) {
          stats.addConcentric(e.repIndex, ms);
        }
      case RepPhase.start:
        break;
    }
  }

  /// 压着没说的一次顶点（没有错误的那种），等纠错结果。
  RepPhaseEvent? _heldPeak;
  final List<String> _heldImprovements = [];
  Timer? _holdTimer;

  String? _takeHeldImprovement() {
    if (_heldImprovements.isEmpty) return null;
    final fact = _heldImprovements.join('；');
    _heldImprovements.clear();
    return fact;
  }

  /// 异步腕部模型尚未给出本次裁决时暂缓释放顶点观察（仍受 verdictWait 总超时兜底）。
  void deferPeakReleaseForWrist(int repIndex) {
    if (_heldPeak?.repIndex == repIndex) {
      _wristPendingReps.add(repIndex);
    }
  }

  /// 异步腕部模型裁决已到达（或 300ms 超时排空），恢复本次顶点观察的正常释放。
  void settlePendingWrist(int repIndex) {
    if (_wristPendingReps.remove(repIndex)) {
      _finishVerdictBatch(repIndex);
    }
  }

  void _finishVerdictBatch(int repIndex) {
    if (_wristPendingReps.contains(repIndex)) return;
    final held = _heldPeak;
    if (held == null || held.repIndex != repIndex) return;
    scheduleMicrotask(() {
      if (!_wristPendingReps.contains(repIndex) && identical(held, _heldPeak)) {
        _releaseHeldPeak();
      }
    });
  }

  void _releaseHeldPeak() {
    _holdTimer?.cancel();
    _holdTimer = null;
    final e = _heldPeak;
    if (e != null && _pendingCorrections.any((c) => c.repIndex == e.repIndex)) {
      _sendCorrections();
      return;
    }
    final improvement = _takeHeldImprovement();
    if (e == null) return;
    _heldPeak = null;
    if (machine.state != TrainingState.guiding) return;
    _settlePeak(e, improvement: improvement);
  }

  /// 记下这一次的结论（有没有检测到错误），再交给教练。
  void _settlePeak(RepPhaseEvent e, {String? improvement}) {
    if (_errorAt(e.repIndex) != null) {
      if (improvement != null) {
        _latestEvent = improvement;
        _announcePeak(e, improvement: improvement);
      }
      return;
    }
    switch (coverage) {
      case ActionCoverage.live:
        final assessed = stats.evaluatedReps.contains(e.repIndex);
        _consecutiveCorrect = assessed ? _consecutiveCorrect + 1 : 0;
        _latestEvent = assessed ? '第${e.repIndex}次完成，未检测到错误' : '第${e.repIndex}次完成，暂未收到有效评估';
      case ActionCoverage.postRep:
        _latestEvent = '第${e.repIndex}次完成，暂未收到纠错（纠错在动作结束后才出）';
      case ActionCoverage.none:
        _latestEvent = '第${e.repIndex}次完成（本动作没有形态检测）';
    }
    if (improvement != null) _latestEvent = improvement;
    _announcePeak(e, improvement: improvement);
  }

  /// 非纠错轮次只交代进度和带教要点。
  void _announcePeak(RepPhaseEvent e, {String? improvement}) {
    final recovered = _recoveredByRep.remove(e.repIndex);
    final cue = improvement == null && config.cuesEnabled
        ? _cues.next(
            repIndex: e.repIndex,
            targetReps: targetReps,
            consecutiveCorrect: _consecutiveCorrect,
            coverage: coverage,
            recoveredFrom: recovered,
            pace: stats.paceSeconds,
            keyPoints: keyPoints,
          )
        : null;
    final highlight = improvement != null || cue?.kind == 'fixed';
    bridge.sendObservation(
      builder.peak(
        setIndex: setIndex,
        repIndex: e.repIndex,
        targetReps: targetReps,
        stats: stats,
        recentUtterances: List.unmodifiable(_recent),
        improvement: improvement,
        coachingCue: cue?.text,
        coverageNote: coverageNote(coverage),
        growth: growth,
      ),
      respond: true,
      priority: highlight
          ? ObservationPriority.coaching
          : ObservationPriority.normal,
      maxOutputTokens: highlight
          ? config.errorReplyTokens
          : cue == null
          ? config.maxSetReplyTokens
          : config.cueReplyTokens,
      expiresAt: _clock().add(
        highlight
            ? config.errorObservationTtl
            : cue == null
            ? config.peakObservationTtl
            : config.cueObservationTtl,
      ),
    );
  }

  /// 一组结束：请教练一句收尾。状态迁移（guiding → resting）由页面的
  /// SessionFlow.finishSet 在收尾语音说完后执行，这里不动状态机。
  ///
  /// [reps] 是训练页屏幕上的次数（SDK 确认过的），以它为准告诉教练做了几次。
  void endSet({bool clean = false, int? reps}) {
    if (machine.state != TrainingState.guiding) return;
    // 最后一次还压着没说：收尾话本来就会讲这一组，不再单独说一句再被收尾打断
    // （高优先级撞高优先级会在回复刚创建时取消，真机上收尾话因此丢过）。
    final held = _heldPeak;
    final improvement = _takeHeldImprovement();
    _holdTimer?.cancel();
    _holdTimer = null;
    _heldPeak = null;
    if (held != null) {
      linaLog('coach', '第${held.repIndex}次压着没说，收尾话会带上，不单独说');
    }
    if (reps != null) {
      repCount = reps;
      // 屏幕上的次数是 SDK 确认过的。报过数但没被确认的那一次，用时和错误不属于这一组。
      stats.trimAfter(reps);
    }
    final now = _clock();
    final recent = [
      for (final e in _lastSubmittedCorrections)
        if (now.difference(_submittedAt!) <
            config.errorObservationTtl)
          e,
      ..._takeCorrections(),
    ].where((e) => e.repIndex <= repCount && !_disputed.contains(e.errorType));
    _lastSubmittedCorrections = const [];
    bridge.sendObservation(
      builder.setEnd(
        setIndex: setIndex,
        reps: repCount,
        stats: stats,
        targetReps: targetReps,
        weightKg: weightKg,
        growth: growth,
        clean: clean,
        improvement: held != null && held.repIndex <= repCount ? improvement : null,
        recentCorrections: recent,
      ),
      respond: true,
      priority: ObservationPriority.high,
    );
  }
}
