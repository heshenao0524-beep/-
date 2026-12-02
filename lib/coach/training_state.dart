/// 训练会话的 8 个状态（工程文档 §2，唯一权威）。
///
/// 单轨：页面渲染、检测闸门、教练开口边界全部由这一组状态决定，
/// 不再有独立的页面阶段枚举。
enum TrainingState {
  /// 播放动作演示视频 + 要点。不得开始检测。
  prepareDemo,

  /// 机位引导页。不得开始检测。
  prepareCameraGuide,

  /// 语音 + 文字询问“准备好了吗？”。
  prepareReadyCheck,

  /// 语音 + 大数字倒计时 3、2、1。倒计时期间不接受复杂指令。
  prepareCountdown,

  /// 实时检测与指导。唯一允许检测和纠错的状态；禁止渲染骨骼线。
  guiding,

  /// 组间休息倒计时。不纠错。
  resting,

  /// 强制暂停（连续错误达阈值，或用户主动暂停），等用户选择再试/跳过/结束。
  forcedPause,

  /// 训练结束。
  completed,
}

extension TrainingStateRules on TrainingState {
  /// 动作错误是否可以写入观察。仅 guiding（纠错闸门）。
  bool get acceptsFormErrors => this == TrainingState.guiding;

  /// 检测只允许在 guiding 运行；演示页、机位引导页不得开始检测。
  bool get detectionAllowed => this == TrainingState.guiding;

  /// 是否还有进行中的会话（安全意图、道别等用）。
  bool get hasSession => this != TrainingState.completed;

  /// 教练能否主动开口。休息、强制暂停、结束后不主动说话；
  /// 休息间隙每组最多 1 次轻量关心由编排器控制。
  bool get coachMaySpeakUnprompted => switch (this) {
    TrainingState.resting ||
    TrainingState.forcedPause ||
    TrainingState.completed => false,
    _ => true,
  };
}

/// 允许的状态转移（工程文档 §2 流转表）。不在表里的转移一律拒绝。
const Map<TrainingState, Set<TrainingState>> allowedTransitions = {
  // 演示视频结束/跳过 → 机位引导。
  TrainingState.prepareDemo: {
    TrainingState.prepareCameraGuide,
    TrainingState.completed,
  },
  // 确认/跳过 → 准备好了吗。
  TrainingState.prepareCameraGuide: {
    TrainingState.prepareReadyCheck,
    TrainingState.completed,
  },
  // 识别到确认意图 → 3-2-1 倒计时。
  TrainingState.prepareReadyCheck: {
    TrainingState.prepareDemo, // 用户跳过不支持带教的动作
    TrainingState.prepareCountdown,
    TrainingState.completed,
  },
  // 倒计时结束 → 实时指导。
  TrainingState.prepareCountdown: {
    TrainingState.prepareReadyCheck,
    TrainingState.guiding,
    TrainingState.completed,
  },
  // 一组完成→休息；连续错误达阈值/用户暂停→强制暂停；用户结束。
  TrainingState.guiding: {
    TrainingState.resting,
    TrainingState.forcedPause,
    TrainingState.completed,
  },
  // 下一组走倒计时；换动作回演示；结束。
  TrainingState.resting: {
    TrainingState.prepareReadyCheck,
    TrainingState.prepareDemo,
    TrainingState.completed,
  },
  // 再试→回指导或倒计时；跳过→下一动作演示或结束；结束。
  TrainingState.forcedPause: {
    TrainingState.guiding,
    TrainingState.prepareReadyCheck,
    TrainingState.prepareDemo,
    TrainingState.completed,
  },
  TrainingState.completed: {},
};