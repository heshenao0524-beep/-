import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../coach/persona_prompts.dart' show linaFallbackInstructions;
import 'realtime/realtime_transport.dart';

/// 千问实时语音（qwen-audio-realtime）WebSocket 客户端。
///
/// 用后台下发的临时凭证建连：
/// - 默认 `modalities=["text"]`，用于 AI 教练文字对话 / 语音输入转文字回复；
/// - [audioOutput] 为 true 时 `modalities=["audio","text"]`，用于来电页让模型直接
///   生成语音（返回 24kHz PCM），由调用方播放。
/// 语音输入统一走 push-to-talk：录音 PCM 分片 append → commit → response.create。
class QwenRealtimeClient {
  QwenRealtimeClient({
    this.audioOutput = false,
    this.voice,
    this.model = defaultModel,
    this.instructions,
    this.tools = const [],
    this.onToolCall,
    this.transportFactory,
  });

  /// 系统提示词。为空时用默认的简短提示词（原有行为）。
  /// 对话页传入带用户档案和记忆的版本。
  final String? instructions;

  /// 模型可以调用的工具（`session.update` 里 `tools` 的格式）。
  final List<Map<String, Object?>> tools;

  /// 模型调用工具时回调，返回的结果会回传给模型。
  /// 为空时不处理工具调用（原有行为）。
  final Future<Map<String, Object?>> Function(
    String name,
    Map<String, Object?> args,
  )?
  onToolCall;

  /// 建立文本通道。默认连后台下发凭证的 WebSocket；测试传入假通道。
  final TransportFactory? transportFactory;

  /// 全局默认模型：实时双工 flash 版（延迟更低，适合报数）。
  static const defaultModel = 'qwen-audio-3.1-realtime-flash';

  /// 实际连接使用的模型；覆盖后台下发 `websocketUrl` 里的 `model` 参数。
  /// 传空字符串则沿用后台下发的模型。
  final String model;

  /// 把连接地址里的 model 参数换成 [model]，其余参数保持不变。
  static String applyModel(String websocketUrl, String model) {
    if (model.isEmpty) return websocketUrl;
    final uri = Uri.parse(websocketUrl);
    return uri
        .replace(queryParameters: {...uri.queryParameters, 'model': model})
        .toString();
  }

  /// 是否让模型输出语音（audio modality）。
  final bool audioOutput;

  /// 音色名称；为空时用服务端默认音色。
  /// 常用：`longanlufeng`（男声）、`longanxiaoxin`（女声）、
  /// `longanqian_v3.1`（3.1 默认）。
  final String? voice;

  RealtimeTransport? _socket;
  StreamSubscription<String>? _sub;
  Completer<void>? _sessionReady;
  Completer<String>? _pending;
  Completer<Uint8List>? _audioPending;

  /// 这一轮文字回复要不要同时出语音，出的话每个音频片段交给它播放。
  /// 用于对话页语音提问：让回复用 Lina 本人的声音（和训练、电话同一个音色），
  /// 而不是手机系统朗读（音色因机型而异，有的是男声）。
  void Function(Uint8List pcm24k)? _speakTo;
  final StringBuffer _reply = StringBuffer();
  BytesBuilder _audio = BytesBuilder();
  bool _disposed = false;

  static const _instructions = linaFallbackInstructions;

  /// 正在建立的连接：并发的提问共用同一次建连，不各开一条 WebSocket。
  Future<void>? _connecting;

  Future<void> _ensureConnected() {
    final inFlight = _connecting;
    if (inFlight != null) return inFlight;
    final future = _connect().whenComplete(() => _connecting = null);
    _connecting = future;
    return future;
  }

  /// 同一时刻只跑一轮提问：_pending / _reply / _audio 是整个客户端共用的，
  /// 并发的提问会互相覆盖，前一个永远等不到结果。
  Future<void> _turnTail = Future<void>.value();

  Future<T> _serialized<T>(Future<T> Function() body) {
    final previous = _turnTail;
    final done = Completer<void>();
    _turnTail = done.future;
    return previous.then((_) => body()).whenComplete(done.complete);
  }

