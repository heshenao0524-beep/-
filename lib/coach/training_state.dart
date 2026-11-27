/// 训练状态机的状态。对应方案 4.2 节。
enum TrainingState {
  noSession,
  opening,
  ready,
  countdown,
  inSet,
  setEnd,
  review,
  paused,
  personLost,
  closing,
}

/// 用户意图。只有当前状态开放的意图才会被执行。
enum UserIntent {
  startSet,
  pause,
  resume,
  endSet,
  startReview,
  reportWeight,
  correctCount,
  disputeError,
  swapExercise,
  finishTraining,
  safety,
  chat,
}

extension TrainingStateRules on TrainingState {
  /// 动作错误是否可以写入观察。只有 inSet 为 true（纠错闸门）。
  bool get acceptsFormErrors => this == TrainingState.inSet;

  /// 是否有语音会话（用于“安全”意图）。
  bool get hasSession =>
      this != TrainingState.noSession && this != TrainingState.closing;

  /// 复盘休息期间和暂停时教练不主动开口。
  bool get coachMaySpeakUnprompted => switch (this) {
    TrainingState.review ||
    TrainingState.paused ||
    TrainingState.noSession => false,
    _ => true,
  };

  /// 当前状态是否开放该意图。
  bool allows(UserIntent intent) {
    if (intent == UserIntent.safety) return hasSession;
    return switch (this) {
      TrainingState.noSession || TrainingState.closing => false,
      TrainingState.opening || TrainingState.personLost => true,
      TrainingState.ready => intent != UserIntent.resume,
      TrainingState.countdown =>
        intent == UserIntent.pause || intent == UserIntent.chat,
      TrainingState.inSet => intent != UserIntent.startSet,
      TrainingState.setEnd => const {
        UserIntent.pause,
        UserIntent.reportWeight,
        UserIntent.correctCount,
        UserIntent.disputeError,
        UserIntent.swapExercise,
        UserIntent.finishTraining,
        UserIntent.chat,
      }.contains(intent),
      TrainingState.review => const {
        UserIntent.startSet,
        UserIntent.pause,
        UserIntent.reportWeight,
        UserIntent.correctCount,
        UserIntent.disputeError,
        UserIntent.swapExercise,
        UserIntent.finishTraining,
      }.contains(intent),
      TrainingState.paused => const {
        UserIntent.resume,
        UserIntent.correctCount,
        UserIntent.finishTraining,
      }.contains(intent),
    };
  }
}

/// 允许的状态转移。不在表里的转移一律拒绝。
const Map<TrainingState, Set<TrainingState>> allowedTransitions = {
  TrainingState.noSession: {TrainingState.opening},
  TrainingState.opening: {
    TrainingState.ready,
    TrainingState.paused,
    TrainingState.closing,
  },
  TrainingState.ready: {
    TrainingState.countdown,
    TrainingState.paused,
    TrainingState.noSession, // 换动作：回到演示页
    TrainingState.closing,
  },
  TrainingState.countdown: {
    TrainingState.inSet,
    TrainingState.paused,
    TrainingState.ready,
  },
  TrainingState.inSet: {
    TrainingState.setEnd,
    TrainingState.paused,
    TrainingState.personLost,
    TrainingState.closing,
  },
  TrainingState.setEnd: {
    TrainingState.review,
    TrainingState.paused,
    TrainingState.closing,
  },
  TrainingState.review: {
    TrainingState.countdown,
    TrainingState.ready,
    TrainingState.noSession, // 下一个动作
    TrainingState.paused,
    TrainingState.closing,
  },
  TrainingState.paused: {
    // 恢复后回到暂停前的状态，由状态机记录，不在这里列全。
    TrainingState.ready,
    TrainingState.countdown,
    TrainingState.inSet,
    TrainingState.review,
    TrainingState.setEnd,
    TrainingState.closing,
  },
  TrainingState.personLost: {
    TrainingState.inSet,
    TrainingState.setEnd,
    TrainingState.paused,
    TrainingState.closing,
  },
  TrainingState.closing: {TrainingState.noSession},
};
