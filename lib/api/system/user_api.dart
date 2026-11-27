import '../../network/lina_api_client.dart';

class UserApi {
  const UserApi(this._client);

  static final instance = UserApi(LiNaApiClient.instance);

  final LiNaApiClient _client;

  Future<Map<String, dynamic>> updateUserPwd({
    required String oldPassword,
    required String newPassword,
  }) {
    return _client.put(
      '/system/user/profile/updatePwd',
      data: {'oldPassword': oldPassword, 'newPassword': newPassword},
    );
  }

  Future<Map<String, dynamic>> getUserProfile() {
    return _client.get('/system/user/profile');
  }

  Future<Map<String, dynamic>> updateUserProfile(Map<String, Object?> data) {
    return _client.put('/system/user/profile', data: data);
  }

  /// 注册问卷基础资料：昵称、性别、生日、身高、体重写回 sys_user。
  Future<Map<String, dynamic>> updateBasicProfile({
    required String nickName,
    required String sex,
    required String birthday,
    required double heightCm,
    required double weightKg,
  }) {
    return _client.put(
      '/app/system/user/profile',
      data: {
        'nickName': nickName,
        'sex': sex,
        'birthday': birthday,
        'heightCm': heightCm,
        'weightKg': weightKg,
      },
    );
  }

  Future<Map<String, dynamic>> uploadAvatar({
    required String name,
    required String filePath,
  }) {
    return _client.upload(
      '/system/user/profile/avatar',
      name: name,
      filePath: filePath,
    );
  }
}
