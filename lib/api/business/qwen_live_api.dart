import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter_dotenv/flutter_dotenv.dart';

import '../../models/qwen_live_credential.dart';
import '../../network/lina_api_client.dart';
import '../../voice/omni/coach_voice.dart';

/// 千问实时语音临时凭证（`POST /app/qwen/realtime/credential`）。
///
/// 后台 `QwenRealtimeController` 用永久 Key 换取最长 30 分钟的临时凭证，
/// 临时 Key 只在短连接期间有效，客户端不要持久化。
class QwenLiveApi {
  const QwenLiveApi(this._client, {this.allowDevEnvKey = false});

  static final instance = QwenLiveApi(
    LiNaApiClient.instance,
    allowDevEnvKey: true,
  );

  final LiNaApiClient _client;
  final bool allowDevEnvKey;

  Future<QwenLiveCredential> fetchCredential() async {
    final devKey = kDebugMode && allowDevEnvKey && dotenv.isInitialized
        ? (dotenv.maybeGet('QIANWEN_API_KEY')?.trim() ?? '')
        : '';
    if (devKey.isNotEmpty) {
      return _exchangeDevToken(devKey);
    }
    final response = await _client.post('/app/qwen/realtime/credential');
    final data = response['data'];
    if (data is Map) {
      return QwenLiveCredential.fromJson(Map<String, Object?>.from(data));
    }
    throw const LiNaRequestException('获取实时语音凭证失败：服务端未返回凭证');
  }

  /// 仅 Debug 联调：后端未接通时，用 `.env` 中的 `QIANWEN_API_KEY` 向千问平台换取 30 分钟短期 `st-` 令牌，
  /// 配合 [QwenLiveCredentialStore] 临期自动刷新续期。
  Future<QwenLiveCredential> _exchangeDevToken(String apiKey) async {
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await http.postUrl(
        Uri.parse(
          'https://$coachRealtimeHost/api/v1/tokens?expire_in_seconds=1800',
        ),
      );
      req.followRedirects = false;
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $apiKey');
      req.contentLength = 0;
      final res = await req.close().timeout(const Duration(seconds: 12));
      final body = await utf8.decodeStream(res);
      if (res.statusCode != 200) {
        throw LiNaRequestException('千问临时凭证签发失败（HTTP ${res.statusCode}）');
      }
      final data = jsonDecode(body);
      if (data is! Map) {
        throw const LiNaRequestException('千问临时凭证响应格式异常');
      }
      final token = '${data['token'] ?? ''}'.trim();
      final expiresAt = data['expires_at'] is int
          ? data['expires_at'] as int
          : int.tryParse('${data['expires_at'] ?? ''}') ?? 0;
      if (!token.startsWith('st-') || expiresAt <= 0) {
        throw const LiNaRequestException('未收到有效的千问短期 st- 凭证');
      }
      return QwenLiveCredential(
        model: coachRealtimeModel,
        token: token,
        expiresAt: expiresAt,
        expiresIn: 1800,
        websocketUrl: coachRealtimeUrl,
      );
    } finally {
      http.close(force: false);
    }
  }
}

/// 凭证缓存：整个 App 共用一份临时 Key，临近过期自动续期，并发调用合并成一次请求。
///
/// 后台每次下发都有 30 分钟有效期，没必要每次连接都重新申请（还会触发限流），
/// 所以这里默认复用，[refreshAheadSeconds] 是提前续期的安全余量。
class QwenLiveCredentialStore {
  QwenLiveCredentialStore(this._api, {this.refreshAheadSeconds = 60});

  final QwenLiveApi _api;
  final int refreshAheadSeconds;

  QwenLiveCredential? _cached;
  Future<QwenLiveCredential>? _inFlight;

  QwenLiveCredential? get cached => _cached;

  Future<QwenLiveCredential> obtain({bool forceRefresh = false}) {
    if (!forceRefresh) {
      final cached = _cached;
      if (cached != null && cached.remainingSeconds > refreshAheadSeconds) {
        return Future<QwenLiveCredential>.value(cached);
      }
    }
    final inFlight = _inFlight;
    if (inFlight != null) {
      return inFlight;
    }
    final future = _api.fetchCredential();
    _inFlight = future;
    return future
        .then((credential) {
          _cached = credential;
          return credential;
        })
        .whenComplete(() {
          _inFlight = null;
        });
  }

  /// 退出登录 / 切换账号时清理，避免下一个用户复用上一个用户的凭证。
  void clear() {
    _cached = null;
    _inFlight = null;
  }
}

/// 全局缓存实例。
final qwenLiveCredentials = QwenLiveCredentialStore(
  QwenLiveApi.instance,
);

/// 全局方法：任何地方直接调用即可拿到千问实时语音临时凭证。
///
/// 默认使用缓存（剩余有效期大于 60 秒时复用），临近过期自动重新申请；
/// 并发调用只会真正请求一次后台。[forceRefresh] 为 true 时强制重新申请。
///
/// 用法：
/// ```dart
/// final credential = await fetchQwenLiveCredential();
/// // WebSocket 握手：Authorization: ${credential.authorizationHeader}
/// // 连接地址：credential.websocketUrl
/// ```
Future<QwenLiveCredential> fetchQwenLiveCredential({
  bool forceRefresh = false,
}) => qwenLiveCredentials.obtain(forceRefresh: forceRefresh);

/// 清理全局凭证缓存（退出登录 / 注销账号时调用）。
void clearQwenLiveCredentialCache() => qwenLiveCredentials.clear();
