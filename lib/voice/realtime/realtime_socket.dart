import 'dart:async';
import 'dart:io';

import '../../api/business/qwen_realtime_api.dart';
import '../../models/qwen_realtime_credential.dart';
import '../../utils/lina_log.dart';
import 'credential_retry.dart';

/// 与千问之间的 JSON 文本通道。抽出来是为了让协议层可以用假通道做单测。
abstract interface class RealtimeTransport {
  Stream<String> get messages;
  void send(String json);
  Future<void> close();
}

typedef TransportFactory =
    Future<RealtimeTransport> Function({
      required QwenRealtimeCredential credential,
      required String model,
    });

typedef WebSocketDial = Future<WebSocket> Function(Uri uri, String authorization);

/// 调试包备用：本机 `flutter build --dart-define=LINA_QWEN_API_KEY=<长期 Key>`。
/// 长期 Key 只在编译时注入，不进仓库、不进日志。正式包不传，走后台下发的临时 Key。
const qwenDebugApiKey = String.fromEnvironment('LINA_QWEN_API_KEY');
const qwenDefaultWsUrl =
    'wss://dashscope.aliyuncs.com/api-ws/v1/realtime?model=qwen-audio-3.1-realtime-flash';

Future<QwenRealtimeCredential> fetchRealtimeCredential({
  bool forceRefresh = false,
}) async {
  if (qwenDebugApiKey.isNotEmpty) {
    return const QwenRealtimeCredential(
      model: 'qwen-audio-3.1-realtime-flash',
      token: qwenDebugApiKey,
      websocketUrl: qwenDefaultWsUrl,
    );
  }
  return fetchQwenRealtimeCredential(forceRefresh: forceRefresh);
}

/// 后台下发的地址带的是别的模型，换成 [model]，其余查询参数保留。
String applyRealtimeModel(String url, String model) {
  final uri = Uri.parse(url);
  return uri
      .replace(queryParameters: {...uri.queryParameters, 'model': model})
      .toString();
}

/// 用凭证建连。凭证重试（被拒强刷一次、握手 10 秒超时、迟到连接关掉）
/// 由调用方通过 [connectWithCredentialRetry] 负责，这里只管一次握手。
Future<RealtimeTransport> openQwenSocket({
  required QwenRealtimeCredential credential,
  required String model,
  WebSocketDial? dial,
}) async {
  final uri = Uri.parse(applyRealtimeModel(credential.websocketUrl, model));
  // 只记主机和模型，不记凭证。
  linaLog('net', '连接语音服务 ${uri.host} model=$model');
  final socket = await (dial ?? _dial)(uri, credential.authorizationHeader);
  socket.pingInterval = realtimePingInterval;
  return _SocketTransport(socket);
}

Future<WebSocket> _dial(Uri uri, String authorization) =>
    WebSocket.connect(uri.toString(), headers: {'Authorization': authorization});

class _SocketTransport implements RealtimeTransport {
  _SocketTransport(this._socket);

  final WebSocket _socket;

  @override
  Stream<String> get messages => _socket.where((e) => e is String).cast<String>();

  @override
  void send(String json) => _socket.add(json);

  @override
  Future<void> close() => _socket.close();
}