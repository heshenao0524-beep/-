import 'dart:typed_data';

import 'live_endpoint.dart';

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
enum ListenMode {
  full,
  // Demo/camera/rest/pause: native Live answers directly; legacy bridges
  // retain the transcript-and-request fallback.
  intentOnly, readyTurn, muted,
  /// Same listening policy as intentOnly; the requested countdown can contain
  /// a beat of silence without becoming a new unsolicited reply.
  countdown;

  bool get intentOnlyInput => this == intentOnly || this == countdown;
}

/// 实时双工模型。
const defaultRealtimeModel = liveVoiceModel;

/// Lumi 的音色覆盖值。留空时 Live 用青柚，旧 Realtime 用服务端默认。
/// 构建时可覆盖，`default` 表示明确使用服务端默认音色。
const coachVoiceDefault = String.fromEnvironment('LINA_COACH_VOICE');

const linaLiveVoice = 'qingyou';

String? resolveCoachVoice(String? configured, {required bool isLive}) {
  final voice = configured?.trim();
  if (voice == null || voice == 'default') return null;
  if (voice.isNotEmpty) return voice;
  return isLive ? linaLiveVoice : null;
}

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

/// Terminal generation failure, deliberately separate from coach speech.
class CoachReplyFailed extends BridgeEvent {
  const CoachReplyFailed(this.responseId);
  final String responseId;
}

class UserTranscript extends BridgeEvent {
  const UserTranscript(this.text, {this.itemId});
  final String text;
  final String? itemId;
}

/// No reliable end of the user's ready turn; never confirms a start.
class ReadyInputUnclear extends BridgeEvent {
  const ReadyInputUnclear();
}

class UserSpeechStart extends BridgeEvent {
  const UserSpeechStart({this.itemId});
  final String? itemId;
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

/// Bridge is attempting its built-in reconnect; a supervisor must not race it.
class ReconnectStarted extends BridgeEvent {
  const ReconnectStarted();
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

/// 用在训练阶段边界，清掉上一组的话，不打断用户发起的问答。
abstract interface class TransientCueControl {
  /// A set has ended or paused: retire only its cues, not a user reply or safety alert.
  void discardTrainingCues();
}

/// Capability of the negotiated transport in the current training phase. A
/// foreground voice reply must not be requested again from its ASR transcript.
abstract interface class ForegroundTurnControl {
  bool get ownsSpokenTurns;
}

/// 语音会话桥：训练页与通话页共用。
abstract interface class RealtimeBridge {
  Stream<BridgeEvent> get events;

  Future<void> connect({
    required String systemPrompt,
    required List<ToolDef> tools,
  });

  /// 发送一条观察。[respond] 为 true 时显式触发教练开口。
  /// [fromPage] 指应用阶段变化，而非用户讲话；离开或重连不重播这条带教指令。
  /// [expiresAt] 之前仍没开口则作废（本地时间）。
  /// [onPlaybackStart] 只回传这条观察的播放回执和回复 ID，不代表扬声器实测。
  void sendObservation(
    String text, {
    required bool respond,
    bool fromPage = false,
    ObservationPriority priority = ObservationPriority.normal,
    int? maxOutputTokens,
    DateTime? expiresAt,
    void Function(String responseId)? onPlaybackStart,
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
