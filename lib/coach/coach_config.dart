/// 教练相关的可配置项。默认值见方案第 16 节，不要把数字散落在代码里。
class CoachConfig {
  const CoachConfig({
    this.peakObservationTtl = const Duration(milliseconds: 1500),
    this.maxSetReplyTokens = 40,
    this.errorReplyProtect = const Duration(seconds: 4),
    this.maxSilentReps = 3,
    this.finalReps = 3,
    this.personLostAfter = const Duration(seconds: 5),
    this.personLostReminderGap = const Duration(seconds: 10),
    this.idleInSetAfter = const Duration(seconds: 8),
    this.defaultRest = const Duration(seconds: 90),
    this.pausedAskAfter = const Duration(minutes: 10),
    this.reviewPerSetLimit = 1,
    this.recentUtterances = 5,
  });

  /// 顶点观察超过这个时间还没开口就作废。
  final Duration peakObservationTtl;

  /// 她正在讲一个动作问题时，接下来这么长时间里没有问题的几下不再要求开口：
  /// 新的开口请求会把正在说的话切掉，纠错说到一半被下一次报数打断。
  final Duration errorReplyProtect;

  /// 组中一次回应最多生成多少 token：只防止她在组中长篇大论，正常的纠错加一句提醒
  /// 要放得下。原来按 12 字 × 2 = 24 算，句子只能写成电报体。
  final int maxSetReplyTokens;

  /// 留白：没有错误、不在最后几次时，最多连着这么多次不让她开口，
  /// 之后给她一次开口的机会（报个数也行），免得整组一声不吭。
  final int maxSilentReps;

  /// 最后这么多次每次都给她开口的机会：真人教练在最后几次会跟上。
  final int finalReps;

  final Duration personLostAfter;
  final Duration personLostReminderGap;
  final Duration idleInSetAfter;
  final Duration defaultRest;

  final Duration pausedAskAfter;
  final int reviewPerSetLimit;

  /// 观察里带的“教练最近说过的话”条数。
  final int recentUtterances;
}
