/// Live has two model IDs: the gateway in the URL and the foreground voice in
/// session.update. Passing the preview ID in the URL is not equivalent.
const liveVoiceModel = 'qwen-audio-4.0-realtime-preview';
const liveGatewayModel = 'qwen-audio-3.1-live';
// 千问 AI 开发平台和阿里云百炼是两个不同的鉴权域；不要推测或串用凭证。
const qianwenLiveHost = 'maas.qianwenaiapi.com';
const qianwenLiveUrl =
    'wss://$qianwenLiveHost/api-ws/v1/live?model=$liveGatewayModel';
const supportedLiveRegions = {'cn-beijing', 'ap-southeast-1'};

Uri liveEndpoint(String workspace, String region) {
  if (!RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$').hasMatch(workspace) ||
      workspace.toLowerCase() == 'workspaceid' ||
      !supportedLiveRegions.contains(region)) {
    throw const FormatException('请配置有效的百炼业务空间 ID 和同地域的 Live 服务');
  }
  return Uri(
    scheme: 'wss',
    host: '$workspace.$region.maas.aliyuncs.com',
    path: '/api-ws/v1/live',
    queryParameters: {'model': liveGatewayModel},
  );
}

/// Never send the bearer token to a hostname inferred from arbitrary URL text.
Uri verifiedLiveEndpoint(Uri uri) {
  if (uri.scheme != 'wss' ||
      uri.authority.contains('@') ||
      uri.hasPort ||
      uri.path != '/api-ws/v1/live' ||
      uri.hasFragment) {
    throw const FormatException('无效的 Live 网关地址');
  }
  if (uri.host == qianwenLiveHost) return Uri.parse(qianwenLiveUrl);
  final labels = uri.host.split('.');
  if (labels.length != 5 || labels.skip(2).join('.') != 'maas.aliyuncs.com') {
    throw const FormatException('未知的 Live 网关');
  }
  return liveEndpoint(labels[0], labels[1]);
}

const defaultLiveModel = liveGatewayModel;
const linaLiveVoice = 'qingyou';
