import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../utils/lina_log.dart';
import 'realtime_bridge.dart' show linaLiveVoice;
import 'realtime_socket.dart';
import 'live_endpoint.dart';
import 'live_delegation.dart';
import 'live_playout_timing.dart';

part 'live_session.dart';

/// 等服务端建会话 / 确认更新的最长时间。
const realtimeSessionTimeout = Duration(seconds: 10);

/// 每帧 40ms：16000Hz × 2 字节 × 0.04s。
const audioFrameBytes = 1280;

/// 回放用：最近这些条用户/教练文本（约 10 轮）。
const historyLimit = 20;

sealed class RealtimeEvent {
  const RealtimeEvent();
}

/// 用户开口。服务端判定的人声起点，会自己取消正在生成的回复。
class SpeechStarted extends RealtimeEvent {
  const SpeechStarted([this.itemId]) : transcriptOnly = false;
  // Live ASR is a text timeline, not an acoustic onset or a playout command.
  const SpeechStarted.transcript(this.itemId) : transcriptOnly = true;
  final String? itemId;
  final bool transcriptOnly;
}

/// 用户停下。`reason = turn_invalid` 表示这轮被判为无意义，不会触发回复。
class SpeechStopped extends RealtimeEvent {
  const SpeechStopped(this.reason, [this.itemId]);
  final String? reason;
  final String? itemId;
}

/// 用户这句话的完整转写。
class UserHeard extends RealtimeEvent {
  const UserHeard(this.text, [this.itemId]);
  final String text;
  final String? itemId;
}

/// 无意义声音（“嗯”“啊”）的转写，不触发回复。
class AmbientTranscript extends RealtimeEvent {
  const AmbientTranscript(this.text);
  final String text;
}

class ResponseCreated extends RealtimeEvent {
  const ResponseCreated(this.responseId);
  final String responseId;
}

class CoachTextDelta extends RealtimeEvent {
  const CoachTextDelta(this.responseId, this.text);
  final String responseId;
  final String text;
}

class CoachTextDone extends RealtimeEvent {
  const CoachTextDone(this.responseId, this.text);
  final String responseId;
  final String text;
}

class CoachAudioDelta extends RealtimeEvent {
  const CoachAudioDelta(this.responseId, this.pcm);
  final String responseId;
  final Uint8List pcm;
}

class FunctionCallRequested extends RealtimeEvent {
  const FunctionCallRequested(this.callId, this.name, this.arguments);
  final String callId;
  final String name;
  final Map<String, Object?> arguments;
}

/// 回复结束。`status` 正常是 `completed`，被打断是 `cancelled`。
class ResponseFinished extends RealtimeEvent {
  const ResponseFinished(this.responseId, this.status);
  final String responseId;
  final String status;
}

class ServerError extends RealtimeEvent {
  const ServerError(this.type, this.code, this.message);
  final String type;
  final String code;
  final String message;
}

class UnknownEvent extends RealtimeEvent {
  const UnknownEvent(this.type);
  final String type;
}

RealtimeEvent parseRealtimeEvent(String raw) {
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    return const UnknownEvent('bad json');
  }
  if (decoded is! Map) return const UnknownEvent('non-map');
  return parseRealtimeMap(Map<String, Object?>.from(decoded));
}

