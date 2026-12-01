import 'dart:typed_data';

/// 观察优先级：safety 不会被报数打断。
///
/// - safety：疼痛等安全提醒，立刻切断一切。
/// - high：该马上说的（回他的话、开场、收尾、暂停），可以切断正在说的话。
/// - coaching：做动作时的纠错 / 带教。比 normal 要紧，但**不切断**她正在说的话：
///   一句话没说完又被下一句切掉，用户只听到半截；排到这句说完再说，过期作废。
/// - normal：平常的报数，正在说就只进上下文。
///
/// 顺序即优先级（index 越小越高），不要随意调换。
enum ObservationPriority { safety, high, coaching, normal }

/// 收音模式：full 正常对话；intentOnly 只取转写不自动回复；muted 不收音。
enum ListenMode { full, intentOnly, muted }

/// 实时双工模型。
const defaultRealtimeModel = 'qwen-audio-3.1-realtime-flash';

/// Lina 的音色（服务端音色名）。为空时用服务端默认音色。
/// 构建时可用 `--dart-define=LINA_COACH_VOICE=<音色名>` 指定。
const coachVoiceDefault = String.fromEnvironment('LINA_COACH_VOICE');

/// 教练工具定义（JSON Schema 参数）。
class ToolDef {
  const ToolDef({
    required this.name,
    required this.description,
    this.parameters = const {'type': 'object', 'properties': {}},
  });

  final String name;
  final String description;
  final Map<String, Object?> parameters;
}

/// 模型发起的一次工具调用。
class ToolCall {
  const ToolCall({
    required this.callId,
    required this.name,
    required this.arguments,
  });

  final String callId;
  final String name;
  final Map<String, Object?> arguments;
}

/// 桥接层向外发出的事件。
sealed class BridgeEvent {
  const BridgeEvent();
}

class CoachAudioStart extends BridgeEvent {
  const CoachAudioStart(this.responseId);
  final String responseId;
}

class CoachAudioEnd extends BridgeEvent {
  const CoachAudioEnd(this.responseId);
  final String responseId;
}

/// 一条回复在服务端说完了（音频已全部交给播放器，手机上可能还在播）。
/// [audioMs] 是这条回复排进播放器的音频总时长，[text] 是它的文字。
/// 页面用它把倒数的数字对到语音上：字在哪个位置，数字就在音频的哪个位置出现。
class CoachReplyComplete extends BridgeEvent {
  const CoachReplyComplete(this.responseId, this.text, this.audioMs);
  final String responseId;
  final String text;
  final int audioMs;
}

class UserTranscript extends BridgeEvent {
  const UserTranscript(this.text);
  final String text;
}

class UserSpeechStart extends BridgeEvent {
  const UserSpeechStart();
}

/// 教练说话内容（转写增量合并后的整句）。
class CoachTranscript extends BridgeEvent {
  const CoachTranscript(this.responseId, this.text);
  final String responseId;
  final String text;
}

class ToolCallEvent extends BridgeEvent {
  const ToolCallEvent(this.call);
  final ToolCall call;
}

class Disconnected extends BridgeEvent {
  const Disconnected(this.reason);
  final String reason;
}

class Reconnected extends BridgeEvent {
  const Reconnected();
}

/// 检测到教练转写里出现系统内容，已取消当前回复。
class LeakDetected extends BridgeEvent {
  const LeakDetected(this.kind, this.responseId);
  final String kind;
  final String responseId;
}

/// 语音会话桥：训练页与通话页共用，封装具体的双工模型。
abstract interface class RealtimeBridge {
  Stream<BridgeEvent> get events;

  Future<void> connect({
    required String systemPrompt,
    required List<ToolDef> tools,
  });

  /// 发送一条观察。[respond] 为 true 时显式触发教练开口。
  /// [expiresAt] 之前仍没开口则作废（本地时间）。
  void sendObservation(
    String text, {
    required bool respond,
    ObservationPriority priority = ObservationPriority.normal,
    int? maxOutputTokens,
    DateTime? expiresAt,
  });

  /// 本地打断：清空播放、丢弃当前回复；服务端确认还在生成中才发一次 response.cancel。
  void cancelCurrentResponse();

  void setListenMode(ListenMode mode);

  /// 回传工具结果。[respond] 为 true 时让教练接着说一句（比如告诉用户结果）；
  /// 为 false 时只把结果写入上下文，教练保持安静。组中记偏好、记重量这类
  /// 记账型工具用 false，不能为此打断训练。
  void sendToolResult(
    String callId,
    Map<String, Object?> result, {
    bool respond = true,
  });

  /// 用新的提示词（含状态快照）新建会话并无缝替换。
  Future<void> rollover(String systemPrompt);

  /// 推送用户麦克风 PCM16 16kHz 单声道。
  void pushMicAudio(Uint8List pcm16);

  Future<void> close();
}
