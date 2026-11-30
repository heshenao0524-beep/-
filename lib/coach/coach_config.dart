import '../models/v1/remote_app_config.dart';

/// 教练相关的可配置项。默认值见工程文档 §3.3，不要把数字散落在代码里。
/// 阈值默认值统一取自 §11 配置结构（RulesConfig），避免两处硬编码。
class CoachConfig {
  const CoachConfig({
    this.peakObservationTtl = const Duration(milliseconds: 1500),
    this.maxSetReplyTokens = 40,
    this.warningErrors = RulesConfig.defaultWarningErrors,
    this.forcePauseErrors = RulesConfig.defaultForcePauseErrors,
    this.recentUtterances = 5,
    this.lowConfidenceAfter = const Duration(seconds: 8),
  });

  /// 顶点观察超过这个时间还没开口就作废。
  final Duration peakObservationTtl;

  /// 组中一次回应最多生成多少 token：只防止她在组中长篇大论，正常的纠错加一句提醒
  /// 要放得下。
  final int maxSetReplyTokens;

  /// 连续错误达到这个次数：发一次预警观察，让教练语音预警（同一连续段只预警一次）。
  final int warningErrors;

  /// 连续错误达到这个次数：强制进入 forcedPause，不再由模型决定。
  final int forcePauseErrors;

  /// 观察里带的“教练最近说过的话”条数。
  final int recentUtterances;

  /// 关键点持续低置信超过这个时长（§8）：提示调整机位，暂停纠错但保留会话。
  /// 与 personLost（人不在画面）分开：这里人在，只是看不清。
  final Duration lowConfidenceAfter;
}