import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../models/qwen_live_credential.dart';
import '../live/audio_sink.dart';
import '../live/live_bridge.dart';
import '../live/live_socket.dart';
import 'omni_coach_bridge.dart';
import 'omni_socket.dart';

abstract interface class CoachChatClient {
  bool get isConnected;
  void seedHistory(Iterable<({String role, String text})> messages);
  Future<void> warmUp();
  Future<String> askText(String text, {void Function(String)? onTextDelta});
  CoachAudioTurn startAudioTurn({
    required void Function(Uint8List) speak,
    void Function(String)? onTextDelta,
    void Function(String)? onUserTranscript,
  });
  Future<String> askAudio(
    Uint8List pcm16, {
    required void Function(Uint8List) speak,
    void Function(String)? onTextDelta,
  });
  Future<void> dispose();
}

abstract interface class CoachAudioTurn {
  int get recordedBytes;
  void addAudio(Uint8List chunk);
  Future<String> finish();
  void cancel();
}

class OmniChatClient implements CoachChatClient {
  OmniChatClient({
    required this.instructions,
    required this.tools,
    required this.onToolCall,
    this.transportFactory = openCoachOmniSocket,
    this.credentialFetch = fetchLiveCredential,
    this.turnTimeout = const Duration(seconds: 60),
    this.idleTimeout = const Duration(seconds: 90),
  });
  final String instructions;
  final List<Map<String, Object?>> tools;
  final Future<Map<String, Object?>> Function(String, Map<String, Object?>)
  onToolCall;
  final TransportFactory transportFactory;
  final Future<QwenLiveCredential> Function({bool forceRefresh})
  credentialFetch;
  final Duration turnTimeout, idleTimeout;
  final _history = <({String role, String text})>[];
  OmniCoachBridge? _bridge;
  _ChatTurn? _turn;
  Future<void>? _connecting;
  bool _ready = false, _closed = false;
  Timer? _idle;
  Future<void> _tail = Future.value();
  @override
  bool get isConnected => _ready;

  @override
  void seedHistory(Iterable<({String role, String text})> messages) {
    for (final entry in messages) {
      if ((entry.role == 'user' || entry.role == 'assistant') &&
          entry.text.trim().isNotEmpty) {
        _history.add(entry);
      }
    }
    if (_history.length > 20) _history.removeRange(0, _history.length - 20);
  }

  @override
  Future<void> warmUp() {
    if (_closed) return Future.error(StateError('对话已关闭'));
    _idle?.cancel();
    if (_ready) {
      _armIdle();
      return Future.value();
    }
    return _connecting ??= _open();
  }

