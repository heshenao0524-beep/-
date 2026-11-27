import '../../models/qwen_realtime_credential.dart';
import '../../network/lina_api_client.dart';

/// 千问实时语音临时凭证（`POST /app/qwen/realtime/credential`）。
///
/// 后台 `QwenRealtimeController` 用永久 Key 换取最长 30 分钟的临时凭证，
/// 临时 Key 只在短连接期间有效，客户端不要持久化。
class QwenRealtimeApi {
  const QwenRealtimeApi(this._client);

  static final instance = QwenRealtimeApi(LiNaApiClient.instance);

  final LiNaApiClient _client;

  Future<QwenRealtimeCredential> fetchCredential() async {
    final response = await _client.post('/app/qwen/realtime/credential');
    final data = response['data'];
    if (data is Map) {
      return QwenRealtimeCredential.fromJson(Map<String, Object?>.from(data));
    }
    throw const LiNaRequestException('获取实时语音凭证失败：服务端未返回凭证');
  }
}

/// 凭证缓存：整个 App 共用一份临时 Key，临近过期自动续期，并发调用合并成一次请求。
///
/// 后台每次下发都有 30 分钟有效期，没必要每次连接都重新申请（还会触发限流），
/// 所以这里默认复用，[refreshAheadSeconds] 是提前续期的安全余量。
class QwenRealtimeCredentialStore {
  QwenRealtimeCredentialStore(this._api, {this.refreshAheadSeconds = 60});

  final QwenRealtimeApi _api;
  final int refreshAheadSeconds;

  QwenRealtimeCredential? _cached;
  Future<QwenRealtimeCredential>? _inFlight;

  QwenRealtimeCredential? get cached => _cached;

  Future<QwenRealtimeCredential> obtain({bool forceRefresh = false}) {
    if (!forceRefresh) {
      final cached = _cached;
      if (cached != null && cached.remainingSeconds > refreshAheadSeconds) {
        return Future<QwenRealtimeCredential>.value(cached);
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
final qwenRealtimeCredentials = QwenRealtimeCredentialStore(
  QwenRealtimeApi.instance,
);

/// 全局方法：任何地方直接调用即可拿到千问实时语音临时凭证。
///
/// 默认使用缓存（剩余有效期大于 60 秒时复用），临近过期自动重新申请；
/// 并发调用只会真正请求一次后台。[forceRefresh] 为 true 时强制重新申请。
///
/// 用法：
/// ```dart
/// final credential = await fetchQwenRealtimeCredential();
/// // WebSocket 握手：Authorization: ${credential.authorizationHeader}
/// // 连接地址：credential.websocketUrl
/// ```
Future<QwenRealtimeCredential> fetchQwenRealtimeCredential({
  bool forceRefresh = false,
}) => qwenRealtimeCredentials.obtain(forceRefresh: forceRefresh);

/// 清理全局凭证缓存（退出登录 / 注销账号时调用）。
void clearQwenRealtimeCredentialCache() => qwenRealtimeCredentials.clear();
