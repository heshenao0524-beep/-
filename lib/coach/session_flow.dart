import 'dart:async';

import 'package:flutter/foundation.dart';

import 'session_plan.dart';
import 'session_sync.dart';
import 'training_journal.dart';
import 'training_state.dart';
import 'training_state_machine.dart';

/// 训练流程控制器：动作列表、当前动作与组、休息倒计时、每组结果。
///
/// 状态的唯一来源是注入的 [TrainingStateMachine]（8 状态单轨），
/// 这里不再维护独立的页面阶段。页面按 [state] 渲染，监听本对象重建。
class SessionFlow extends ChangeNotifier {
  SessionFlow({
    required this.machine,
    required this.exercises,
    Duration Function()? clock,
    this.restExtension = const Duration(seconds: 30),
    SessionSync? sync,
  }) : assert(exercises.isNotEmpty, '至少要有一个动作'),
       sync = sync ?? SessionSync(),
       _clock = clock ?? _monotonic() {
    final old = this.sync.restored;
    if (old != null) {
      final s = journalSnapshot(old);
      _exerciseIndex = s.currentActionIndex;
      _setIndex = s.currentSet;
      _resumeFromRep = machine.state == TrainingState.forcedPause
          ? s.currentRep
          : 0;
      _hadSkip = journalEvents(old).any((e) => e['type'] == 'action_skipped');
      for (final e in committedSets(old)) {
        final i = e['action_index'] as int;
        _log.add((
          index: i,
          code: exercises[i].code,
          name: exercises[i].name,
          result: SetResult.fromRecord(e),
        ));
      }
    }
    machine.addListener(_onTransition);
    // 先登记本场稳定身份；语音与识别不等待磁盘或网络。
    unawaited(this.sync.begin(machine: machine, exercises: exercises));
  }

  /// 状态唯一来源。流程页与教练运行时共用同一个实例。
  final TrainingStateMachine machine;

  /// 快照持久化与上报（§4.3）。教练侧经 SessionSync.forMachine 找到同一实例。
  final SessionSync sync;

  final List<PlannedExercise> exercises;

  /// “再休息”一次加的时间。
  final Duration restExtension;

  final Duration Function() _clock;

  static Duration Function() _monotonic() {
    final w = Stopwatch()..start();
    return () => w.elapsed;
  }

  int _exerciseIndex = 0;
  int _setIndex = 1;
  final List<({int index, String code, String name, SetResult result})> _log =
      [];

  List<({int exerciseIndex, SetResult result})> get committed => [
    for (final e in _log) (exerciseIndex: e.index, result: e.result),
  ];
  bool _hadSkip = false;
  String? _endReason;
  String get endReason =>
      _endReason ??
      (_hadSkip
          ? 'skipped'
          : _log.isEmpty
          ? 'no_sets'
          : _log.length != exercises.fold<int>(0, (n, e) => n + e.sets) ||
                _log.any((s) => !s.result.completed)
          ? 'partial'
          : 'completed');
  Duration _restTotal = Duration.zero;
  Duration _restStartedAt = Duration.zero;

  /// 强制暂停时保存的当前进度，再试时从这里接着做。
  int _resumeFromRep = 0;

  TrainingState get state => machine.state;

  /// 当前休息是否留在训练画面（这一组做得好），否则是休息复盘页。
  bool get restInPlace => _restInPlace && state == TrainingState.resting;
  bool _restInPlace = false;
  int get exerciseIndex => _exerciseIndex;
  int get setIndex => _setIndex;
  PlannedExercise get exercise => exercises[_exerciseIndex];
  List<SetResult> get results =>
      List.unmodifiable([for (final e in _log) e.result]);
  int get resumeFromRep => _resumeFromRep;

  bool get isLastSetOfExercise => _setIndex >= exercise.sets;
  bool get isLastExercise => _exerciseIndex >= exercises.length - 1;
  bool get isLastOfAll => isLastSetOfExercise && isLastExercise;

  SetResult? get lastResult => _log.isEmpty ? null : _log.last.result;

