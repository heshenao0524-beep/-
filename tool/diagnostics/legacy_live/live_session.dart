import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_lina/utils/lina_log.dart';
import 'live_delegation.dart';
import 'live_endpoint.dart';
import 'package:flutter_lina/voice/live/live_playout_timing.dart';
import 'package:flutter_lina/voice/live/live_socket.dart';

part 'live_protocol.dart';

/// 等服务端建会话 / 确认更新的最长时间。
const liveSessionTimeout = Duration(seconds: 10);

/// Live 上行每帧 20ms：16000Hz × 2 字节 × 0.02s。
const liveAudioFrameBytes = 640;

/// 回放用：最近这些条用户/教练文本（约 10 轮）。
const historyLimit = 20;

sealed class LiveEvent {
  const LiveEvent();
}

/// 用户开口。
class SpeechStarted extends LiveEvent {
  const SpeechStarted([this.itemId]) : transcriptOnly = false;
  // Live ASR is a text timeline, not an acoustic onset or a playout command.
  const SpeechStarted.transcript(this.itemId) : transcriptOnly = true;
  final String? itemId;
  final bool transcriptOnly;
}

/// 用户转写已稳定；它不决定教练何时回复或是否接受准备确认。
class SpeechStopped extends LiveEvent {
  const SpeechStopped(this.reason, [this.itemId]);
  final String? reason;
  final String? itemId;
}

/// 用户这句话的完整转写。
class UserHeard extends LiveEvent {
  const UserHeard(this.text, [this.itemId]);
  final String text;
  final String? itemId;
}

class ResponseCreated extends LiveEvent {
  const ResponseCreated(this.responseId);
  final String responseId;
}

class CoachTextDelta extends LiveEvent {
  const CoachTextDelta(this.responseId, this.text, [this.offsetMs, this.startMs]);
  final int? offsetMs;
  final int? startMs;
  final String responseId;
  final String text;
}

class CoachAudioDelta extends LiveEvent {
  const CoachAudioDelta(this.responseId, this.pcm);
  final String responseId;
  final Uint8List pcm;
}

class FunctionCallRequested extends LiveEvent {
  const FunctionCallRequested(this.callId, this.name, this.arguments);
  final String callId;
  final String name;
  final Map<String, Object?> arguments;
}

/// 本地估算的回复边界结束。`status` 正常是 `completed`，被丢弃是 `cancelled`，无输出超时是 `failed`。
class ResponseFinished extends LiveEvent {
  const ResponseFinished(this.responseId, this.status);
  final String responseId;
  final String status;
}

class ServerError extends LiveEvent {
  const ServerError(this.type, this.code, this.message, {this.clientEventId});
  final String type;
  final String code;
  final String message;
  final String? clientEventId;
}

class UnknownEvent extends LiveEvent {
  const UnknownEvent(this.type);
  final String type;
}

ServerError _parseServerError(Map<String, Object?> json) {
  final error = json['error'];
  if (error is! Map) return const ServerError('', '', '');
  return ServerError(
    error['type'] as String? ?? '',
    error['code']?.toString() ?? '',
    error['message'] as String? ?? '',
    clientEventId: error['event_id'] is String ? error['event_id'] as String : null,
  );
}

class LiveSession {
  LiveSession({
    required this.transport,
    this.logArea = 'train',
    this.onLiveTask,
    this.spokenConversation = false,
    List<Map<String, Object?>>? history,
  }) : history = history ?? <Map<String, Object?>>[] {
    _live = _LiveProtocol(this);
    _sub = transport.messages.listen(
      _onMessage,
      onError: (Object _) => _linkClosed(),
      onDone: _linkClosed,
    );
  }

  final LiveTransport transport;
  final bool spokenConversation;
  final LiveTaskHandler? onLiveTask;
  final String logArea;
  final _events = StreamController<LiveEvent>.broadcast(sync: true);
  final _link = Completer<void>();
  late final StreamSubscription<String> _sub;
  final _buffer = BytesBuilder(copy: false);
  Completer<void>? _updated;
  String? _updateEventId;

  /// 最近 10 轮对话文本，重连时拼接进背景指令。由桥接层持有并传入，重建会话后历史仍在。
  final List<Map<String, Object?>> history;

  Stream<LiveEvent> get events => _events.stream;

  /// 连接断开时完成。自己 [close] 时不会触发。
  Future<void> get closed => _link.future;

  late final _LiveProtocol _live;
  bool fullDuplexConversation = false;
  // Playout only. Never cancels model inference or makes a training decision.
  bool Function(int precedingQuietMs, int allowedLeadMs)? trimLatePlayout;
  int get playoutLeadMs => _live._timing.leadMs;
  bool _countdownCadence = false;
  bool get countdownCadence => _countdownCadence;
  set countdownCadence(bool value) {
    if (_countdownCadence && !value) _live.leaveCountdown();
    _countdownCadence = value;
  }