RealtimeEvent parseRealtimeMap(Map<String, Object?> json) {
  final type = json['type'] as String? ?? '';
  final response = json['response'];
  // response.created / done 把 id 放在 response 里，其余事件放在顶层 response_id。
  final rid =
      json['response_id'] as String? ??
      (response is Map ? (response['id'] as String? ?? '') : '');
  switch (type) {
    case 'input_audio_buffer.speech_started':
      return SpeechStarted(json['item_id'] as String?);
    case 'input_audio_buffer.speech_stopped':
      return SpeechStopped(
        json['reason'] as String?,
        json['item_id'] as String?,
      );
    case 'conversation.item.input_audio_transcription.completed':
      return UserHeard(_text(json['transcript']), json['item_id'] as String?);
    case 'conversation.item.ambient_audio_transcription.completed':
      return AmbientTranscript(_text(json['transcript']));
    case 'conversation.item.ambient_audio_transcription.delta':
      // 增量不 trim，理由同下面的教练字幕增量。
      return AmbientTranscript(json['text'] as String? ?? '');
    case 'response.created':
      return ResponseCreated(rid);
    case 'response.audio_transcript.delta':
      // 增量不 trim：片间的空格是词的一部分，拼起来才对。
      return CoachTextDelta(rid, json['delta'] as String? ?? '');
    case 'response.audio_transcript.done':
      return CoachTextDone(rid, _text(json['transcript']));
    case 'response.audio.delta':
      final b64 = _text(json['delta']);
      return CoachAudioDelta(
        rid,
        b64.isEmpty ? Uint8List(0) : base64Decode(b64),
      );
    case 'response.output_item.done':
      final item = json['item'];
      if (item is Map && item['type'] == 'function_call') {
        return FunctionCallRequested(
          item['call_id'] as String? ?? '',
          item['name'] as String? ?? '',
          _arguments(item['arguments']),
        );
      }
      return UnknownEvent('$type:${item is Map ? item['type'] : ''}');
    case 'response.done':
      return ResponseFinished(
        rid,
        response is Map ? (response['status'] as String? ?? '') : '',
      );
    case 'error':
      final error = json['error'];
      if (error is! Map) return const ServerError('', '', '');
      return ServerError(
        error['type'] as String? ?? '',
        error['code']?.toString() ?? '',
        error['message'] as String? ?? '',
      );
    default:
      return UnknownEvent(type);
  }
}

String _text(Object? value) => value?.toString().trim() ?? '';

Map<String, Object?> _arguments(Object? raw) {
  if (raw is Map) return Map<String, Object?>.from(raw);
  if (raw is String && raw.isNotEmpty) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, Object?>.from(decoded);
    } on FormatException {
      // 不是 JSON：当成空参数，让上层照常回一个失败结果。
    }
  }
  return const {};
}

class RealtimeSession {
  RealtimeSession({
    required this.transport,
    this.logArea = 'train',
    this.onLiveTask,
    this.spokenConversation = false,
    List<Map<String, Object?>>? history,
  }) : history = history ?? <Map<String, Object?>>[] {
    if (transport is LiveWire) _live = _LiveSession(this);
    _sub = transport.messages.listen(
      _onMessage,
      onError: (Object _) => _linkClosed(),
      onDone: _linkClosed,
    );
  }

  final RealtimeTransport transport;
  final bool spokenConversation;
  final LiveTaskHandler? onLiveTask;
  final String logArea;
  final _events = StreamController<RealtimeEvent>.broadcast(sync: true);
  final _link = Completer<void>();
  late final StreamSubscription<String> _sub;
  final _buffer = BytesBuilder(copy: false);
  Completer<void>? _created;
  Completer<void>? _updated;
  bool _sessionCreated = false;
  bool _responseActive = false;

  /// 最近 10 轮对话文本（conversation.item.create 里的 item），重连和 rollover 时回放。
  /// 由桥接层持有并传进来，这样重建会话后历史还在。
  final List<Map<String, Object?>> history;

  Stream<RealtimeEvent> get events => _events.stream;

  /// 连接断开时完成。自己 [close] 时不会触发。
  Future<void> get closed => _link.future;

  _LiveSession? _live;
  bool get isLive => _live != null;
  bool fullDuplexConversation = false;
  // Playout only. Never cancels model inference or makes a training decision.
  bool Function(int precedingQuietMs, int allowedLeadMs)? trimLatePlayout;
  int get playoutLeadMs => _live?._timing.leadMs ?? 0;
  bool _countdownCadence = false;
  bool get countdownCadence => _countdownCadence;
  set countdownCadence(bool value) {
    if (_countdownCadence && !value) _live?.leaveCountdown();
    _countdownCadence = value;
  }
  bool ownsLiveCall(String id) => _live?.ownsCall(id) ?? false;
  bool liveToolResult(
    String id,
    Map<String, Object?> result, {
    required bool respond,
  }) => _live?.toolResult(id, result, respond: respond) ?? false;
  void setReadyGate(bool value) => _live?.setGated(value);

