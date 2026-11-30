import 'package:flutter/widgets.dart';

import '../api/business/qwen_realtime_api.dart';
import '../api/login_api.dart';
import '../call/reminder_settings_store.dart';
import '../memory/memory_provider.dart';
import '../network/lina_api_client.dart';
import '../utils/app_logger.dart';
import 'cache.dart';

class AppSession extends ChangeNotifier {
  AppSession();

  /// 当前登录会话的全局引用（App 根节点创建时登记）。
  /// 训练快照同步等拿不到页面 context 的模块用它取 userId。
  static AppSession? current;

  static const _tokenKey = 'auth_token';
  static const _profileKey = 'auth_profile';

  /// 后台返回的完整用户信息（保存在内存并持久化到本地缓存）。
  Map<String, Object?> user = const {};

  String? token;
  String id = '';
  String name = '';
  String avatar = '';
  List<String> roles = const [];
  List<String> permissions = const [];

  bool get isLoggedIn => token != null && token!.isNotEmpty;

  Future<void> login({
    required String username,
    required String password,
  }) async {
    final response = await LoginApi.instance.login(
      username: username,
      password: password,
    );
    await _applyLoginResponse(response);
  }

  /// 短信验证码登录，成功后写入 token 并保存后台返回的用户信息。
  Future<void> smsLogin({
    required String phonenumber,
    required String smsCode,
  }) async {
    final response = await LoginApi.instance.smsLogin(
      phonenumber: phonenumber,
      smsCode: smsCode,
    );
    await _applyLoginResponse(response);
  }

  /// 登录接口已返回 token + 用户信息（user/roles/permissions），
  /// 直接写入内存并保存到本地；老版本后台未返回用户信息时再请求 /getInfo 兜底。
  Future<void> _applyLoginResponse(Map<String, dynamic> response) async {
    final value = response['token']?.toString();
    if (value == null || value.isEmpty) {
      throw const LiNaRequestException('登录失败：服务端未返回令牌');
    }
    token = value;
    LiNaApiClient.instance.authToken = token;

    final userInfo = response['user'];
    if (userInfo is Map) {
      _applyUserInfo(userInfo);
      roles = _stringList(response['roles']);
      permissions = _stringList(response['permissions']);
      if (roles.isEmpty) {
        roles = const ['ROLE_DEFAULT'];
      }
      AppLogger.info('登录成功，后台返回的用户信息已保存到本地');
      notifyListeners();
    } else {
      AppLogger.info('登录成功，正在刷新会话资料');
      await refreshInfo();
    }
    await _persistSession();
  }

  /// 把后台返回的用户信息写入内存字段，并统一处理头像地址。
  void _applyUserInfo(Map<dynamic, dynamic> info) {
    user = Map<String, Object?>.unmodifiable(
      info.map((key, value) => MapEntry(key.toString(), value)),
    );
    id = user['userId']?.toString() ?? '';
    name = user['nickName']?.toString() ?? '';
    avatar = _normalizeAvatar(user['avatar']?.toString() ?? '');
  }

  /// 启动时恢复本地登录态。
  ///
  /// 流程：读出 token 和缓存的用户资料 → 写入内存 → 调 `/getInfo` 校验并刷新。
  /// - 401：token 已过期，清掉本地缓存，回登录页；
  /// - 网络异常：保留 token 先进入应用，避免离线/后端抖动时被迫重新登录。
  Future<bool> restore() async {
    try {
      final savedToken = await Cache.local.get(_tokenKey);
      if (savedToken == null || savedToken.isEmpty) {
        return false;
      }
      token = savedToken;
      LiNaApiClient.instance.authToken = savedToken;

      final cached = await Cache.local.getJSON(_profileKey);
      if (cached is Map) {
        final cachedUser = cached['user'];
        if (cachedUser is Map) {
          _applyUserInfo(cachedUser);
        } else {
          // 兼容旧版本缓存：只保存了 id/name/avatar。
          id = cached['id']?.toString() ?? '';
          name = cached['name']?.toString() ?? '';
          avatar = cached['avatar']?.toString() ?? '';
        }
        roles = _stringList(cached['roles']);
        permissions = _stringList(cached['permissions']);
        notifyListeners();
      }
    } catch (error, stackTrace) {
      AppLogger.warning(
        '读取本地登录态失败，按未登录处理',
        error: error,
        stackTrace: stackTrace,
      );
      _resetMemory();
      return false;
    }

    try {
      await refreshInfo();
      await _persistSession();
      return true;
    } on LiNaSessionExpiredException {
      AppLogger.info('本地令牌已过期，清理登录态');
      await _clearStoredSession();
      _resetMemory();
      notifyListeners();
      return false;
    } catch (error, stackTrace) {
      AppLogger.warning('刷新登录态失败，保留本地令牌', error: error, stackTrace: stackTrace);
      return true;
    }
  }

