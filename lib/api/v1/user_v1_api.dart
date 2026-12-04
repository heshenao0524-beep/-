import '../../models/v1/lina_settings.dart';
import '../../models/v1/training_profile.dart';
import '../../network/lina_api_client.dart';

/// 用户域 v1 接口。
///
/// - `GET /api/v1/user/profile`   读取训练档案
/// - `PUT /api/v1/user/profile`   保存训练档案
/// - `GET /api/v1/user/settings`  读取 LiNa 设置
/// - `PUT /api/v1/user/settings`  保存 LiNa 设置
class UserV1Api {
  const UserV1Api(this._client);

  static final instance = UserV1Api(LiNaApiClient.instance);

  final LiNaApiClient _client;

  /// 读取训练档案。服务端未返回档案对象时视为异常，避免用空档案覆盖用户数据。
  Future<TrainingProfile> getProfile() async {
    return await fetchRecordedProfile() ?? (throw const LiNaRequestException('服务端未返回训练档案'));
  }

  Future<TrainingProfile?> fetchRecordedProfile() async {
    final response = await _client.get('/api/v1/user/profile');
    final data = response['data'];
    if (response.containsKey('data') && (data == null || (data is Map && data.isEmpty))) return null;
    if (data is! Map) {
      throw const LiNaRequestException('服务端未返回训练档案');
    }
    return TrainingProfile.fromJson(Map<String, Object?>.from(data));
  }

  /// 保存训练档案（整份提交）。
  Future<void> updateProfile(TrainingProfile profile) async {
    await _client.put('/api/v1/user/profile', data: profile.toJson());
  }

  /// 读取 LiNa 设置。服务端还没有记录时返回 null，由调用方决定用哪份本机的值。
  Future<LinaSettings?> fetchSettings() async {
    final response = await _client.get('/api/v1/user/settings');
    final data = response['data'];
    if (data is! Map || data.isEmpty) return null;
    return LinaSettings.fromJson(Map<String, Object?>.from(data));
  }

  /// 保存 LiNa 设置（整份提交）。
  Future<void> updateSettings(LinaSettings settings) async {
    await _client.put('/api/v1/user/settings', data: settings.toJson());
  }
}