  void _linkClosed() {
    _live?.stop();
    final updating = _updated;
    if (isLive && updating != null && !updating.isCompleted) {
      updating.completeError(StateError('Live 会话已关闭'));
    }
    if (!_link.isCompleted) _link.complete();
  }

  void _onMessage(String raw) {
    if (isLive) {
      try {
        final m = jsonDecode(raw);
        if (m is Map<String, Object?>) _live!.receive(m);
      } on FormatException {
        /* Ignore malformed frames. */
      }
      return;
    }
    _accept(parseRealtimeEvent(raw), raw);
  }

  void _accept(RealtimeEvent event, [String? raw]) {
    switch (event) {
      case UnknownEvent(type: 'session.created'):
        _sessionCreated = true;
        if (_created?.isCompleted == false) _created!.complete();
      case UnknownEvent(type: 'session.updated'):
        if (_updated?.isCompleted == false) _updated!.complete();
      case UnknownEvent(type: 'conversation.item.created'):
        // 服务端自己写入的 system 条目（如生成失败说明）会被模型念出来，记下来便于定位。
        final item = (jsonDecode(raw ?? '{}') as Map)['item'];
        if (item is Map) {
          final id = item['id'];
          if (id is String && id.startsWith('correction_')) {
            linaLog(logArea, '服务端已接收纠错条目 id=$id');
          } else if (item['role'] == 'system') {
            linaLog(logArea, '服务端写入 system 条目：${item['content']}');
          }
        }
      case ResponseCreated():
        _responseActive = true;
      case ResponseFinished(:final responseId, :final status):
        _responseActive = false;
        if (status != 'completed' && status != 'cancelled') {
          linaLog(logArea, '回复异常结束：$status rid=$responseId');
        }
      case ServerError(:final type, :final message):
        linaLog(logArea, '服务端报错：$type $message');
        final updated = _updated;
        // 回复生成中的报错（如 response_in_progress）来自 response.create，
        // 不是热更新被拒；误判会让桥白重建一次会话。
        if ((isLive || !_responseActive) &&
            updated != null &&
            !updated.isCompleted) {
          updated.completeError(StateError(message));
        }
      case UserHeard(text: final text) when text.isNotEmpty:
        _remember(_textItem('user', text));
      case UnknownEvent(:final type):
        linaLog(logArea, '未识别的服务端事件：$type');
      default:
        break;
    }
    if (!_events.isClosed) _events.add(event);
  }

  /// 建会话：收到 session.created 后发 session.update，等到 session.updated 才算就绪。
  /// 服务端报错或超时都会抛错。
  Future<void> configure({
    required String instructions,
    List<Map<String, Object?>> tools = const [],
    required Map<String, Object?>? turnDetection,
    String? voice,
  }) async {
    final created = Completer<void>();
    final updated = Completer<void>();
    _created = created;
    _updated = updated;
    try {
      if (isLive) {
        _live!.configure(instructions, tools, voice);
        await updated.future.timeout(realtimeSessionTimeout);
        return;
      }
      if (!_sessionCreated) {
        await created.future.timeout(realtimeSessionTimeout);
      }
      _send({
        'type': 'session.update',
        'session': {
          'modalities': ['audio', 'text'],
          'input_audio_format': 'pcm',
          'output_audio_format': 'pcm',
          'instructions': instructions,
          'tools': tools,
          // 转写语言定成中文，免得被识别成别的语言。
          'input_audio_transcription': {'language': 'zh'},
          'turn_detection': turnDetection,
          if (voice != null && voice.isNotEmpty) 'voice': voice,
        },
      });
      await updated.future.timeout(realtimeSessionTimeout);
    } finally {
      _created = null;
      _updated = null;
    }
  }

  /// 运行中改指令。服务端拒绝时抛错，调用方改走重建会话。
  Future<void> updateInstructions(
    String instructions, {
    Duration timeout = const Duration(seconds: 3),
  }) =>
      _live?.replaceInstructions(instructions, timeout) ??
      _applyInstructions({
        'session': {'instructions': instructions},
      }, timeout);

  void noteLiveBackground(String fact) => _live?.background(fact);

