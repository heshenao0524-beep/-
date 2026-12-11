import '../../models/qwen_live_credential.dart';
import 'coach_voice.dart';
import '../live/live_socket.dart';

export 'coach_voice.dart';

/// A short-lived Qianwen platform token is scoped to its issuer. Select the
/// coach model only at that issuer's official Realtime endpoint.
Future<LiveTransport> openCoachOmniSocket({
  required QwenLiveCredential credential,
  required String model,
  WebSocketDial? dial,
}) {
  final issuer = Uri.tryParse(credential.websocketUrl);
  if (model != coachRealtimeModel ||
      issuer == null ||
      issuer.scheme != 'wss' ||
      issuer.authority != coachRealtimeHost ||
      issuer.hasFragment ||
      !{'/api-ws/v1/realtime', '/api-ws/v1/live'}.contains(issuer.path) ||
      credential.tokenType.toLowerCase() != 'bearer' ||
      !RegExp(r'^st-[A-Za-z0-9_.-]+$').hasMatch(credential.token)) {
    throw const FormatException('教练语音需要千问平台签发的临时凭证');
  }
  return connectQwenTransport(
    Uri.parse(coachRealtimeUrl),
    credential.authorizationHeader,
    dial: dial,
  );
}