  Future<void> _connect() async {
    if (_disposed) throw StateError('QwenRealtimeClient 已释放');
    final ready = _sessionReady;
    if (ready != null && !ready.isCompleted) {
      await ready.future;
      return;
    }
    if (ready != null && ready.isCompleted) return;

    final socket =
        await (transportFactory ?? () => connectQwenTransport(model: model))();
    if (_disposed) {
      // 建连期间被释放了：这条连接没人要，关掉。
      unawaited(socket.close().catchError((Object _) {}));
      throw StateError('QwenRealtimeClient 已释放');
    }
    _socket = socket;
    _sessionReady = Completer<void>();
    _sub = socket.messages.listen(
      _onEvent,
      onError: (Object error) {
        _failPending('连接出错：$error');
        _resetConnection();
      },
      onDone: () {
        _failPending('连接已断开');
        _resetConnection();
      },
      cancelOnError: false,
    );

    await _sessionReady!.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        // 握手没完成的连接也要关掉，否则它一直挂在服务端。
        _resetConnection();
        unawaited(socket.close().catchError((Object _) {}));
        throw TimeoutException('连接千问实时语音超时');
      },
    );
  }

  void _onEvent(dynamic raw) {
    if (raw is! String) return;
    final dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (decoded is! Map) return;
    final type = '${decoded['type']}';

    switch (type) {
      case 'session.created':
        _send({
          'type': 'session.update',
          'session': {
            'modalities': audioOutput ? ['audio', 'text'] : ['text'],
            if (voice != null) 'voice': voice,
            'instructions': instructions ?? _instructions,
            'turn_detection': null,
            'input_audio_transcription': {'language': 'zh'},
            if (tools.isNotEmpty) 'tools': tools,
          },
        });
        final ready = _sessionReady;
        if (ready != null && !ready.isCompleted) ready.complete();
      case 'session.updated':
        final ready = _sessionReady;
        if (ready != null && !ready.isCompleted) ready.complete();
      case 'response.text.delta':
      case 'response.output_text.delta':
      case 'response.audio_transcript.delta':
        _reply.write('${decoded['delta'] ?? ''}');
      case 'response.audio.delta':
        final delta = decoded['delta'];
        if (delta is String && delta.isNotEmpty) {
          if (audioOutput) {
            _audio.add(base64Decode(delta));
          } else {
            _speakTo?.call(base64Decode(delta));
          }
        }
      case 'response.function_call_arguments.done':
        _onToolCall(decoded);
      case 'response.done':
        _finishFromResponse(decoded);
      case 'error':
        final error = decoded['error'];
        final message = error is Map
            ? '${error['message'] ?? error['code'] ?? error}'
            : '$error';
        _failPending(message);
    }
  }

  /// 模型本轮发起了工具调用：这一轮的 response.done 里没有文字，要等工具结果
  /// 回传、再触发一次回复之后才有。记下来，done 时不要把“没内容”当成失败。
  ///
  /// 用“这一轮发起过工具调用”这个标记，而不是处理器是否还没跑完：处理器可能
  /// 同步完成，会比这一轮的 response.done 更早回来。标记在下一次触发生成时清掉。
  bool _turnHadToolCall = false;

  void _onToolCall(Map<dynamic, dynamic> event) {
    final handler = onToolCall;
    final callId = '${event['call_id'] ?? ''}';
    final name = '${event['name'] ?? ''}';
    if (handler == null || callId.isEmpty || name.isEmpty) return;
    var args = <String, Object?>{};
    try {
      final parsed = jsonDecode('${event['arguments'] ?? '{}'}');
      if (parsed is Map) args = Map<String, Object?>.from(parsed);
    } catch (_) {}
    _turnHadToolCall = true;
    unawaited(() async {
      Map<String, Object?> result;
      try {
        result = await handler(name, args);
      } catch (_) {
        result = {'ok': false, 'reason': '没有保存成功'};
      }
      if (_disposed) return;
      try {
        _send({
          'type': 'conversation.item.create',
          'item': {
            'type': 'function_call_output',
            'call_id': callId,
            'output': jsonEncode(result),
          },
        });
        // 回传后模型不会自己开口，要再触发一次生成才有文字回复。
        _send(_responseCreate());
      } catch (error) {
        _failPending('连接出错：$error');
      }
    }());
  }

  void _finishFromResponse(Map<dynamic, dynamic> event) {
    // 这一轮只是发起了工具调用，没有文字：等工具结果回传后的下一轮再完成。
    // 这一轮发起过工具调用：标记只管这一轮，消费掉，下一轮（回传结果后的文字回复）
    // 为空才算失败。
    final hadTool = _turnHadToolCall;
    _turnHadToolCall = false;
    if (hadTool && _reply.isEmpty && !audioOutput) return;
    if (audioOutput) {
      final audioPending = _audioPending;
      _audioPending = null;
      if (audioPending == null || audioPending.isCompleted) return;
      final bytes = _audio.takeBytes();
      if (bytes.isEmpty) {
        audioPending.completeError(const FormatException('模型没有返回语音'));
      } else {
        audioPending.complete(bytes);
      }
      return;
    }

    if (_reply.isEmpty) {
      final response = event['response'];
      if (response is Map) {
        final output = response['output'];
        if (output is List) {
          for (final item in output) {
            if (item is! Map) continue;
            final content = item['content'];
            if (content is! List) continue;
            for (final part in content) {
              if (part is Map && part['text'] != null) {
                _reply.write('${part['text']}');
              }
            }
          }
        }
      }
    }

    final pending = _pending;
    _pending = null;
    if (pending == null || pending.isCompleted) return;
    final text = _reply.toString().trim();
    if (text.isEmpty) {
      pending.completeError(const FormatException('教练没有返回内容'));
    } else {
      pending.complete(text);
    }
  }

  /// [speak] 不为空时这一条回复同时出 Lina 的语音，音频片段交给它播放。
  Future<String> askText(
    String text, {
    void Function(Uint8List pcm24k)? speak,
  }) => _serialized(() => _askText(text, speak: speak));

  Future<String> _askText(
    String text, {
    void Function(Uint8List pcm24k)? speak,
  }) async {
    await _ensureConnected();
    final completer = Completer<String>();
    _pending = completer;
    _speakTo = speak;
    _reply.clear();
    try {
      _send({
        'type': 'conversation.item.create',
        'item': {
          'type': 'message',
          'role': 'user',
          'content': [
            {'type': 'input_text', 'text': text},
          ],
        },
      });
      _send(_responseCreate());
    } catch (error) {
      _pending = null;
      completer.completeError(error);
    }
    return completer.future.timeout(const Duration(seconds: 60));
  }

  /// 会话只开了文字时，单条回复也可以要语音（实测可行，音色同会话默认）。
  Map<String, Object?> _responseCreate() => {
    'type': 'response.create',
    if (_speakTo != null && !audioOutput)
      'response': {
        'modalities': ['audio', 'text'],
      },
  };

  /// [speak] 见 [askText]。
  Future<String> askAudio(
    Uint8List pcm16, {
    void Function(Uint8List pcm24k)? speak,
  }) async {
    if (pcm16.isEmpty) {
      throw const FormatException('录音为空');
    }
    return _serialized(() => _askAudio(pcm16, speak: speak));
  }

  Future<String> _askAudio(
    Uint8List pcm16, {
    void Function(Uint8List pcm24k)? speak,
  }) async {
    await _ensureConnected();
    final completer = Completer<String>();
    _pending = completer;
    _speakTo = speak;
    _reply.clear();

    const chunkSize = 3200; // 约 100ms，16kHz 16bit 单声道
    try {
      for (var offset = 0; offset < pcm16.length; offset += chunkSize) {
        final end = offset + chunkSize < pcm16.length
            ? offset + chunkSize
            : pcm16.length;
        _send({
          'type': 'input_audio_buffer.append',
          'audio': base64Encode(pcm16.sublist(offset, end)),
        });
      }
      _send({'type': 'input_audio_buffer.commit'});
      _send(_responseCreate());
    } catch (error) {
      _pending = null;
      completer.completeError(error);
    }
    return completer.future.timeout(const Duration(seconds: 60));
  }

  /// 让模型直接生成一段语音（24kHz PCM16 单声道）。
  ///
  /// 用于来电页：把「什么训练、几分钟后开始」交给千问播报。
  Future<Uint8List> speakPrompt(String prompt) =>
      _serialized(() => _speakPrompt(prompt));

  Future<Uint8List> _speakPrompt(String prompt) async {
    await _ensureConnected();
    final completer = Completer<Uint8List>();
    _audioPending = completer;
    _audio = BytesBuilder();
    _reply.clear();

    try {
      _send({
        'type': 'conversation.item.create',
        'item': {
          'type': 'message',
          'role': 'user',
          'content': [
            {'type': 'input_text', 'text': prompt},
          ],
        },
      });
      _send({'type': 'response.create'});
    } catch (error) {
      _audioPending = null;
      completer.completeError(error);
    }
    return completer.future.timeout(const Duration(seconds: 60));
  }

  void _send(Map<String, Object?> event) {
    final socket = _socket;
    if (socket == null) {
      throw StateError('千问实时语音未连接');
    }
    socket.send(jsonEncode(event));
  }

  void _failPending(String message) {
    final pending = _pending;
    _pending = null;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(Exception(message));
    }
    final audioPending = _audioPending;
    _audioPending = null;
    if (audioPending != null && !audioPending.isCompleted) {
      audioPending.completeError(Exception(message));
    }
  }

  /// 当前是否有可用的连接。断开或出错后为 false，下一次提问会重新建立会话。
  bool get isConnected => _socket != null && !_disposed;

  void _resetConnection() {
    _sessionReady = null;
    _reply.clear();
    _audio = BytesBuilder();
    _sub?.cancel();
    _sub = null;
    _socket = null;
  }

  Future<void> dispose() async {
    _disposed = true;
    _failPending('已关闭');
    await _sub?.cancel();
    await _socket?.close();
    _sub = null;
    _socket = null;
    _sessionReady = null;
  }
}
