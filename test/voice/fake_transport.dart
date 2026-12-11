import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_lina/models/qwen_live_credential.dart';
import '../../tool/diagnostics/legacy_live/live_endpoint.dart';
import 'package:flutter_lina/voice/live/live_socket.dart';

Future<QwenLiveCredential> stubCredential({bool forceRefresh = false}) =>
    Future.value(
      const QwenLiveCredential(
        token: 'st-test',
        websocketUrl: qianwenLiveUrl,
      ),
    );

/// 20ms 的有效非静音 24kHz PCM16 帧（振幅 0x1010 > Live 噪声门限 512）。
Uint8List signalPcm([int bytes = 960]) =>
    Uint8List(bytes)..fillRange(0, bytes, 16);

/// 模拟千问 Live 网关的假通道。
class FakeTransport implements LiveTransport {
  FakeTransport({this.autoReply = true});

  final controller = StreamController<String>.broadcast(sync: true);
  final sent = <Map<String, Object?>>[];
  bool closed = false;

  /// 收到客户端事件后自动回服务端确认（session.updated / session.closed）。
  final bool autoReply;

  /// 设了它，下一个 session.update 回这个 error 事件，不回 session.updated。
  Map<String, Object?>? sessionError;

  /// 设了它，下一个 session.item.create 回这个 error 事件。
  Map<String, Object?>? itemError;

  var _seq = 0;
  bool _firing = false;

  @override
  Stream<String> get messages => controller.stream;

  @override
  void send(String json) {
    final msg = Map<String, Object?>.from(jsonDecode(json) as Map);
    sent.add(msg);
    if (!autoReply) return;
    switch (msg['type']) {
      case 'session.update':
        final err = sessionError;
        if (err != null) {
          sessionError = null;
          emit('error', {'error': err});
        } else {
          final session = Map<String, Object?>.from(
            (msg['session'] as Map?) ?? const {},
          );
          session.putIfAbsent('model', () => liveVoiceModel);
          session.putIfAbsent('delegation', () => const {'type': 'client'});
          emit('session.updated', {'session': session});
        }
      case 'session.item.create':
        final err = itemError;
        if (err != null) {
          itemError = null;
          emit('error', {'error': err});
        }
      case 'session.close':
        emit('session.closed');
    }
  }

  @override
  Future<void> close() async {
    closed = true;
    await controller.close();
  }

  /// 发一条服务端事件。[fields] 直接并进顶层 JSON。
  void emit(String type, [Map<String, Object?> fields = const {}]) {
    if (controller.isClosed) return;
    final raw = jsonEncode({'event_id': 'e${_seq++}', 'type': type, ...fields});
    if (_firing) {
      scheduleMicrotask(() => _deliver(raw));
      return;
    }
    _deliver(raw);
  }

  void _deliver(String raw) {
    if (controller.isClosed) return;
    _firing = true;
    try {
      controller.add(raw);
    } finally {
      _firing = false;
    }
  }

  List<Map<String, Object?>> sentOf(String type) => [
    for (final m in sent)
      if (m['type'] == type) m,
  ];

  /// 客户端通过 `session.item.create` 发送的用户文本提示。
  List<String> get prompts => [
    for (final m in sentOf('session.item.create'))
      if ((m['item'] as Map)['type'] == 'message')
        ((m['item'] as Map)['content'] as List).first['text'] as String,
  ];

  /// 客户端通过 `session.item.create` 回传的工具调用结果条目。
  List<Map<String, Object?>> get toolOutputs => [
    for (final m in sentOf('session.item.create'))
      if ((m['item'] as Map)['type'] == 'function_call_output')
        Map<String, Object?>.from(m['item'] as Map),
  ];

  /// 模拟 Live 上行 ASR 增量。
  void input(String text, [int at = 0]) =>
      emit('session.input_transcript.delta', {
        'delta': text,
        'start_ms': at,
        'end_ms': at,
      });

  /// 模拟 Live 下行只发字幕增量（无音频）。
  void subtitle(String text, [int at = 0]) =>
      emit('session.output_transcript.delta', {
        'delta': text,
        'start_ms': at,
        'end_ms': at,
      });

  /// 模拟 Live 下行同时发字幕与有效音频帧。
  void voice(String text, [int at = 0, Uint8List? pcm]) {
    if (text.isNotEmpty) {
      subtitle(text, at);
    }
    final bytes = pcm ?? signalPcm();
    emit('session.output_audio.delta', {
      'delta': base64Encode(bytes),
      'start_ms': at,
      'end_ms': at + bytes.length ~/ 48,
    });
  }

  /// 模拟 Live 前台结构化函数调用。
  void tool(
    String callId, {
    String name = 'confirm_ready',
    String args = '{}',
  }) => emit('session.event', {
    'event': {
      'type': 'response.output_item.added',
      'item': {
        'type': 'function_call',
        'name': name,
        'call_id': callId,
        'status': 'completed',
        'arguments': args,
      },
    },
  });

  /// 连接断掉（服务端关连接、网络断）。
  void drop() {
    closed = true;
    if (!controller.isClosed) controller.close();
  }
}

/// 始终返回同一个假通道的工厂（只建一次连接的测试用）。
TransportFactory transportFor(FakeTransport t) =>
    ({required credential, required model}) async => t;

/// 两个假通道轮流用的工厂：第一次建连给 [first]，之后建连给 [second]。
TransportFactory transportChain(FakeTransport first, FakeTransport second) {
  var opens = 0;
  return ({required credential, required model}) async =>
      opens++ == 0 ? first : second;
}
