import '../voice/realtime/realtime_bridge.dart';
import 'coach_config.dart';
import 'observation_builder.dart';
import 'perception_event.dart';
import 'set_stats.dart';
import 'training_state.dart';
import 'training_state_machine.dart';

/// 编排器：把感知事件变成观察，只在边界内给教练开口机会。
///
/// 代码只管：状态机、纠错闸门、开口时机、报数以系统为准。
/// 说不说、说什么交给教练（提示词）。
class Orchestrator {
  Orchestrator({
    required this.bridge,
    required this.machine,
    this.config = const CoachConfig(),
    this.builder = const ObservationBuilder(),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final RealtimeBridge bridge;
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

  /// 作废的过期报数数。
  int expiredCounts = 0;

  String? _currentError;
  String? _currentErrorSide;
  String? _pendingError;

  SetStats _newStats() => SetStats();

  /// 记录教练说过的话，观察里会带最近几句，帮助教练换说法。
  void noteCoachUtterance(String text) {
    _recent.add(text);
    while (_recent.length > config.recentUtterances) {
      _recent.removeAt(0);
    }
  }

  ///
  /// [continuing]：强制复盘后接着做同一组。前面做过的次数的错误和用时还属于这一组，
  /// 不能清掉，否则组末告诉教练“完成12次”却只列得出后几次。
  void startSet({
    required int targetReps,
    double? weightKg,
    bool continuing = false,
  }) {
    this.targetReps = targetReps;
    this.weightKg = weightKg ?? this.weightKg;
    repCount = 0;
    if (!continuing) stats = _newStats();
    _currentError = _currentErrorSide = _pendingError = null;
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
      case PersonEvent():
        break; // 检测不到人在 M4 处理
    }
  }

  /// 纠错闸门：只有 inSet 才记录动作错误，其他状态直接丢弃并计数。
  void _onFormError(FormErrorEvent e) {
    if (!machine.state.acceptsFormErrors) {
      droppedFormErrors++;
      return;
    }
    // 用户对这个错误提过异议后，只在高置信度时才写入。
    if (stats.isDisputed(e.errorType) && e.confidence < 0.9) {
      droppedFormErrors++;
      return;
    }
    stats.addError(e.errorType, e.repIndex, side: e.side);
    if (e.repIndex > repCount) {
      // 这次动作的顶点还没到：写入本次观察。
      _currentError = e.errorType;
      _currentErrorSide = e.side;
    } else {
      // 顶点已经报过数：并入下一次动作的观察，写作“上一次”。
      _pendingError = e.errorType;
    }
  }

  void _onRepPhase(RepPhaseEvent e) {
    if (machine.state != TrainingState.inSet) return;
    switch (e.phase) {
      case RepPhase.peak:
        // 做到目标这一组就停了，不会有更多次；超出的只可能是识别的误差，不报。
        if (targetReps > 0 && e.repIndex > targetReps) return;
        // 这个编号已经给过教练了（恢复后重新对齐、迟到的确认）：不再报第二遍，
        // 同一个次数不会出现两次。
        if (e.repIndex <= repCount) return;
        repCount = e.repIndex;
        // 向心时长随顶点事件一起到（适配器在顶点算出来），要在报数前记下，
        // 这样本次的用时也在本次的观察里。
        final ms = e.concentricMs;
        if (ms != null) stats.addConcentric(e.repIndex, ms);
        _announcePeak(e);
      case RepPhase.end:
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

  /// 每一下动作都把事实交给她，并给她一个回合：说不说、说什么由她自己判断。
  /// 代码不替她定“第几下开口”“安静几下”。通道上只做一件事：她一句话还没说完，
  /// 新的一下不去切断它（见 VoiceSlot），这一下的事实照样进了上下文。
  void _announcePeak(RepPhaseEvent e) {
    final text = builder.peak(
      setIndex: setIndex,
      repIndex: e.repIndex,
      targetReps: targetReps,
      stats: stats,
      recentUtterances: List.unmodifiable(_recent),
      currentError: _currentError,
      currentErrorSide: _currentErrorSide,
      pendingError: _pendingError,
      growth: growth,
    );
    _currentError = _currentErrorSide = _pendingError = null;
    bridge.sendObservation(
      text,
      respond: true,
      priority: ObservationPriority.normal,
      maxOutputTokens: config.maxSetReplyTokens,
      expiresAt: _clock().add(config.peakObservationTtl),
    );
  }

  /// 他说数错了：以他说的为准。之后的报数从 [n]+1 接着，多出来的用时和错误也去掉。
  void correctCount(int n) {
    repCount = n;
    stats.trimAfter(n);
    _currentError = _currentErrorSide = _pendingError = null;
  }

  /// 一组结束：通知教练一句收尾，并进入 setEnd。
  ///
  /// [reps] 是训练页屏幕上的次数（SDK 确认过的），以它为准告诉教练做了几次。
  void endSet({bool clean = false, int? reps}) {
    if (!machine.tryGo(TrainingState.setEnd)) return;
    if (reps != null) {
      repCount = reps;
      // 屏幕上的次数是 SDK 确认过的。报过数但没被确认的那一次，用时和错误不属于这一组。
      stats.trimAfter(reps);
    }
    bridge.sendObservation(
      builder.setEnd(
        setIndex: setIndex,
        reps: repCount,
        stats: stats,
        targetReps: targetReps,
        weightKg: weightKg,
        growth: growth,
        clean: clean,
      ),
      respond: true,
      priority: ObservationPriority.high,
    );
  }
}