  bool ownsLiveCall(String id) => _live.ownsCall(id);
  bool ownsPrompt(String id) => _live.ownsPrompt(id);
  bool get hasStreamedAudio => _live._audioSent;
  int get promptCount => _live._promptCount;
  bool get canPromptCleanly => !_live._audioSent && _live._promptCount == 0;
  List<String> get backgroundFacts => List<String>.unmodifiable(_live._background);
  List<String> takeStagedContext() {
    final staged = List<String>.of(_live.context);
    _live.context.clear();
    return staged;
  }
  void stageContext(String text) => _live.remember(text);
  bool callInOpenSpan(String call, String span) =>
      _live.ownsCall(call) && _live._outputId == span;
  bool liveToolResult(
    String id,
    Map<String, Object?> result, {
    required bool respond,
    bool continueVoicedSpan = false,
  }) => _live.toolResult(
    id,
    result,
    respond: respond,
    continueVoicedSpan: continueVoicedSpan,
  );

  void _linkClosed() {
    _live.stop();
    final updating = _updated;
    if (updating != null && !updating.isCompleted) {
      updating.completeError(StateError('Live 会话已关闭'));
    }
    if (!_link.isCompleted) _link.complete();
  }

  void _onMessage(String raw) {
    try {
      final m = jsonDecode(raw);
      if (m is Map<String, Object?>) _live.receive(m);
    } on FormatException {
      /* Ignore malformed frames. */
    }
  }

  void _accept(LiveEvent event) {
    switch (event) {
      case UnknownEvent(type: 'session.updated'):
        if (_updated?.isCompleted == false) _updated!.complete();
      case ResponseFinished(:final responseId, :final status):
        if (status != 'completed' && status != 'cancelled') {
          linaLog(logArea, '回复异常结束：$status rid=$responseId');
        }
      case ServerError(:final type, :final message):
        linaLog(logArea, '服务端报错：$type $message');
        final updated = _updated;
        if (updated != null && !updated.isCompleted &&
            (event.clientEventId == null || event.clientEventId == _updateEventId ||
                type == 'server_error')) {
          updated.completeError(StateError(message));
          if (_live.ready && type != 'server_error') return;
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

  /// 建会话：发送 Live `session.update` 并等待确认且校验模型与 client 委派模式。
  Future<void> configure({
    required String instructions,
    List<Map<String, Object?>> tools = const [],
  }) async {
    final updated = Completer<void>();
    _updated = updated;
    try {
      _live.configure(instructions, tools);
      await updated.future.timeout(liveSessionTimeout);
    } finally {
      _updated = null;
    }
  }

  /// 运行中改指令。服务端拒绝时抛错，调用方改走重建会话。
  Future<void> updateInstructions(
    String instructions, {
    Duration timeout = const Duration(seconds: 3),
  }) => _live.replaceInstructions(instructions, timeout);

  void noteLiveBackground(String fact) => _live.background(fact);

  Future<void> _applyInstructions(
    Map<String, Object?> payload,
    Duration timeout,
  ) async {
    final updated = _updated = Completer<void>();
    try {
      _live.send('session.update', payload);
      await updated.future.timeout(timeout);
    } finally {
      if (identical(_updated, updated)) _updated = null;
    }
  }

  /// 上传麦克风 PCM16 16kHz 单声道：按 20ms（640 字节）切片，零头留在缓冲里。
  void appendAudio(Uint8List pcm16) {
    if (!_live.ready || _live.closing) return;
    _buffer.add(pcm16);
    while (_buffer.length >= liveAudioFrameBytes) {
      final pending = _buffer.takeBytes();
      _sendAudio(Uint8List.sublistView(pending, 0, liveAudioFrameBytes));
      _buffer.add(Uint8List.sublistView(pending, liveAudioFrameBytes));
    }
  }

  /// 把缓冲里的零头发出去（按住说话录音发完后用）。
  void flushAudio() {
    if (_buffer.isEmpty || !_live.ready || _live.closing) return;
    _sendAudio(_buffer.takeBytes());
  }

  void prompt([String? instruction]) => _live.prompt(instruction);

  void promptObservation(
    String? instruction, {
    Duration noOutputTimeout = const Duration(seconds: 7),
    bool silentYield = false,
  }) => _live.prompt(
    instruction,
    noOutputTimeout: noOutputTimeout,
    silentYield: silentYield,
  );

  void cancelOutput() => _live.cancelOutput();

  /// 用户开口打断当前播报：立即结清当前分段并屏蔽该旧话轮的残余下行流，但允许模型随后针对用户插话生成的新话轮正常播放。
  void cancelForBargeIn() => _live.cancelForBargeIn();

  /// 暂存一条待随下次 prompt 一起发出的文本上下文（如用户打断提示或用户提问），并记入对话历史。
  void createItem({
    String role = 'user',
    bool remember = true,
    required String text,
  }) {
    _live.remember(text);
    if (remember) _remember(_textItem(role, text));
  }

  void recordUser(String text) => _remember(_textItem('user', text));

  void recordAssistant(String text) => _remember(_textItem('assistant', text));

  Future<void> close() async {
    try {
      await _live.close();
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
    _live.send('session.input_audio.append', {'audio': base64Encode(frame)});
  }
}
