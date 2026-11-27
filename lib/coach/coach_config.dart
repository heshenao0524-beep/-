/// 教练相关的可配置项。默认值见方案第 16 节，不要把数字散落在代码里。
class CoachConfig {
  const CoachConfig({
    this.peakObservationTtl = const Duration(milliseconds: 1500),
    this.maxSetReplyChars = 12,
    this.personLostAfter = const Duration(seconds: 5),
    this.personLostReminderGap = const Duration(seconds: 10),
    this.idleInSetAfter = const Duration(seconds: 8),
    this.defaultRest = const Duration(seconds: 90),
    this.fatigueRising = 0.25,
    this.fatigueHigh = 0.40,
    this.pausedAskAfter = const Duration(minutes: 10),
    this.reviewPerSetLimit = 1,
    this.recentUtterances = 5,
  });

  /// 顶点观察超过这个时间还没开口就作废。
  final Duration peakObservationTtl;

  /// 组中回应的汉字上限，换算成 max_output_tokens 时由桥接层处理。
  final int maxSetReplyChars;

  final Duration personLostAfter;
  final Duration personLostReminderGap;
  final Duration idleInSetAfter;
  final Duration defaultRest;

  /// 最近 3 次向心时长比本组前 3 次均值长多少算 rising / high。
  final double fatigueRising;
  final double fatigueHigh;

  final Duration pausedAskAfter;
  final int reviewPerSetLimit;

  /// 观察里带的“教练最近说过的话”条数。
  final int recentUtterances;
}
