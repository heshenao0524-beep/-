import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:path_provider/path_provider.dart';

import '../../api/business/qwen_realtime_api.dart';
import '../../models/qwen_realtime_credential.dart';
import '../../utils/lina_log.dart';
import 'credential_retry.dart';
import 'live_endpoint.dart';

/// 与千问之间的 JSON 文本通道。抽出来是为了让协议层可以用假通道做单测。
abstract interface class RealtimeTransport {
  Stream<String> get messages;
  void send(String json);
  Future<void> close();
}

/// Marker for the actual negotiated wire dialect (including injected test wires).
abstract interface class LiveWire implements RealtimeTransport {}

typedef TransportFactory =
    Future<RealtimeTransport> Function({
      required QwenRealtimeCredential credential,
      required String model,
    });

typedef WebSocketDial =
    Future<WebSocket> Function(Uri uri, String authorization);

/// USB device acceptance only. No long-lived service key in a Dart define or APK.
const useLiveDeviceToken =
    kDebugMode && bool.fromEnvironment('LINA_LIVE_DEVICE_TEST');
const liveDeviceTokenFile = 'qianwen-live-test.json';

QwenRealtimeCredential parseLiveDeviceToken(String raw, int nowSeconds) {
  final value = jsonDecode(raw);
  if (value is! Map ||
      value['token'] is! String ||
      value['expires_at'] is! int ||
      !RegExp(r'^st-[A-Za-z0-9_.-]+$').hasMatch(value['token'] as String)) {
    throw const FormatException('需要千问平台短期测试凭证');
  }
  final expires = value['expires_at'] as int;
  if (expires <= nowSeconds || expires > nowSeconds + 1860) {
    throw const FormatException('测试凭证已过期或有效期异常，请从测试机重新签发');
  }
  return QwenRealtimeCredential(
    model: liveVoiceModel,
    websocketUrl: qianwenLiveUrl,
    token: value['token'] as String,
    expiresAt: expires,
  );
}

Future<QwenRealtimeCredential> fetchRealtimeCredential({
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
  final backend = Uri.parse(credential.websocketUrl);
  const buildWorkspace = String.fromEnvironment('LINA_QWEN_WORKSPACE_ID');
  const buildRegion = String.fromEnvironment('LINA_QWEN_REGION');
  const allowLegacy = bool.fromEnvironment('LINA_QWEN_ALLOW_LEGACY');
  final wantsLive = model == liveVoiceModel;
  final configured =
      buildWorkspace.isNotEmpty ||
      buildRegion.isNotEmpty ||
      credential.workspaceId.isNotEmpty ||
      credential.region.isNotEmpty ||
      backend.path == '/api-ws/v1/live' ||
      credential.model == liveVoiceModel ||
      credential.model == liveGatewayModel;
  final live = wantsLive && (configured || !allowLegacy);
  final Uri uri;
  if (live) {
    // Configuration sources are atomic; never combine two tenants or regions.
    final candidates = [
      if (backend.path == '/api-ws/v1/live') verifiedLiveEndpoint(backend),
      if (credential.workspaceId.isNotEmpty || credential.region.isNotEmpty)
        liveEndpoint(credential.workspaceId, credential.region),
      if (buildWorkspace.isNotEmpty || buildRegion.isNotEmpty)
        liveEndpoint(buildWorkspace, buildRegion),
    ];
    if (candidates.isEmpty || candidates.toSet().length != 1) {
      throw const FormatException('未收到有效且一致的 Live 网关或百炼业务空间配置');
    }
    uri = candidates.first;
  } else {
    if (backend.path != '/api-ws/v1/realtime') {
      throw const FormatException('凭证地址与 Realtime 协议不匹配');
    }
    uri = Uri.parse(
      applyRealtimeModel(
        credential.websocketUrl,
        wantsLive ? legacyVoiceModel : model,
      ),
    );
  }
  // 只记主机和模型，不记凭证。
  linaLog(
    'net',
    '连接语音服务 ${live ? 'Live' : 'Realtime'} model=${live ? liveVoiceModel : uri.queryParameters['model']}',
  );
  final socket = await (dial ?? _dial)(uri, credential.authorizationHeader);
  socket.pingInterval = realtimePingInterval;
  return live ? _LiveSocket(socket) : _SocketTransport(socket);
}

Future<WebSocket> _dial(Uri uri, String authorization) => WebSocket.connect(
  uri.toString(),
  headers: {'Authorization': authorization},
);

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

class _LiveSocket extends _SocketTransport implements LiveWire {
  _LiveSocket(super.socket);
}