  void _onTransition(TrainingState from, TrainingState to) {
    // 状态 / 动作 / 组变化都进本场快照；结束只封存，不删除待传事实。
    // 进倒计时 / 换动作演示：次数和连续错误归零，等新的一组开始再累计。
    final reset =
        to == TrainingState.prepareCountdown || to == TrainingState.prepareDemo;
    final changed =
        sync.snapshot.currentActionIndex != _exerciseIndex ||
        sync.snapshot.currentSet != _setIndex;
    if (changed) sync.attempt = 1;
    sync.updateProgress(
      state: to,
      actionIndex: _exerciseIndex,
      setIndex: _setIndex,
      rep: reset || changed ? 0 : null,
      consecutiveErrors: reset ? 0 : null,
    );
    if (to == TrainingState.completed) {
      unawaited(sync.complete(reason: endReason));
    }
    notifyListeners();
  }

  // ── 准备阶段（prepareDemo → prepareCameraGuide → prepareReadyCheck
  //    → prepareCountdown → guiding）──────────────────────────────

  /// 演示视频播完或用户跳过 → 机位引导。
  void demoFinished() => machine.tryGo(TrainingState.prepareCameraGuide);

  /// 机位确认或跳过 → 准备好了吗。
  void cameraConfirmed() => machine.tryGo(TrainingState.prepareReadyCheck);

  /// 用户确认准备好（语音 confirm_ready）→ 3-2-1 倒计时。
  void confirmReady() => machine.tryGo(TrainingState.prepareCountdown);

  /// 倒计时结束 → 实时指导。
  void countdownFinished() => machine.tryGo(TrainingState.guiding);

  // ── 做组与休息 ────────────────────────────────────────

  /// 一组结束：记录结果，进入休息。最后一组也先进休息页，按钮变成完成。
  ///
  /// [restInPlace]：这一组做得很好，不进休息复盘页，留在训练画面休息。
  void finishSet(SetResult result, {bool restInPlace = false}) {
    if (state != TrainingState.guiding && state != TrainingState.forcedPause) {
      return;
    }
    if (_log.any(
      (e) => e.index == _exerciseIndex && e.result.setIndex == _setIndex,
    )) {
      return;
    }
    if (result.reps > 0) {
      sync.reportEvent('set_committed', result.toRecord());
      _log.add((
        index: _exerciseIndex,
        code: exercise.code,
        name: exercise.name,
        result: result,
      ));
    }
    if (state == TrainingState.forcedPause) return;
    _resumeFromRep = 0;
    // 休息时长取计划值和教练在做组时建议的加量之和，不超过上限。
    var total = Duration(seconds: exercise.restSeconds) + _coachRestExtra;
    _restTotal = total > _maxRest ? _maxRest : total;
    _coachRestExtra = Duration.zero;
    _restInPlace = restInPlace && !isLastOfAll;
    _restStartedAt = _clock();
    machine.tryGo(TrainingState.resting);
  }

  /// 进入强制暂停：连续错误达阈值，或用户主动暂停（同一状态，见状态机注释）。
  void forcePause({required int atRep}) {
    if (state != TrainingState.guiding) return;
    sync.updateProgress(rep: atRep);
    _resumeFromRep = atRep;
    machine.tryGo(TrainingState.forcedPause);
  }

  /// 暂停页“再试”：回到指导，从暂停的次数接着做。
  void continueAfterForcedPause() {
    if (state != TrainingState.forcedPause) return;
    machine.tryGo(TrainingState.guiding);
  }

  /// 本组重来：从第 1 次重新走倒计时，不记入结果。
  void restartSet() {
    if (state != TrainingState.forcedPause) return;
    sync.reportEvent('attempt_restarted', {'reps': _resumeFromRep});
    sync.updateProgress(rep: 0);
    _resumeFromRep = 0;
    machine.tryGo(TrainingState.prepareReadyCheck);
  }

