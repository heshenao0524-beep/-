import 'dart:async';

import '../models/v1/session_snapshot.dart';
import '../utils/lina_log.dart';
import '../voice/live/live_bridge.dart';
import 'action_coverage.dart';
import 'coach_config.dart';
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

  // Set by the live training runtime. Keep counts, safety and review facts local.
  void Function(String fact, {required bool consider})? onMotionFact;

  SetStats stats = SetStats();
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

  /// 逐下报数优先采用当前组、当前场的明确要求，再回退到档案偏好。
  bool _savedEveryRepCount = false;
  bool? _sessionEveryRepCount;
  bool? _setEveryRepCount;

  bool get prefersEveryRepCount =>
      _setEveryRepCount ?? _sessionEveryRepCount ?? _savedEveryRepCount;
  set prefersEveryRepCount(bool value) => _savedEveryRepCount = value;

  void setRepCountPreference(bool everyRep, {required bool thisSetOnly}) {
    if (thisSetOnly) {
      _setEveryRepCount = everyRep;
    } else {
      _setEveryRepCount = null;
      _sessionEveryRepCount = everyRep;
    }
  }

  // 同一次、同项、同侧的重复检测不是新变化；不同次数不按时间压掉。
  final Set<(int, String, String?)> _seenErrors = {};
  DateTime? _lastTranscriptAt;

  /// 等待同一项后续正式 PASS 的问题和次数。
  final Map<String, int> _lastIssueRep = {};

  /// 先到的正式改善与同一次的顶点、错误或收尾一起交给模型。
  final Map<int, Set<String>> _improvementsByRep = {};

  /// 正在等待异步腕部模型（最长 300ms）补齐裁决的次数，避免先夸“没错”紧接着报塌腕。
  final Set<int> _wristPendingReps = {};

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
    stats.dispute(label);
    _pendingCorrections.removeWhere((e) => e.errorType == label);
    _latestFacts.remove(label);
    for (final facts in _improvementsByRep.values) {
      facts.remove(label);
    }
    _improvementsByRep.removeWhere((_, facts) => facts.isEmpty);
    linaLog('coach', '用户反驳：$label，本组不再提');
    return label;
  }

  /// 最近一条检测事实，供查询当前进度与重连快照使用。
  Map<String?, String> _latestFacts = {}; // 无标签的事实只说明进度。

  String? get latestEvent =>
      _latestFacts.isEmpty ? null : _latestFacts.values.join('；');

  /// The page's current snapshot is authoritative when a plan is attached.
  /// A standalone counter has no page snapshot and uses the detector count.
  ({int set, int? reps}) workoutProgress(SessionSnapshot? snapshot) => (
    set: snapshot?.currentSet ?? setIndex,
    reps: snapshot == null ? repCount : snapshot.recordedRep,
  );

  /// Delegation reads the workout as it stands; it cannot advance a rep,
  /// resume a set or register a preference on the user's behalf.
  String currentWorkoutFacts(
    String action, {
    required bool perceptionSuspended,
    SessionSnapshot? progress,
  }) {
    final (:set, :reps) = workoutProgress(progress);
    final stage = machine.state;
    final detecting = stage == TrainingState.guiding && !perceptionSuspended;
    final status = stage == TrainingState.guiding && perceptionSuspended
        ? '仍在这一组，当前未接收动作检测'
        : stageHint;
    return [
      '这是当前训练进度的只读查询结果，不代表已执行其他任务。只选和用户问题有关的事实，用自己的话回应。',
      '当前动作：$action。$status。',
      if (stage == TrainingState.guiding || stage == TrainingState.forcedPause)
        reps == null
            ? '第$set组，本组次数未记录。'
            : '第$set组，本组计数$reps次。',
      if (detecting && latestEvent != null) '最近一次检测反馈：$latestEvent。',
      ?coverageNote(coverage),
      '查历史或更改训练需另用相应工具；查不到就说明，不编造。',
    ].join(' ');
  }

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

  /// 转写是对话历史，不是当前动作的裁决，也不是扬声器播完的回执。
  void noteCoachUtterance(String text) {
    if (machine.state != TrainingState.guiding || text.trim().isEmpty) return;
    _lastTranscriptAt = _clock();
    _recent.add(text);
    while (_recent.length > config.recentUtterances) {
      _recent.removeAt(0);
    }
  }

  int? get _secondsSinceTranscript {
    final last = _lastTranscriptAt;
    if (last == null) return null;
    final elapsed = _clock().difference(last);
    return elapsed.isNegative ? null : elapsed.inSeconds;
  }

  /// 开始一组。
  ///
  /// [continuing]：强制暂停后接着做同一组。前面做过的次数的错误和用时还属于这一组，
  /// 不能清掉，否则组末告诉教练“完成12次”却只列得出后几次。
  void startSet({
    required int targetReps,
    double? weightKg,
    bool continuing = false,
    int startFrom = 0,
  }) {
    this.targetReps = targetReps;
    this.weightKg = weightKg ?? this.weightKg;
    repCount = startFrom;
    discardPendingCues();
    if (!continuing) {
      stats = SetStats();
      _seenErrors.clear();
      _lastIssueRep.clear();
      _recent.clear();
      _lastTranscriptAt = null;
      _setEveryRepCount = null;
    }
    _latestFacts.clear();
  }

  /// 离开指导或销毁会话时，旧组的定时器与待说的纠错都失效。
  void discardPendingCues() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _heldPeak = null;
    _improvementsByRep.clear();
    _wristPendingReps.clear();
    _pendingCorrections.clear();
    _lastSubmittedCorrections = const [];
  }

  /// 换了一个新动作：上一个动作报的重量不带到这个动作的组里。
  void resetForNewExercise() {
    weightKg = null;
  }

  /// 感知事件入口。
  void onPerception(PerceptionEvent e, {bool contextOnly = false}) {
    switch (e) {
      case FormErrorEvent():
        _onFormError(e, contextOnly: contextOnly);
      case RepPhaseEvent():
        _onRepPhase(e);
      case RulePassEvent():
        if (!machine.state.acceptsFormErrors) return;
        stats.evaluatedReps.add(e.repIndex);
        final issue = _lastIssueRep[e.ruleLabel];
        if (stats.isDisputed(e.ruleLabel)) return;
        if (issue == null) {
          onMotionFact?.call(
            '第${e.repIndex}次正式通过：未见${e.ruleLabel}（仅此项）',
            consider: false,
          );
          return;
        }
        if (issue >= e.repIndex) return;
        _lastIssueRep.remove(e.ruleLabel);
        if (onMotionFact case final publish?) {
          final fact = _pastImprovement(e.repIndex, e.ruleLabel);
          _latestFacts = {e.ruleLabel: fact};
          publish(fact, consider: true);
          return;
        }
        if (_heldPeak?.repIndex == e.repIndex ||
            (e.repIndex > repCount && _errorAt(e.repIndex) == null) ||
            _pendingCorrections.any((error) => error.repIndex == e.repIndex)) {
          (_improvementsByRep[e.repIndex] ??= {}).add(e.ruleLabel);
          return;
        }
        _latestFacts = {e.ruleLabel: _pastImprovement(e.repIndex, e.ruleLabel)};
        bridge.sendObservation(
          builder.rulePass(
            setIndex: setIndex,
            currentCount: repCount,
            event: e,
            recentUtterances: _recent,
            secondsSinceTranscript: _secondsSinceTranscript,
            last: targetReps > 0 && e.repIndex >= targetReps,
            everyRepCount: prefersEveryRepCount,
          ),
          respond: true,
          priority: ObservationPriority.coaching,
          maxOutputTokens: config.errorReplyTokens,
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
  void _onFormError(FormErrorEvent e, {required bool contextOnly}) {
    final where = e.side == null ? '' : '（${e.side}）';
    if (!machine.state.acceptsFormErrors) {
      droppedFormErrors++;
      linaLog(
        'coach',
        '纠错丢弃：${e.errorType}$where 第${e.repIndex}次，状态 ${machine.state.name} 不收',
      );
      return;
    }
    stats.addError(e.errorType, e.repIndex);
    if (stats.isDisputed(e.errorType)) {
      // 他说过没犯：记录照留（复盘要看），但不再拿它去打扰他。
      linaLog('coach', '纠错静音：${e.errorType} 第${e.repIndex}次，他已经反驳过');
      return;
    }
    if (!_seenErrors.add((e.repIndex, e.errorType, e.side))) return;
    if (e.repIndex > (_lastIssueRep[e.errorType] ?? 0)) {
      _lastIssueRep[e.errorType] = e.repIndex;
    }
    final side = switch (e.side) {
      'left' => '（左侧）',
      'right' => '（右侧）',
      _ => '',
    };
    _latestFacts = {e.errorType: '第${e.repIndex}次出现${e.errorType}$side'};
    if (onMotionFact case final publish?) {
      _lastSubmittedCorrections = [
        ..._lastSubmittedCorrections.where((prior) => prior.repIndex == e.repIndex),
        e,
      ];
      _submittedAt = _clock();
      publish('第${e.repIndex}次，${ObservationBuilder.correctionFact(e)}', consider: !contextOnly);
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
    final improvements = {
      for (final rep in errors.map((e) => e.repIndex).toSet())
        rep: ?_improvementsByRep.remove(rep),
    };
    if (errors.any((e) => e.repIndex == _heldPeak?.repIndex)) {
      _holdTimer?.cancel();
      _holdTimer = null;
      _heldPeak = null;
    }
    linaLog(
      'coach',
      '纠错提交：第$setIndex组 ${errors.map((e) => '第${e.repIndex}次 ${e.errorType}').join('、')}',
    );
    bridge.sendObservation(
      builder.correction(
        setIndex: setIndex,
        currentCount: repCount,
        errors: errors,
        stats: stats,
        improvements: improvements,
        recentUtterances: _recent,
        secondsSinceTranscript: _secondsSinceTranscript,
        everyRepCount: prefersEveryRepCount,
      ),
      respond: true,
      priority: ObservationPriority.coaching,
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
        repCount = e.repIndex;
        if (_pendingCorrections.isNotEmpty &&
            _pendingCorrections.every((c) => c.repIndex < e.repIndex)) {
          _sendCorrections();
        }
        // 向心时长随顶点事件一起到（适配器在顶点算出来），要在报数前记下，
        // 这样本次的用时也在本次的观察里。
        final ms = e.concentricMs;
        if (ms != null) stats.addConcentric(e.repIndex, ms);
        if (onMotionFact != null) return;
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
    }
  }

  /// 压着没说的一次顶点（没有错误的那种），等纠错结果。
  RepPhaseEvent? _heldPeak;
  Timer? _holdTimer;

  /// 暂停识别恢复对齐时清空挂起的腕部等待标记，防止半截动作残留旧编号。
  void clearPendingWrist() {
    _wristPendingReps.clear();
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
    if (e == null) return;
    _heldPeak = null;
    if (machine.state != TrainingState.guiding) return;
    _settlePeak(e);
  }

  /// 记下这一次的结论（有没有检测到错误），再交给教练。
  void _settlePeak(RepPhaseEvent e) {
    if (_errorAt(e.repIndex) != null) return;
    final progress = '第${e.repIndex}次完成';
    final improvements = _improvementsByRep.remove(e.repIndex);
    final improvement = improvements
        ?.map(ObservationBuilder.improvementFact)
        .join('；');
    _latestFacts = improvements == null
        ? {
            null: stats.hasDisputedErrorAt(e.repIndex)
                ? progress
                : switch (coverage) {
                    ActionCoverage.live =>
                      stats.evaluatedReps.contains(e.repIndex)
                          ? '$progress，未检测到错误'
                          : '$progress，暂未收到有效评估',
                    ActionCoverage.postRep => '$progress，暂未收到正式纠错',
                    ActionCoverage.none => '$progress（本动作没有形态检测）',
                  },
          }
        : {
            for (final label in improvements)
              label: _pastImprovement(e.repIndex, label),
          };
    final important = improvement != null;
    // 权限不是台词：空闲时可说也可不说。是否忙、观察是否过期由语音桥判断。
    bridge.sendObservation(
      builder.peak(
        setIndex: setIndex,
        repIndex: e.repIndex,
        currentCount: repCount,
        targetReps: targetReps,
        stats: stats,
        recentUtterances: _recent,
        secondsSinceTranscript: _secondsSinceTranscript,
        improvement: improvement,
        keyPoints: keyPoints,
        coverageNote: coverageNote(coverage),
        growth: growth,
        everyRepCount: prefersEveryRepCount,
      ),
      respond: true,
      priority: important
          ? ObservationPriority.coaching
          : ObservationPriority.normal,
      maxOutputTokens: important
          ? config.errorReplyTokens
          : config.maxSetReplyTokens,
      expiresAt: _clock().add(
        important ? config.errorObservationTtl : config.peakObservationTtl,
      ),
    );
  }

  // Unlike a live cue, a snapshot or summary may outlive this rep.
  static String _pastImprovement(int rep, String label) =>
      '第$rep次：${ObservationBuilder.improvementFact(label)}';

  /// 一组结束：请教练一句收尾。状态迁移（guiding → resting）由页面的
  /// SessionFlow.finishSet 在收尾语音说完后执行，这里不动状态机。
  ///
  /// [reps] 是训练页屏幕上的次数（SDK 确认过的），以它为准告诉教练做了几次。
  void endSet({bool clean = false, int? reps, bool announce = true}) {
    if (machine.state != TrainingState.guiding) return;
    // 最后一次还压着没说：收尾话本来就会讲这一组，不再单独说一句再被收尾打断
    // （高优先级撞高优先级会在回复刚创建时取消，真机上收尾话因此丢过）。
    final held = _heldPeak;
    final improvements = [
      for (final entry in _improvementsByRep.entries)
        if (entry.key <= (reps ?? repCount))
          for (final label in entry.value) _pastImprovement(entry.key, label),
    ];
    _improvementsByRep.clear();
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
        if (now.difference(_submittedAt!) < config.errorObservationTtl) e,
      ..._takeCorrections(),
    ].where((e) => e.repIndex <= repCount && !stats.isDisputed(e.errorType));
    _lastSubmittedCorrections = const [];
    if (!announce) return;
    bridge.sendObservation(
      builder.setEnd(
        setIndex: setIndex,
        reps: repCount,
        stats: stats,
        targetReps: targetReps,
        weightKg: weightKg,
        growth: growth,
        clean: clean,
        improvement: improvements.isEmpty ? null : improvements.join('；'),
        recentCorrections: recent,
      ),
      respond: true,
      priority: ObservationPriority.high,
    );
  }
}
