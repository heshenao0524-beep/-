import '../../models/qwen_live_credential.dart';
import '../live/live_endpoint.dart' show qianwenLiveHost;
import '../live/live_socket.dart';

/// The Realtime voice variant has no deep-thinking mode.
const omniTrainingModel = 'qwen3.8-omni-flash-realtime';

/// A short-lived Qianwen platform token is scoped to its issuer. Select the
/// training model only at that issuer's official Realtime endpoint.
Future<LiveTransport> openTrainingOmniSocket({
  required QwenLiveCredential credential,
  required String model,
  WebSocketDial? dial,
}) {
  final issuer = Uri.tryParse(credential.websocketUrl);
  if (model != omniTrainingModel ||
      issuer == null ||
      issuer.scheme != 'wss' ||
      issuer.authority != qianwenLiveHost ||
      issuer.hasFragment ||
      !{'/api-ws/v1/realtime', '/api-ws/v1/live'}.contains(issuer.path) ||
      credential.tokenType.toLowerCase() != 'bearer' ||
      !RegExp(r'^st-[A-Za-z0-9_.-]+$').hasMatch(credential.token)) {
    throw const FormatException('训练语音需要千问平台签发的临时凭证');
  }
  final endpoint = Uri(
    scheme: 'wss',
    host: qianwenLiveHost,
    path: '/api-ws/v1/realtime',
    queryParameters: {'model': model},
  );
  return connectQwenTransport(
    endpoint,
    credential.authorizationHeader,
    dial: dial,
  );
}
