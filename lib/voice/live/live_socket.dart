import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:path_provider/path_provider.dart';

import '../../api/business/qwen_live_api.dart';
import '../../models/qwen_live_credential.dart';
import '../../utils/lina_log.dart';
import 'credential_retry.dart';
import 'live_endpoint.dart';

/// 与千问 Live 网关之间的 JSON 文本通道。抽出来是为了让协议层可以用假通道做单测。
abstract interface class LiveTransport {
  Stream<String> get messages;
  void send(String json);
  Future<void> close();
}

typedef TransportFactory =
    Future<LiveTransport> Function({
      required QwenLiveCredential credential,
      required String model,
    });

typedef WebSocketDial =
    Future<WebSocket> Function(Uri uri, String authorization);

/// USB device acceptance only. No long-lived service key in a Dart define or APK.
const useLiveDeviceToken =
    kDebugMode && bool.fromEnvironment('LINA_LIVE_DEVICE_TEST');
const liveDeviceTokenFile = 'qianwen-live-test.json';
final _temporaryToken = RegExp(r'^st-[A-Za-z0-9_.-]+$');
const _qianwenLegacyEndpoint = 'wss://$qianwenLiveHost/api-ws/v1/realtime';

QwenLiveCredential parseLiveDeviceToken(String raw, int nowSeconds) {
  final value = jsonDecode(raw);
  if (value is! Map ||
      value['token'] is! String ||
      value['expires_at'] is! int ||
      !_temporaryToken.hasMatch(value['token'] as String)) {
    throw const FormatException('需要千问平台短期测试凭证');
  }
  final expires = value['expires_at'] as int;
  if (expires <= nowSeconds || expires > nowSeconds + 1860) {
    throw const FormatException('测试凭证已过期或有效期异常，请从测试机重新签发');
  }
  return QwenLiveCredential(
    model: liveGatewayModel,
    websocketUrl: qianwenLiveUrl,
    token: value['token'] as String,
    expiresAt: expires,
  );
}

Future<QwenLiveCredential> fetchLiveCredential({
  bool forceRefresh = false,
}) async {
  if (useLiveDeviceToken && Platform.isAndroid) {
    final file = File(
      '${(await getTemporaryDirectory()).path}/$liveDeviceTokenFile',
    );
    if (!await file.exists()) throw StateError('手机未配置千问临时测试凭证');
    return parseLiveDeviceToken(
      await file.readAsString(),
      DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
  }
  return fetchQwenLiveCredential(forceRefresh: forceRefresh);
}

/// 用凭证建立 Live WebSocket 连接。凭证重试（被拒强刷一次、握手 10 秒超时、
/// 迟到连接关掉）由调用方通过 [connectWithCredentialRetry] 负责，这里只管一次握手。
Future<LiveTransport> openQwenSocket({
  required QwenLiveCredential credential,
  required String model,
  WebSocketDial? dial,
}) async {
  if (model != liveGatewayModel && model != liveVoiceModel) {
    throw const FormatException('仅支持 Live 语音模型');
  }
  final backend = Uri.parse(credential.websocketUrl);
  const buildWorkspace = String.fromEnvironment('LINA_QWEN_WORKSPACE_ID');
  const buildRegion = String.fromEnvironment('LINA_QWEN_REGION');
  // Lina's backend still labels some Qianwen platform tokens with its legacy
  // URL. Qianwen accepts those short-lived tokens at the same host's Live
  // gateway. Never infer a tenant/region or send them to a different host.
  final canUseQianwenLive =
      credential.workspaceId.isEmpty &&
      credential.region.isEmpty &&
      buildWorkspace.isEmpty &&
      buildRegion.isEmpty &&
      (credential.websocketUrl == _qianwenLegacyEndpoint ||
          credential.websocketUrl.startsWith('$_qianwenLegacyEndpoint?')) &&
      !backend.hasFragment &&
      credential.tokenType.toLowerCase() == 'bearer' &&
      _temporaryToken.hasMatch(credential.token);

  // Configuration sources are atomic; never combine two tenants or regions.
  final candidates = [
    if (backend.path == '/api-ws/v1/live') verifiedLiveEndpoint(backend),
    if (canUseQianwenLive) Uri.parse(qianwenLiveUrl),
    if (credential.workspaceId.isNotEmpty || credential.region.isNotEmpty)
      liveEndpoint(credential.workspaceId, credential.region),
    if (buildWorkspace.isNotEmpty || buildRegion.isNotEmpty)
      liveEndpoint(buildWorkspace, buildRegion),
  ];
  if (candidates.isEmpty || candidates.toSet().length != 1) {
    throw const FormatException('未收到有效且一致的 Live 网关或百炼业务空间配置');
  }
  final uri = candidates.first;
  // 只记主机和模型，不记凭证。
  linaLog('net', '连接语音服务 Live model=$liveGatewayModel');
  return connectQwenTransport(uri, credential.authorizationHeader, dial: dial);
}

Future<LiveTransport> connectQwenTransport(Uri uri, String authorization, {WebSocketDial? dial}) async {
  final socket = await (dial ?? _dial)(uri, authorization);
  socket.pingInterval = livePingInterval;
  return _SocketTransport(socket);
}

Future<WebSocket> _dial(Uri uri, String authorization) => WebSocket.connect(
  uri.toString(),
  headers: {'Authorization': authorization},
);

class _SocketTransport implements LiveTransport {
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
