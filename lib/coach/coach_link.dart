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
    CoachLink.connecting => '教练连接中…',
    CoachLink.ready => '教练在线',
    CoachLink.reconnecting => '网络较差，教练重连中，计数继续',
    CoachLink.unavailable => '教练不可用，计数和纠错继续',
  };

  bool get isWarning =>
      this == CoachLink.reconnecting || this == CoachLink.unavailable;
}
