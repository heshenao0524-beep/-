import '../models/v1/remote_app_config.dart';

/// 教练相关的可配置项。默认值见工程文档 §3.3，不要把数字散落在代码里。
/// 阈值默认值统一取自 §11 配置结构（RulesConfig），避免两处硬编码。
class CoachConfig {
  const CoachConfig({
    this.verdictWait = Duration.zero,
    this.awayConfirm = const Duration(seconds: 2),
    this.awayGrace = const Duration(seconds: 5),
    this.peakObservationTtl = const Duration(milliseconds: 1500),
    this.maxSetReplyTokens = 40,
    this.warningErrors = RulesConfig.defaultWarningErrors,
    this.forcePauseErrors = RulesConfig.defaultForcePauseErrors,
    this.recentUtterances = 5,
    this.lowConfidenceAfter = const Duration(seconds: 8),
    this.errorObservationTtl = const Duration(seconds: 4),
    this.errorReplyTokens = 70,
    this.errorCooldown = const Duration(milliseconds: 3200),
    this.cueReplyTokens = 50,
    this.cueObservationTtl = const Duration(milliseconds: 2500),
    this.cuesEnabled = true,
    this.minGapReps = 2,
  });

  /// 没有错误的一次动作，到顶点后最多等这么久（等这一次确认、纠错出来）再让教练开口，
  /// 免得夸了「做对了」才收到错误。零 = 顶点当场就说（单元测试默认；真机见 [CoachRuntime]）。
  final Duration verdictWait;

  /// 他离开画面后要持续不在这么久，才让教练提醒（检测一抖就丢人，倒数刚结束他还在走过去）。
  final Duration awayConfirm;

  /// 开组头这几秒不提醒「人出画面」。
  final Duration awayGrace;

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

  /// 带着错误的那一轮：比普通报数宽松。报数晚一两秒就没意义了，纠错不是，
  /// 动作做完两秒才说「手腕别塌」照样有用；上限也放宽，纠错一句话要说得完整。
  final Duration errorObservationTtl;
  final int errorReplyTokens;

  /// 同一种错误两次开口之间至少隔这么久。她说完一遍，用户来不及改，下一次再说就是催。
  final Duration errorCooldown;

  /// 带教提示（过半、最后三个、要领、速度、肯定）那一轮的回复上限。
  final int cueReplyTokens;

  /// 带教提示那一轮的有效期：比报数长一点，但不像纠错那样要等。
  final Duration cueObservationTtl;

  /// 本地带教调度开关：组中按进度主动带教，不等出错、也不靠模型自觉。
  final bool cuesEnabled;

  /// 两次带教提示之间至少隔几次动作（最后一次不受限）。
  final int minGapReps;

  /// 关键点持续低置信超过这个时长（§8）：提示调整机位，暂停纠错但保留会话。
  /// 与 personLost（人不在画面）分开：这里人在，只是看不清。
  final Duration lowConfidenceAfter;
}