import 'action_coverage.dart';

/// 一条带教提示：什么时候该说、说什么意思。措辞由教练自己定，这里只给事实和方向。
class CoachingCue {
  const CoachingCue(this.kind, this.text);

  /// half / last3 / last / pace / fixed / good / point
  final String kind;
  final String text;
}

/// 组中按进度主动带教，不等出错、也不靠模型自觉。
///
/// 真人私教不会等你做错才开口：组前提要领，做到一半说一声，最后几次鼓劲，
/// 速度掉了提醒，改对了确认，一直做对就肯定。这些时刻都由本地算出来，
/// 每次最多一条、两条之间隔几次动作，免得变成话痨。
///
/// 这次动作有错误时不出提示：错误那一轮已经有内容，叠两件事用户听不清。
class CueScheduler {
  CueScheduler({this.minGapReps = 2});

  final int minGapReps;
  int _lastCueRep = -1000;
  final _fired = <String>{};
  int _pointIndex = 0;

  /// 新的一组：每组重新带一遍。
  void reset() {
    _lastCueRep = -1000;
    _fired.clear();
    _pointIndex = 0;
  }

  /// 这一次动作（[repIndex]）到顶点之后，该不该带一句。
  ///
  /// [consecutiveCorrect] 连续做对几次；[recoveredFrom] 上一次有错这一次没有时是
  /// 那个错的名字；[pace] 用力阶段最先和最近几次的平均用时（秒）；
  /// [keyPoints] 这个动作的要领，没有就不带要领。
  CoachingCue? next({
    required int repIndex,
    required int targetReps,
    required int consecutiveCorrect,
    required ActionCoverage coverage,
    String? recoveredFrom,
    ({double first, double last})? pace,
    List<String> keyPoints = const [],
  }) {
    final last = targetReps > 0 && repIndex >= targetReps;
    // 最后一次永远给机会；其余的按间隔来。
    if (!last && repIndex - _lastCueRep < minGapReps) return null;

    CoachingCue? cue;
    if (last) {
      cue = const CoachingCue('last', '这是最后一次，陪他稳稳做完就可以放下来歇了');
    } else if (targetReps >= 6 && repIndex == targetReps - 2) {
      cue = const CoachingCue('last3', '还剩最后 3 次，肌肉最酸的时候，像搭子一样陪他稳住节奏做完');
    } else if (recoveredFrom != null) {
      cue = CoachingCue('fixed', '刚才的「$recoveredFrom」这一次改过来了，及时具体夸他这一下改对了');
    } else if (pace != null &&
        pace.first > 0 &&
        pace.last > pace.first * 1.4 &&
        _fired.add('pace$repIndex')) {
      cue = CoachingCue(
        'pace',
        '发力阶段比开头慢了：${_s(pace.first)}秒到${_s(pace.last)}秒，胳膊可能开始发酸了，共情并陪他稳住，别挑刺',
      );
    } else if (targetReps >= 6 &&
        repIndex == targetReps ~/ 2 &&
        _fired.add('half')) {
      cue = CoachingCue('half', '这一组过半了（第$repIndex/$targetReps次），轻巧托他一把');
    } else if (coverage == ActionCoverage.live &&
        consecutiveCorrect >= 3 &&
        (consecutiveCorrect - 3) % 4 == 0 &&
        _fired.add('good$consecutiveCorrect')) {
      cue = CoachingCue(
        'good',
        '已经连续 $consecutiveCorrect 次动作很稳，实在地告诉他动作是对的、就照这个来',
      );
    } else if (keyPoints.isNotEmpty && repIndex >= 2 && repIndex % 3 == 2) {
      final p = keyPoints[_pointIndex % keyPoints.length];
      _pointIndex++;
      cue = CoachingCue('point', '动作要领可以提一下（用专业词配大白话身体动作说）：$p');
    }
    if (cue != null) _lastCueRep = repIndex;
    return cue;
  }

  static String _s(double v) => v.toStringAsFixed(1);
}
