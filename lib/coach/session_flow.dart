import 'package:flutter/foundation.dart';

import 'session_plan.dart';

/// 训练流程控制器：页面阶段、当前动作与组、休息倒计时、每组结果。
///
/// 只管“现在在哪一页、该显示什么”，不碰语音和感知。页面监听它重建。
class SessionFlow extends ChangeNotifier {
  SessionFlow({
    required this.exercises,
    Duration Function()? clock,
    this.restExtension = const Duration(seconds: 30),
  }) : assert(exercises.isNotEmpty, '至少要有一个动作'),
       _clock = clock ?? _monotonic();

  final List<PlannedExercise> exercises;

  /// “再休息”一次加的时间。
  final Duration restExtension;

  final Duration Function() _clock;

  static Duration Function() _monotonic() {
    final w = Stopwatch()..start();
    return () => w.elapsed;
  }

  SessionStage _stage = SessionStage.demo;
  int _exerciseIndex = 0;
  int _setIndex = 1;
  final List<SetResult> _results = [];

  Duration _restTotal = Duration.zero;
  Duration _restStartedAt = Duration.zero;
  Duration _restPaused = Duration.zero;

  /// 暂停页保存的当前进度，继续时从这里接着做。
  int _resumeFromRep = 0;

  SessionStage get stage => _stage;

  /// 当前休息是否留在训练画面（这一组做得好），否则是复盘页。
  bool get restInPlace => _restInPlace && _stage == SessionStage.rest;
  bool _restInPlace = false;
  int get exerciseIndex => _exerciseIndex;
  int get setIndex => _setIndex;
  PlannedExercise get exercise => exercises[_exerciseIndex];
  List<SetResult> get results => List.unmodifiable(_results);
  int get resumeFromRep => _resumeFromRep;

  bool get isLastSetOfExercise => _setIndex >= exercise.sets;
  bool get isLastExercise => _exerciseIndex >= exercises.length - 1;
  bool get isLastOfAll => isLastSetOfExercise && isLastExercise;

  SetResult? get lastResult => _results.isEmpty ? null : _results.last;

  // ── 页面阶段 ──────────────────────────────────────────

  /// 演示页点“看完了，摆放手机”：进入做组。
  void startFromDemo() {
    if (_stage != SessionStage.demo) return;
    _stage = SessionStage.inSet;
    notifyListeners();
  }

  /// 一组结束：记录结果，进入休息。最后一组也先进复盘页，按钮变成完成。
  ///
  /// [restInPlace]：这一组做得很好，不进复盘页，留在训练画面休息。
  /// 最后一组没有下一组可休息，总是进复盘页（有总结入口）。
  void finishSet(SetResult result, {bool restInPlace = false}) {
    if (_stage != SessionStage.inSet && _stage != SessionStage.forcedReview) {
      return;
    }
    _results.add(result);
    _resumeFromRep = 0;
    // 休息时长取计划值和教练建议值中较大的；教练在做组时建议的也算。
    final planned = Duration(seconds: exercise.restSeconds);
    var total = _coachRest != null && _coachRest! > planned
        ? _coachRest!
        : planned;
    total += _coachRestExtra; // 教练说“再加半分钟”：在这个基础上加
    _restTotal = total > _maxRest ? _maxRest : total;
    _coachRest = null;
    _coachRestExtra = Duration.zero;
    _restInPlace = restInPlace && !isLastOfAll;
    _restStartedAt = _clock();
    _restPaused = Duration.zero;
    _stage = SessionStage.rest;
    notifyListeners();
  }

  /// 教练强制复盘：停在当前次数，进入动作暂停页。
  void forceReview({required int atRep}) {
    if (_stage != SessionStage.inSet) return;
    _resumeFromRep = atRep;
    _stage = SessionStage.forcedReview;
    notifyListeners();
  }

  /// 暂停页“继续训练”：回到做组，从暂停的次数接着做。
  void resumeAfterForcedReview() {
    if (_stage != SessionStage.forcedReview) return;
    _stage = SessionStage.inSet;
    notifyListeners();
  }

  /// 暂停页“重新训练”：本组从第 1 次重来，不记入结果。
  void restartSet() {
    if (_stage != SessionStage.forcedReview) return;
    _resumeFromRep = 0;
    _stage = SessionStage.inSet;
    notifyListeners();
  }