  Future<void> _open() async {
    final bridge = OmniCoachBridge(
      scene: CoachVoiceScene.chat,
      audioSink: _ChatSink((pcm) => _turn?.speak?.call(pcm)),
      onChatText: (partial) => _turn?.delta?.call(partial),
      transportFactory: transportFactory,
      credentialFetch: credentialFetch,
    );
    _bridge = bridge;
    bridge.events.listen((e) {
      if (!identical(bridge, _bridge)) return;
      if (e is Disconnected) {
        _drop(bridge, StateError('对话已断开'));
        return;
      }
      final t = _turn;
      if (t == null || t.result.isCompleted) return;
      switch (e) {
        case UserTranscript(:final text):
          t.userText = text;
          t.heard?.call(text);
        case ToolCallEvent(:final call):
          unawaited(_tool(bridge, t, call));
        case CoachReplyComplete(:final text):
          if (text.isEmpty) {
            t.result.completeError(const FormatException('教练没有返回文字'));
            break;
          }
          seedHistory([
            (role: 'user', text: t.userText),
            (role: 'assistant', text: text),
          ]);
          t.result.complete(text);
        case CoachReplyFailed() || LeakDetected():
          t.result.completeError(StateError('教练回复中断'));
        default:
          break;
      }
    });
    try {
      final history = _history.isEmpty
          ? ''
          : '\n最近对话记录（只作背景）：${jsonEncode([
              for (final h in _history) {'role': h.role, 'text': h.text},
            ])}';
      await bridge.connect(
        systemPrompt: '$instructions$history',
        tools: [
          for (final t in tools)
            ToolDef(
              name: t['name'] as String,
              description: t['description'] as String? ?? '',
              parameters: Map<String, Object?>.from(
                t['parameters'] as Map? ?? {'type': 'object', 'properties': {}},
              ),
            ),
        ],
      );
      if (!identical(bridge, _bridge) || _closed) throw StateError('对话已关闭');
      _ready = true;
      _armIdle();
    } catch (e) {
      _drop(bridge, e);
      rethrow;
    } finally {
      if (identical(bridge, _bridge) || _bridge == null) _connecting = null;
    }
  }

  Future<void> _tool(OmniCoachBridge b, _ChatTurn t, ToolCall call) async {
    Map<String, Object?> result;
    try {
      result = await onToolCall(call.name, call.arguments);
    } catch (_) {
      result = {'ok': false, 'reason': '操作未完成'};
    }
    if (identical(_bridge, b) && identical(_turn, t) && !t.result.isCompleted) {
      b.sendToolResult(call.callId, result);
    }
  }

  void _armIdle() {
    _idle?.cancel();
    if (_ready && _turn == null) {
      _idle = Timer(idleTimeout, () {
        final b = _bridge;
        if (b != null) _drop(b, StateError('对话休眠'));
      });
    }
  }

  void _drop(OmniCoachBridge b, Object error) {
    if (!identical(_bridge, b)) return;
    _bridge = null;
    _ready = false;
    _connecting = null;
    _idle?.cancel();
    final t = _turn;
    if (t != null && !t.result.isCompleted) t.result.completeError(error);
    unawaited(b.close());
  }

  Future<String> _run(
    _ChatTurn t,
    Future<void> Function(OmniCoachBridge) submit,
  ) {
    final previous = _tail;
    final operation = previous.then((_) async {
      if (t.cancelled) throw StateError('语音已取消');
      await warmUp();
      final b = _bridge;
      if (b == null || _closed) throw StateError('对话已关闭');
      _idle?.cancel();
      _turn = t;
      try {
        await submit(b);
        return await t.result.future.timeout(turnTimeout);
      } catch (e) {
        _drop(b, e);
        rethrow;
      } finally {
        if (identical(_turn, t)) _turn = null;
        _armIdle();
      }
    });
    _tail = operation.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return operation;
  }

  @override
  Future<String> askText(String text, {void Function(String)? onTextDelta}) {
    final t = _ChatTurn(delta: onTextDelta)..userText = text;
    return _run(t, (b) async {
      await b.setChatOutput(audio: false);
      b.submitChatText(text);
    });
  }

  @override
  CoachAudioTurn startAudioTurn({
    required void Function(Uint8List) speak,
    void Function(String)? onTextDelta,
    void Function(String)? onUserTranscript,
  }) {
    final t = _ChatTurn(
      speak: speak,
      delta: onTextDelta,
      heard: onUserTranscript,
    );
    t.finished = _run(t, (b) async {
      if (t.cancelled) throw StateError('语音已取消');
      await b.setChatOutput(audio: true);
      t.attach(b);
      await Future.any([
        t.stop.future,
        t.result.future.then<void>((_) {}),
      ]).timeout(const Duration(seconds: 90));
      if (t.cancelled) throw StateError('语音已取消');
      if (t.recordedBytes == 0) throw const FormatException('录音为空');
      b.commitChatAudio();
    });
    return t;
  }

  @override
  Future<String> askAudio(
    Uint8List pcm16, {
    required void Function(Uint8List) speak,
    void Function(String)? onTextDelta,
  }) {
    if (pcm16.isEmpty || pcm16.length.isOdd) {
      throw const FormatException('录音不是完整的 PCM16');
    }
    final t = startAudioTurn(speak: speak, onTextDelta: onTextDelta)
      ..addAudio(pcm16);
    return t.finish();
  }

  @override
  Future<void> dispose() async {
    _closed = true;
    _idle?.cancel();
    final b = _bridge;
    if (b != null) {
      _drop(b, StateError('对话已关闭'));
    }
  }
}

class _ChatTurn implements CoachAudioTurn {
  _ChatTurn({this.speak, this.delta, this.heard}) {
    result.future.ignore();
  }
  final void Function(Uint8List)? speak;
  final void Function(String)? delta, heard;
  final result = Completer<String>(), stop = Completer<void>();
  final _buffer = BytesBuilder(copy: false);
  bool cancelled = false;
  String userText = '';
  OmniCoachBridge? _bridge;
  late Future<String> finished;
  @override
  int recordedBytes = 0;
  void attach(OmniCoachBridge b) {
    _bridge = b;
    if (_buffer.isNotEmpty) _send(_buffer.takeBytes());
  }

  void _send(Uint8List pcm) {
    const frame = 16000;
    for (int offset = 0; offset < pcm.length; offset += frame) {
      _bridge!.pushMicAudio(
        Uint8List.sublistView(
          pcm,
          offset,
          (offset + frame).clamp(0, pcm.length),
        ),
      );
    }
  }

  @override
  void addAudio(Uint8List pcm) {
    if (stop.isCompleted || cancelled || pcm.isEmpty || pcm.length.isOdd) {
      return;
    }
    recordedBytes += pcm.length;
    if (_bridge == null) {
      _buffer.add(pcm);
    } else {
      _send(pcm);
    }
  }

  @override
  Future<String> finish() {
    if (!stop.isCompleted) stop.complete();
    return finished;
  }

  @override
  void cancel() {
    cancelled = true;
    _buffer.clear();
    if (!stop.isCompleted) stop.complete();
    if (!result.isCompleted) result.completeError(StateError('语音已取消'));
  }
}

class _ChatSink implements AudioSink {
  _ChatSink(this.send);
  final void Function(Uint8List) send;
  @override
  void write(Uint8List pcm16) => send(pcm16);
  @override
  Future<void> flush() async {}
}
