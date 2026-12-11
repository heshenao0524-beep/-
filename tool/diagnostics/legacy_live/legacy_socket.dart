import 'package:flutter_lina/models/qwen_live_credential.dart';
import 'package:flutter_lina/utils/lina_log.dart';
import 'package:flutter_lina/voice/live/live_socket.dart';
import 'live_endpoint.dart';

const _qianwenLegacyEndpoint = 'wss://$qianwenLiveHost/api-ws/v1/realtime';
final _temporaryToken = RegExp(r'^st-[A-Za-z0-9_.-]+$');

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
