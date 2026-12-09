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

/// 收音模式：full 正常对话；intentOnly 演示/机位/休息/暂停下的原生 Live 对话；
/// 准备阶段与用户在同一条 full 双工会话中交谈；muted 不收音。
enum ListenMode {
  full,
  intentOnly,
  muted,

  /// Same listening policy as intentOnly; the requested countdown can contain
  /// a beat of silence without becoming a new unsolicited reply.
  countdown;

  bool get intentOnlyInput => this == intentOnly || this == countdown;
}

/// 默认千问 Live 语音服务模型（`qwen-audio-3.1-live`）。
const defaultLiveModel = liveGatewayModel;

/// All Lumi sessions negotiate this explicit speaker. No entry-specific or
/// provider-default fallback, including reconnects and instruction updates.
const linaLiveVoice = 'qingyou';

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

/// 本地桥已收束这段输出并将其音频提交给播放器，手机上可能还在播。
/// 不代表网关通知模型已生成完，也不代表用户已经听完。
/// [audioMs] 是这条回复排进播放器的音频总时长，[text] 是它的文字。
/// 页面用它把倒数的数字对到语音上：字在哪个位置，数字就在音频的哪个位置出现。
class CoachReplyComplete extends BridgeEvent {
  const CoachReplyComplete(this.responseId, this.text, this.audioMs);
  final String responseId;
  final String text;
  final int audioMs;
}

/// A dated Live countdown subtitle whose matching PCM has reached the sink.
class CoachCountdownProgress extends BridgeEvent {
  const CoachCountdownProgress(this.responseId, this.text, this.offsetMs);
  final String responseId, text;
  final int offsetMs;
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

/// 用在训练阶段边界，清掉上一组或上一页的话，不打断安全提醒。
abstract interface class TransientCueControl {
  /// A set has ended or paused: retire only its cues, not a user reply or safety alert.
  void discardTrainingCues();

  /// A page/stage (demo, camera guide, ready check, rest, pause) was left:
  /// stop and flush any non-safety speech or queued stage reply immediately.
  void discardStageSpeech();
}

/// A Live foreground stream has no reliable per-prompt output ID. Leaving an
/// instructional page may require a new stream before the next cue can speak.
abstract interface class InstructionPageBoundary {
  /// Stops old playback synchronously. Null means no handshake is required.
  Future<bool>? leaveInstructionPage();
}

/// Capability of the negotiated transport in the current training phase. A
/// foreground voice reply must not be requested again from its ASR transcript.
abstract interface class ForegroundTurnControl {
  bool get ownsSpokenTurns;
}

/// Set progress is already queryable from the workout. Carry the snapshot with
/// the next coaching observation rather than changing the whole Live session.
abstract interface class SetProgressContext {
  void stageSetProgress(String fact);
}

/// Preserves a foreground call's open voiced span across a synchronous
/// workout stage transition (such as pause or resume).
abstract interface class WorkoutTransitionFeedback {
  /// Only true for the current call's non-discarded, audible foreground turn.
  bool hasPlayableCall(String callId);
  void sendToolResult(
    String callId,
    Map<String, Object?> result, {
    bool respond = true,
    bool continueTransition = false,
  });
}

extension SetProgressDelivery on LiveBridge {
  void noteSetProgress(String fact) {
    final bridge = this;
    if (bridge is SetProgressContext) {
      (bridge as SetProgressContext).stageSetProgress(fact);
    } else {
      bridge.sendObservation(fact, respond: false);
    }
  }
}

/// Bind the first playable packet of a foreground confirm_ready continuation,
/// never a prior question, to the countdown UI. Does not request another turn.
abstract interface class LiveReadyContinuation {
  bool ownsReadyCall(String callId);
  /// Only used to pair re-ordered server events, never to detect readiness.
  void listenForReadyAnswer();
  bool get recentlySentReadyAudio;
  void expectReadyAudio(String callId, void Function(String rid)? onStart, DateTime? expiresAt);
}

/// 语音会话桥：训练页与通话页共用。
abstract interface class LiveBridge {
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
