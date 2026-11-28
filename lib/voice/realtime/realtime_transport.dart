import 'dart:async';
import 'dart:io';

import '../../api/business/qwen_realtime_api.dart';
import '../qwen_realtime_client.dart';
import '../../models/qwen_realtime_credential.dart';
import '../../utils/lina_log.dart';

/// 与千问之间的 JSON 文本通道。抽出来是为了让桥接层可以用假通道做单测。
abstract interface class RealtimeTransport {
  Stream<String> get messages;
  void send(String json);
  Future<void> close();
}

typedef TransportFactory = Future<RealtimeTransport> Function();

/// 握手超时：服务端或网络没响应时不能一直挂着。
const realtimeConnectTimeout = Duration(seconds: 10);

/// 心跳间隔：连接悄悄断了（切网、息屏）时，靠它让底层发现并关闭，上层才能收到断线事件。
const realtimePingInterval = Duration(seconds: 20);

/// 握手是不是被服务端以凭证问题拒绝（401/403，dart:io 报 “was not upgraded to websocket”）。
bool isCredentialRejection(Object error) {
  if (error is TimeoutException) return false;
  final text = error.toString().toLowerCase();
  return text.contains('not upgraded to websocket') ||
      // 状态码要成词匹配，免得把端口号、地址里的 401/403 当成凭证被拒。
      RegExp(r'(?<!\d)40[13](?!\d)').hasMatch(text) ||
      text.contains('unauthorized') ||
      text.contains('forbidden');
}

/// 取凭证、建连；握手被拒绝时强制刷新一次凭证再试一次（缓存的凭证可能已被后台作废）。
/// 超时不重试。超时后才建成的连接交给 [onLate] 关掉，免得泄漏。
Future<T> connectWithCredentialRetry<T>({
  required Future<QwenRealtimeCredential> Function({bool forceRefresh}) fetch,
  required Future<T> Function(QwenRealtimeCredential credential) open,
  Duration timeout = realtimeConnectTimeout,
  void Function(T late)? onLate,
}) async {
  Future<T> attempt(bool forceRefresh) async {
    final QwenRealtimeCredential credential;
    try {
      credential = await fetch(forceRefresh: forceRefresh);
      // 只记剩余有效期，不记凭证本身。
      linaLog('net', '语音凭证可用，剩余 ${credential.remainingSeconds} 秒');
    } catch (e) {
      linaLog('net', '取语音凭证失败：${e.runtimeType}: $e');
      rethrow;
    }
    final future = open(credential);
    try {
      return await future.timeout(timeout);
    } on TimeoutException {
      if (onLate != null) {
        unawaited(future.then(onLate, onError: (Object _) {}));
      } else {
        unawaited(future.then((_) {}, onError: (Object _) {}));
      }
      rethrow;
    }
  }

  try {
    return await attempt(false);
  } catch (e) {
    if (!isCredentialRejection(e)) {
      linaLog('net', '语音服务连接失败：${e.runtimeType}: $e');
      rethrow;
    }
    linaLog('net', '语音凭证被拒绝，刷新后重试一次');
    try {
      return await attempt(true);
    } catch (e2) {
      linaLog('net', '语音服务连接失败：${e2.runtimeType}: $e2');
      rethrow;
    }
  }
}

/// 真实 WebSocket 通道：用后台下发的临时凭证建连，模型换成 flash。
Future<RealtimeTransport> connectQwenTransport({
  String model = QwenRealtimeClient.defaultModel,
}) {
  return connectWithCredentialRetry<WebSocket>(
    fetch: ({bool forceRefresh = false}) =>
        fetchQwenRealtimeCredential(forceRefresh: forceRefresh),
    open: (credential) {
      final url = QwenRealtimeClient.applyModel(credential.websocketUrl, model);
      // 只记主机和模型，不记路径里的其他参数，更不记凭证。
      final u = Uri.tryParse(url);
      linaLog('net', '连接语音服务 ${u?.host} model=${u?.queryParameters['model']}');
      return WebSocket.connect(
        url,
        headers: {'Authorization': credential.authorizationHeader},
      );
    },
    onLate: (socket) => unawaited(socket.close().catchError((Object _) {})),
  ).then((socket) {
    socket.pingInterval = realtimePingInterval;
    return _SocketTransport(socket);
  });
}

class _SocketTransport implements RealtimeTransport {
  _SocketTransport(this._socket);

  final WebSocket _socket;

  @override
  Stream<String> get messages =>
      _socket.where((e) => e is String).cast<String>();

  @override
  void send(String json) => _socket.add(json);

  @override
  Future<void> close() => _socket.close();
}
