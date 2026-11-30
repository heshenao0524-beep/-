import 'dart:async';
import 'dart:convert';

import 'package:flutter_lina/models/qwen_realtime_credential.dart';
import 'package:flutter_lina/voice/realtime/realtime_socket.dart';

Future<QwenRealtimeCredential> stubCredential({bool forceRefresh = false}) =>
    Future.value(
      const QwenRealtimeCredential(
        token: 'st-test',
        websocketUrl: 'wss://h.test/api-ws/v1/realtime?model=plus',
      ),
    );

/// 像真服务端一样回应客户端事件的假通道。
class FakeTransport implements RealtimeTransport {
  FakeTransport({this.autoReply = true}) {
    // 真服务端建连后立刻发 session.created：等有人监听再发，免得早一步丢了。
    controller.onListen = () {
      scheduleMicrotask(() => emit('session.created', {'session': {'id': 's1'}}));
    };
  }

  final controller = StreamController<String>.broadcast(sync: true);
  final sent = <Map<String, Object?>>[];
  bool closed = false;

  /// 收到客户端事件后自动回服务端事件（session.updated / item.created）。
  final bool autoReply;

  /// 设了它，下一个 session.update 回这个 error 事件，不回 session.updated。
  Map<String, Object?>? sessionError;

  /// 设了它，下一个 response.create 回这个 error 事件。
  Map<String, Object?>? responseError;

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
          emit('session.updated', {'session': msg['session']});
        }
      case 'conversation.item.create':
        emit('conversation.item.created', {'item': msg['item']});
      case 'response.create':
        final err = responseError;
        if (err != null) {
          responseError = null;
          emit('error', {'error': err});
        }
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
    // 客户端在处理事件时又发了消息（插话时写系统消息），同步广播流不能嵌套派发，
    // 挪到微任务：真通道本来就是异步的。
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

  /// 模拟服务端：开始一条回复，给一句字幕，结束。
  void replyText(String text, {String responseId = 'r1', String status = 'completed'}) {
    emit('response.created', {'response': {'id': responseId}});
    emit('response.output_item.added', {
      'response_id': responseId,
      'output_index': 0,
      'item': {'type': 'message', 'role': 'assistant'},
    });
    emit('response.audio_transcript.done', {'response_id': responseId, 'transcript': text});
    emit('response.done', {'response': {'id': responseId, 'status': status}});
  }

  /// 模拟服务端：开始一条回复，给字幕和音频，结束。
  void replyAudio(String text, List<int> pcm, {String responseId = 'r1'}) {
    emit('response.created', {'response': {'id': responseId}});
    emit('response.audio_transcript.done', {'response_id': responseId, 'transcript': text});
    emit('response.audio.delta', {
      'response_id': responseId,
      'delta': base64Encode(pcm),
    });
    emit('response.done', {'response': {'id': responseId, 'status': 'completed'}});
  }

  /// 连接断掉（服务端关连接、网络断）。
  void drop() {
    if (!controller.isClosed) controller.close();
  }
}

/// 始终返回同一个假通道的工厂（只建一次连接的测试用）。
TransportFactory transportFor(FakeTransport t) =>
    ({required credential, required model}) async => t;

/// 两个假通道轮流用的工厂：第一个关了就换第二个（重连、rollover 的测试用）。
TransportFactory transportChain(FakeTransport first, FakeTransport second) =>
    ({required credential, required model}) async =>
        first.closed ? second : first;