  /// 休息页“开始下一组 / 下一个动作”。已是最后一组时进入 completed。
  void next() {
    if (state != TrainingState.resting) return;
    if (isLastOfAll) {
      machine.tryGo(TrainingState.completed);
    } else if (isLastSetOfExercise) {
      _exerciseIndex++;
      _setIndex = 1;
      machine.tryGo(TrainingState.prepareDemo); // 换动作：回到演示页
    } else {
      _setIndex++;
      machine.tryGo(TrainingState.prepareReadyCheck);
    }
  }

  /// 跳过当前动作：下一个动作回演示页；没有下一个动作就结束。
  ///
  /// guiding 不能直达 prepareDemo（流转表），先经 forcedPause 中转；
  /// 两次转移同步完成，页面不会渲染中间状态。
  void skipAction() {
    if (state == TrainingState.guiding) {
      machine.tryGo(TrainingState.forcedPause);
    }
    if (state != TrainingState.resting &&
        state != TrainingState.forcedPause &&
        state != TrainingState.prepareReadyCheck) {
      return;
    }
    _hadSkip = true;
    sync.reportEvent('action_skipped', {'reps': sync.snapshot.currentRep});
    if (isLastExercise) {
      machine.tryGo(TrainingState.completed);
    } else {
      _exerciseIndex++;
      _setIndex = 1;
      machine.tryGo(TrainingState.prepareDemo);
    }
  }

  /// 提前结束训练。
  void finishEarly() {
    if (state == TrainingState.completed) return;
    _endReason = _log.isEmpty ? 'no_sets' : 'ended_early';
    machine.tryGo(TrainingState.completed);
  }

  // ── 休息倒计时 ────────────────────────────────────────

  Duration get restTotal => _restTotal;

  /// 剩余休息时间，到 0 为止。
  Duration get restRemaining {
    if (state != TrainingState.resting) return Duration.zero;
    final left = _restTotal - (_clock() - _restStartedAt);
    return left.isNegative ? Duration.zero : left;
  }

  bool get restOver =>
      state == TrainingState.resting && restRemaining == Duration.zero;

  /// “再休息 30 秒”。
  void extendRest() {
    if (state != TrainingState.resting) return;
    extendRestBy(restExtension.inSeconds);
  }

  /// “跳过休息”：倒计时直接归零，不自动开始下一组。
  void skipRest() {
    if (state != TrainingState.resting) return;
    _restTotal = _clock() - _restStartedAt;
    notifyListeners();
  }

  static const _maxRest = Duration(seconds: 600);

  /// 休息已经过去多久。
  Duration get _restElapsed => _clock() - _restStartedAt;

  /// 休息现在算到哪：总时长和已经过去的时间取大的。倒计时已经走完以后再加，
  /// 要从“现在”往后加，不能从早就过去的总时长上加，不然加了也还是 0。
  Duration get _restBase {
    final e = _restElapsed;
    return _restTotal > e ? _restTotal : e;
  }

  /// 他说“再给我半分钟”：在现在的休息上加 [seconds] 秒，教练不用知道现在是多少。
  /// 返回加完以后的休息总秒数；现在不在能加的状态返回 null。
  int? extendRestBy(int seconds) {
    final add = Duration(seconds: seconds.clamp(5, 300));
    if (state == TrainingState.resting) {
      final next = _restBase + add;
      _restTotal = next > _maxRest ? _maxRest : next;
      notifyListeners();
      return _restTotal.inSeconds;
    }
    if (state == TrainingState.guiding || state == TrainingState.forcedPause) {
      // 还没到休息（教练在做组时就建议了）：记下，休息开始时生效。
      _coachRestExtra += add;
      final total = Duration(seconds: exercise.restSeconds) + _coachRestExtra;
      return (total > _maxRest ? _maxRest : total).inSeconds;
    }
    return null;
  }

  /// 教练在休息开始前说要加的时间，休息开始时加上。
  Duration _coachRestExtra = Duration.zero;

  /// 休息倒计时每秒刷新用，不改变状态。
  void tick() {
    if (state == TrainingState.resting) notifyListeners();
  }

  @override
  void dispose() {
    machine.removeListener(_onTransition);
    // 解除登记；未完成的快照保留在本地，供下次启动恢复。
    sync.detach(machine);
    super.dispose();
  }
}