  Future<void> refreshInfo() async {
    final response = await LoginApi.instance.getInfo();
    final info = response['user'];
    if (info is Map) {
      _applyUserInfo(info);
    }
    roles = _stringList(response['roles']);
    permissions = _stringList(response['permissions']);
    if (roles.isEmpty) {
      roles = const ['ROLE_DEFAULT'];
    }
    AppLogger.info('会话资料已刷新（角色 ${roles.length} 个，权限 ${permissions.length} 个）');
    notifyListeners();
  }

  Future<void> logout() async {
    if (isLoggedIn) {
      try {
        await LoginApi.instance.logout();
      } catch (error, stackTrace) {
        // Local cleanup should still happen when the server-side logout fails.
        AppLogger.warning(
          '远程注销失败，本地会话将继续清理',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    await clearLocalSession();
  }

  /// 清理本地会话时要执行的收尾（如取消已排的提醒来电通知）。
  /// 由持有这些资源的组件注册、销毁时移除，避免 AppSession 反向依赖它们。
  static final List<Future<void> Function()> onClearSession = [];

  /// 只清理本地会话，不再调用后台 /logout。
  /// 账号注销接口已经让 token 失效时使用。
  Future<void> clearLocalSession() async {
    for (final hook in List.of(onClearSession)) {
      try {
        await hook();
      } catch (error, stackTrace) {
        AppLogger.warning('清理本地会话的收尾失败', error: error, stackTrace: stackTrace);
      }
    }
    await _clearStoredSession();
    _resetMemory();
    AppLogger.info('本地会话已清理');
    notifyListeners();
  }

  /// 持久化 token 和用户资料，下一次启动时由 [restore] 读回。
  Future<void> _persistSession() async {
    final value = token;
    if (value == null || value.isEmpty) {
      return;
    }
    try {
      await Cache.local.set(_tokenKey, value);
      await Cache.local.setJSON(_profileKey, {
        'user': user,
        'id': id,
        'name': name,
        'avatar': avatar,
        'roles': roles,
        'permissions': permissions,
      });
      AppLogger.info('登录态已写入本地缓存');
    } catch (error, stackTrace) {
      // 缓存失败不影响本次登录，只是下次启动需要重新登录。
      AppLogger.warning('保存登录态失败', error: error, stackTrace: stackTrace);
    }
  }

  Future<void> _clearStoredSession() async {
    try {
      await Cache.local.remove(_tokenKey);
      await Cache.local.remove(_profileKey);
    } catch (error, stackTrace) {
      AppLogger.warning('清理本地登录态失败', error: error, stackTrace: stackTrace);
    }
  }

  void _resetMemory() {
    token = null;
    user = const {};
    id = '';
    name = '';
    avatar = '';
    roles = const [];
    permissions = const [];
    LiNaApiClient.instance.authToken = null;
    // 千问实时语音的临时 Key 是按用户签发的，退出时一并清掉。
    clearQwenRealtimeCredentialCache();
    // 记忆服务在内存里按用户缓存；换账号后不能读到上一个人的。
    MemoryProvider.reset();
    ReminderSettingsStore.resetShared();
  }

  void updateAvatar(String value) {
    avatar = _normalizeAvatar(value);
    AppLogger.info('用户头像已更新');
    notifyListeners();
  }

  String _normalizeAvatar(String value) {
    if (value.isEmpty) {
      return '';
    }
    final uri = Uri.tryParse(value);
    if (uri?.hasScheme == true) {
      return value;
    }

    return '${LiNaApiConfig.baseUrl}$value';
  }

  List<String> _stringList(Object? value) {
    if (value is List) {
      return value.map((item) => item.toString()).toList(growable: false);
    }

    return const [];
  }
}

class AppSessionScope extends InheritedNotifier<AppSession> {
  const AppSessionScope({
    super.key,
    required AppSession session,
    required super.child,
  }) : super(notifier: session);

  static AppSession of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppSessionScope>();
    assert(scope != null, 'AppSessionScope not found');
    return scope!.notifier!;
  }
}
