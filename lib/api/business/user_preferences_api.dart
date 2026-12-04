import '../../models/user_preferences.dart';
import '../../network/lina_api_client.dart';

/// 当前登录用户的偏好（`/app/business/preferences`）。
///
/// 对应后台 `AppUserPreferencesController`：
/// - `GET /mine` 读取当前用户的偏好（含昵称）；
/// - `PUT /mine` 保存当前用户的偏好（昵称会同步到 sys_user）。
class UserPreferencesApi {
  const UserPreferencesApi(this._client);

  static final instance = UserPreferencesApi(LiNaApiClient.instance);

  final LiNaApiClient _client;

  Future<UserPreferences> getMine() async {
    final response = await _client.get('/app/business/preferences/mine');
    final data = response['data'];
    if (data is Map) {
      return UserPreferences.fromJson(Map<String, Object?>.from(data));
    }
    if (response.containsKey('data') && data == null) return const UserPreferences();
    throw const LiNaRequestException('服务端未返回用户偏好');
  }

  Future<void> saveMine(UserPreferences preferences) async {
    await _client.put(
      '/app/business/preferences/mine',
      data: preferences.toJson(),
    );
  }
}
