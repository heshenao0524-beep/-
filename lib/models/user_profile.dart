import '../api/system/user_api.dart';

class UserProfile {
  const UserProfile({
    required this.nickName,
    required this.phone,
    required this.email,
    required this.postGroup,
    required this.roleGroup,
    required this.createTime,
  });

  final String nickName;
  final String phone;
  final String email;
  final String postGroup;
  final String roleGroup;
  final String createTime;

  static Future<UserProfile> load() async {
    final response = await UserApi.instance.getUserProfile();
    final data = response['data'] is Map
        ? Map<String, Object?>.from(response['data'] as Map)
        : <String, Object?>{};
    return UserProfile(
      nickName: data['nickName']?.toString() ?? '',
      phone: data['phonenumber']?.toString() ?? '',
      email: data['email']?.toString() ?? '',
      postGroup: response['postGroup']?.toString() ?? '',
      roleGroup: response['roleGroup']?.toString() ?? '',
      createTime: data['createTime']?.toString() ?? '',
    );
  }
}