  /// 休息页“开始下一组 / 下一个动作”。已是最后一组时进入 done。
  void next() {
    if (_stage != SessionStage.rest) return;
    if (isLastOfAll) {
      _stage = SessionStage.done;
    } else if (isLastSetOfExercise) {
      _exerciseIndex++;
      _setIndex = 1;
      _stage = SessionStage.demo; // 换动作：回到演示页，静音
    } else {
      _setIndex++;
      _stage = SessionStage.inSet;
    }
    notifyListeners();
  }

  /// 提前结束训练。
  void finishEarly() {
    if (_stage == SessionStage.done) return;
    _stage = SessionStage.done;
    notifyListeners();
  }

  // ── 休息倒计时 ────────────────────────────────────────

  Duration get restTotal => _restTotal;

  /// 剩余休息时间，到 0 为止。
  Duration get restRemaining {
    if (_stage != SessionStage.rest) return Duration.zero;
    final left = _restTotal - (_clock() - _restStartedAt - _restPaused);
    return left.isNegative ? Duration.zero : left;
  }

  bool get restOver =>
      _stage == SessionStage.rest && restRemaining == Duration.zero;

  /// “再休息 30 秒”。
  void extendRest() {
    if (_stage != SessionStage.rest) return;
    _restTotal += restExtension;
    notifyListeners();
  }

  /// “跳过休息”：倒计时直接归零，不自动开始下一组。
  void skipRest() {
    if (_stage != SessionStage.rest) return;
    _restTotal = _clock() - _restStartedAt - _restPaused;
    notifyListeners();
  }

  static const _maxRest = Duration(seconds: 600);

  /// 休息已经过去多久（暂停的不算）。
  Duration get _restElapsed => _clock() - _restStartedAt - _restPaused;

  /// 休息现在算到哪：总时长和已经过去的时间取大的。倒计时已经走完以后再加，
  /// 要从“现在”往后加，不能从早就过去的总时长上加，不然加了也还是 0。
  Duration get _restBase {
    final e = _restElapsed;
    return _restTotal > e ? _restTotal : e;
  }

  /// 教练建议多休息：把休息总时间设为 [seconds]（只加不减）。
  /// 返回实际生效的休息总秒数；没生效（比现在的短或一样）返回 null，让教练知道。
  int? setRestSeconds(int seconds) {
    final d = Duration(seconds: seconds.clamp(10, 600));
    if (_stage == SessionStage.rest) {
      if (d <= _restBase) return null;
      _restTotal = d;
      notifyListeners();
      return d.inSeconds;
    }
    // 还没到休息（教练在做组时就建议了）：记下，休息开始时生效。
    if (_stage == SessionStage.inSet || _stage == SessionStage.forcedReview) {
      final planned = Duration(seconds: exercise.restSeconds);
      final base = _coachRest != null && _coachRest! > planned
          ? _coachRest!
          : planned;
      if (d <= base + _coachRestExtra) return null;
      _coachRest = d;
      _coachRestExtra = Duration.zero; // 总时长直接定了，之前说的“再加”不再叠上去
      return d.inSeconds;
    }
    return null;
  }

  /// 他说“再给我半分钟”：在现在的休息上加 [seconds] 秒，教练不用知道现在是多少。
  /// 返回加完以后的休息总秒数；现在不在能加的阶段返回 null。
  int? extendRestBy(int seconds) {
    final add = Duration(seconds: seconds.clamp(5, 300));
    if (_stage == SessionStage.rest) {
      final next = _restBase + add;
      _restTotal = next > _maxRest ? _maxRest : next;
      notifyListeners();
      return _restTotal.inSeconds;
    }
    if (_stage == SessionStage.inSet || _stage == SessionStage.forcedReview) {
      _coachRestExtra += add;
      final planned = Duration(seconds: exercise.restSeconds);
      final base = _coachRest != null && _coachRest! > planned
          ? _coachRest!
          : planned;
      final total = base + _coachRestExtra;
      return (total > _maxRest ? _maxRest : total).inSeconds;
    }
    return null;
  }

  /// 教练在休息开始前说要加的时间，休息开始时加上。
  Duration _coachRestExtra = Duration.zero;

  /// 教练在休息开始前建议的休息时长。
  Duration? _coachRest;

  /// 休息倒计时每秒刷新用，不改变状态。
  void tick() {
    if (_stage == SessionStage.rest) notifyListeners();
  }
}
