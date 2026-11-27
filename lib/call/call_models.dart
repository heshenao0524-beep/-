/// 通话怎么开始的。
enum CallMode {
  /// 用户在对话页点电话按钮。Lina 简短问好，等用户开口。
  userInitiated,

  /// 训练前系统打来的提醒。Lina 先提醒训练。
  reminder,
}

/// 通话结束的原因，用于记录和决定要不要落回消息。
enum CallEndReason {
  /// 用户点挂断。
  userHangup,

  /// Lina 说完结束语后挂断（用户表示知道了）。
  coachEnded,

  /// 用户一直没说话，超过静默上限。
  silenceTimeout,

  /// 通话时间到上限（提醒来电 2 分钟）。
  durationLimit,

  /// 网络断开且重连失败。
  disconnected,

  /// 连接都没建立起来。
  connectFailed,
}

/// 通话中状态。
enum CallPhase {
  /// 正在连接。
  connecting,

  /// 通话中。
  active,

  /// Lina 在说结束语，说完就挂断。
  ending,

  /// 已结束。
  ended,
}

/// 通话时间和静默的限制。方案第 10 节与第 16 节的默认值，可配置。
class CallLimits {
  const CallLimits({
    this.userSilence = const Duration(minutes: 3),
    this.reminderSilence = const Duration(seconds: 8),
    this.reminderMax = const Duration(minutes: 2),
    this.farewellWait = const Duration(seconds: 6),
    this.hangUpPause = const Duration(seconds: 2),
  });

  /// 用户主动打的电话：这么久用户没说话就结束。
  final Duration userSilence;

  /// 提醒来电：这么久用户没说话就结束。
  final Duration reminderSilence;

  /// 提醒来电的总时长上限。用户主动打的不设上限（方案只定了静默上限）。
  final Duration reminderMax;

  /// 触发结束后，最多等 Lina 说多久结束语，到点直接挂断。
  final Duration farewellWait;

  /// 结束语说完后停多久再挂。真人说完“待会见”不会立刻挂断，秒挂显得很生硬。
  final Duration hangUpPause;

  Duration silenceFor(CallMode m) =>
      m == CallMode.reminder ? reminderSilence : userSilence;
}

/// 通话里用户同意的一项计划改动。挂断后才真正写入。
class PendingChange {
  const PendingChange({
    required this.kind,
    required this.summary,
    this.scheduleId,
    this.from,
    this.to,
    this.detail = const {},
  });

  /// 目前支持：`postpone`（推迟训练）。
  final String kind;

  /// 给用户看的一句话，如“今天 19:00 → 20:30”。落回对话框用。
  final String summary;

  final int? scheduleId;
  final DateTime? from;
  final DateTime? to;
  final Map<String, Object?> detail;
}

/// 挂断后一项改动的执行结果。
class AppliedChange {
  const AppliedChange({required this.change, required this.ok, this.reason});

  final PendingChange change;
  final bool ok;

  /// 失败原因（给用户看）。
  final String? reason;
}
