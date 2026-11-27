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

/// 真实 WebSocket 通道：用后台下发的临时凭证建连，模型换成 flash。
Future<RealtimeTransport> connectQwenTransport({
  String model = QwenRealtimeClient.defaultModel,
}) async {
  final QwenRealtimeCredential credential;
  try {
    credential = await fetchQwenRealtimeCredential();
    // 只记剩余有效期，不记凭证本身。
    linaLog('net', '语音凭证可用，剩余 ${credential.remainingSeconds} 秒');
  } catch (e) {
    linaLog('net', '取语音凭证失败：${e.runtimeType}: $e');
    rethrow;
  }
  final url = QwenRealtimeClient.applyModel(credential.websocketUrl, model);
  // 只记主机和模型，不记路径里的其他参数，更不记凭证。
  final u = Uri.tryParse(url);
  linaLog('net', '连接语音服务 ${u?.host} model=${u?.queryParameters['model']}');
  try {
    final socket = await WebSocket.connect(
      url,
      headers: {'Authorization': credential.authorizationHeader},
    );
    return _SocketTransport(socket);
  } catch (e) {
    linaLog('net', '语音服务连接失败：${e.runtimeType}: $e');
    rethrow;
  }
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
