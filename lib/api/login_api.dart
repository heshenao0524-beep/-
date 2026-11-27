import '../network/lina_api_client.dart';

/// 短信验证码业务场景，对应后台 SysLoginService 的 SCENE_* 常量。
enum SmsScene {
  login('login'),
  register('register'),
  forgot('forgot');

  const SmsScene(this.value);

  final String value;
}

/// App 端登录相关接口，对应后台 AppSysLoginController（/app 前缀）。
class LoginApi {
  const LoginApi(this._client);

  static final instance = LoginApi(LiNaApiClient.instance);

  final LiNaApiClient _client;

  /// 账号密码登录：POST /app/login，返回 token。
  ///
  /// App 端账号密码登录不使用图形验证码，因此不传 code/uuid。
  Future<Map<String, dynamic>> login({
    required String username,
    required String password,
  }) {
    return _client.post(
      '/app/login',
      useToken: false,
      data: {'username': username, 'password': password},
    );
  }

  /// 发送短信验证码：POST /app/smsCode。
  Future<Map<String, dynamic>> sendSmsCode({
    required String phonenumber,
    required SmsScene scene,
  }) {
    return _client.post(
      '/app/smsCode',
      useToken: false,
      data: {'phonenumber': phonenumber, 'scene': scene.value},
    );
  }

  /// 短信验证码登录（未注册手机号由后台自动注册）：POST /app/smsLogin，返回 token。
  Future<Map<String, dynamic>> smsLogin({
    required String phonenumber,
    required String smsCode,
  }) {
    return _client.post(
      '/app/smsLogin',
      useToken: false,
      data: {'phonenumber': phonenumber, 'smsCode': smsCode},
    );
  }

  /// 手机号注册：POST /app/register，需先以 [SmsScene.register] 获取验证码。
  ///
  /// [username] 为空时由后台自动生成账号。
  /// [preferences] 为注册页填写的用户偏好（nickName、goalType、trainingExperience 等），
  /// 注册成功时后台会与用户一并保存；不传则只注册账号。
  Future<Map<String, dynamic>> register({
    required String phonenumber,
    required String smsCode,
    required String password,
    required String confirmPassword,
    String? username,
    Map<String, Object?>? preferences,
  }) {
    return _client.post(
      '/app/register',
      useToken: false,
      data: {
        'phonenumber': phonenumber,
        'smsCode': smsCode,
        'password': password,
        'confirmPassword': confirmPassword,
        if (username != null && username.isNotEmpty) 'username': username,
        if (preferences != null && preferences.isNotEmpty)
          'preferences': preferences,
      },
    );
  }

  /// 忘记密码：POST /app/forgotPassword，需先以 [SmsScene.forgot] 获取验证码。
  Future<Map<String, dynamic>> forgotPassword({
    required String phonenumber,
    required String smsCode,
    required String newPassword,
  }) {
    return _client.post(
      '/app/forgotPassword',
      useToken: false,
      data: {
        'phonenumber': phonenumber,
        'smsCode': smsCode,
        'newPassword': newPassword,
      },
    );
  }

  // 后台 /app/getInfo 不返回 permissions，而 HasPermi 依赖权限列表，因此继续使用 /getInfo。
  Future<Map<String, dynamic>> getInfo() {
    return _client.get('/getInfo');
  }

  Future<Map<String, dynamic>> logout() {
    return _client.post('/logout');
  }

  /// 注销账号：后台会删除当前用户及其所有业务数据，并使 token 失效。
  Future<Map<String, dynamic>> cancelAccount() {
    return _client.post('/app/cancelAccount');
  }
}
