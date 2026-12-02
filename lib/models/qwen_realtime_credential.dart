/// 千问实时语音临时凭证，对应后台 `QwenRealtimeCredential`。
///
/// 后台用永久 API Key 换取短期临时 Key（最长 30 分钟）再下发，
/// 客户端拿 [token] 放进 WebSocket 握手请求头：`Authorization: Bearer <token>`。
class QwenRealtimeCredential {
  const QwenRealtimeCredential({
    this.model = '',
    this.token = '',
    this.tokenType = 'Bearer',
    this.expiresAt = 0,
    this.expiresIn = 0,
    this.issuedAt = 0,
    this.websocketUrl = '',
    this.workspaceId = '',
    this.region = '',
  });

  /// 模型名称，如 qwen-audio-3.1-realtime-plus。
  final String model;

  /// 临时 API Key，形如 `st-****`。
  final String token;

  /// 令牌类型，固定 Bearer。
  final String tokenType;

  /// 过期时间，UNIX 时间戳（秒）。
  final int expiresAt;

  /// 签发时给定的有效期（秒）。
  final int expiresIn;

  /// 签发时间，UNIX 时间戳（秒）。
  final int issuedAt;

  /// WebSocket 接入地址（已带 model 查询参数）。
  final String websocketUrl;

  final String workspaceId;
  final String region;

  factory QwenRealtimeCredential.fromJson(Map<String, Object?> json) {
    return QwenRealtimeCredential(
      model: _asText(json['model']) ?? '',
      token: _asText(json['token']) ?? '',
      tokenType: _asText(json['tokenType']) ?? 'Bearer',
      expiresAt: _asInt(json['expiresAt']) ?? 0,
      expiresIn: _asInt(json['expiresIn']) ?? 0,
      issuedAt: _asInt(json['issuedAt']) ?? 0,
      websocketUrl: _asText(json['websocketUrl']) ?? '',
      workspaceId: _asText(json['workspaceId']) ?? '',
      region: _asText(json['region']) ?? '',
    );
  }

  /// WebSocket 握手用的 Authorization 头值。
  String get authorizationHeader => '$tokenType $token';

  /// 距离过期还剩多少秒；小于等于 0 表示已过期（或后台未返回过期时间）。
  int get remainingSeconds {
    if (expiresAt <= 0) {
      return 0;
    }
    final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return expiresAt - nowSeconds;
  }

  bool get isExpired => remainingSeconds <= 0;

  @override
  String toString() =>
      'QwenRealtimeCredential(model: $model, expiresIn: ${expiresIn}s, '
      'remaining: ${remainingSeconds}s)';
}

String? _asText(Object? value) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? null : text;
}

int? _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return int.tryParse(value?.toString() ?? '');
}
