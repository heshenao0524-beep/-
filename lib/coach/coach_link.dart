/// 教练的连接状态，页面只用它决定显示什么。
enum CoachLink {
  /// 还没尝试连接。
  idle,

  /// 正在连接。
  connecting,

  /// 已连接，教练可以说话。
  ready,

  /// 网络断开，端侧继续计数和纠错，正在重连。
  reconnecting,

  /// 连不上或这个动作不支持教练。训练照常，但没有语音。
  unavailable,
}

extension CoachLinkText on CoachLink {
  /// 给用户看的短文案。idle 不显示。
  String? get label => switch (this) {
    CoachLink.idle => null,
    CoachLink.connecting => 'Lina 连接中…',
    CoachLink.ready => 'Lina 在线',
    CoachLink.reconnecting => '网络不太好，我在重连，计数不受影响',
    CoachLink.unavailable => 'Lina 不在线，计数和纠错照常',
  };

  bool get isWarning =>
      this == CoachLink.reconnecting || this == CoachLink.unavailable;
}

/// 当前动作教练认不出时的提示：Lina 不讲解这个动作，计数和纠错照常。
const kExerciseUnsupportedLabel = 'Lina 暂时没法讲解这个动作，计数和纠错照常';