  Future<void> _applyInstructions(
    Map<String, Object?> payload,
    Duration timeout,
  ) async {
    final updated = _updated = Completer<void>();
    try {
      if (isLive) {
        _live!.send('session.update', payload);
      } else {
        _send({'type': 'session.update', ...payload});
      }
      await updated.future.timeout(timeout);
    } finally {
      if (identical(_updated, updated)) _updated = null;
    }
  }

  /// 上传麦克风 PCM16 16kHz 单声道：Live 按 20ms，旧协议按 40ms 切片，零头留在缓冲里。
  void appendAudio(Uint8List pcm16) {
    if (_live case final live? when !live.ready || live.closing) return;
    final frameSize = isLive ? 640 : audioFrameBytes;
    _buffer.add(pcm16);
    while (_buffer.length >= frameSize) {
      final pending = _buffer.takeBytes();
      _sendAudio(Uint8List.sublistView(pending, 0, frameSize));
      _buffer.add(Uint8List.sublistView(pending, frameSize));
    }
  }

  /// 把缓冲里的零头发出去（按住说话、说完一段后用）。
  void flushAudio() {
    if (_buffer.isEmpty) return;
    _sendAudio(_buffer.takeBytes());
  }

  /// 手动提交一段录音（按住说话；自动轮次模式下服务端会忽略）。
  void commitAudio() {
    flushAudio();
    if (!isLive) _send({'type': 'input_audio_buffer.commit'});
  }

  void responseCreate({int? maxOutputTokens, String? liveInstruction}) {
    if (isLive) {
      _live!.prompt(liveInstruction);
      return;
    }
    _send({
      'type': 'response.create',
      if (maxOutputTokens != null)
        'response': {'max_output_tokens': maxOutputTokens},
    });
  }

  void responseCancel() {
    if (isLive) {
      _live!.cancelOutput();
      return;
    }
    _send({'type': 'response.cancel'});
  }

  /// 写一条对话条目：文字消息（user / assistant / system）或工具结果。
  /// 文字消息会进对话历史，重连时回放。
  void createItem({
    String type = 'message',
    String role = 'user',
    bool remember = true,
    String? text,
    String? itemId,
    String? callId,
    Map<String, Object?>? output,
  }) {
    if (isLive) {
      if (type == 'function_call_output') {
        if (callId != null) {
          liveToolResult(callId, output ?? const {}, respond: true);
        }
      } else {
        _live!.remember(text ?? '');
        if (remember) _remember(_textItem(role, text ?? ''));
      }
      return;
    }
    if (type == 'function_call_output') {
      _send({
        'type': 'conversation.item.create',
        'item': {
          'type': type,
          'call_id': callId,
          'output': jsonEncode(output ?? const {}),
        },
      });
      return;
    }
    final item = _textItem(role, text ?? '');
    _send({
      'type': 'conversation.item.create',
      'item': itemId == null ? item : {...item, 'id': itemId},
    });
    // 重连回放的是上下文，不复用原来的请求追踪 ID。
    if (remember) _remember(item);
  }

  void recordAssistant(String text) => _remember(_textItem('assistant', text));

  void replay() {
    if (isLive) {
      return; // Live history is supplied as background in the reconnect instructions.
    }
    for (final item in history) {
      _send({'type': 'conversation.item.create', 'item': item});
    }
  }

  Future<void> close() async {
    try {
      if (_live != null) await _live!.close();
    } finally {
      await _sub.cancel();
      await transport.close();
    }
    await _events.close();
  }

  void _remember(Map<String, Object?> item) {
    final text = ((item['content'] as List).first as Map)['text'];
    if (text.toString().trim().isEmpty) return;
    history.add(item);
    if (history.length > historyLimit) history.removeAt(0);
  }

  static Map<String, Object?> _textItem(String role, String text) => {
    'type': 'message',
    'role': role,
    'content': [
      {
        'type': role == 'assistant' ? 'output_text' : 'input_text',
        'text': text,
      },
    ],
  };

  void _send(Map<String, Object?> message) =>
      transport.send(jsonEncode(message));

  void _sendAudio(Uint8List frame) {
    final payload = {'audio': base64Encode(frame)};
    if (isLive) {
      _live!.send('session.input_audio.append', payload);
    } else {
      _send({'type': 'input_audio_buffer.append', ...payload});
    }
  }
}
