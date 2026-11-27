import '../../network/lina_api_client.dart';

/// 问卷里的偏好训练时间（`user_questionnaire.preferred_time`）。
///
/// **后端还没有这个接口**，见 `docs/lina-preferred-time-api.md`。
/// 客户端默认不调用（[enabled] 为 false），只改排期；后端上线后打开开关：
/// `flutter build apk --dart-define=LINA_PREFERRED_TIME_API=true`。
class PreferredTimeApi {
  const PreferredTimeApi(this._client, {this.enabled = defaultEnabled});

  static final instance = PreferredTimeApi(LiNaApiClient.instance);

  static const defaultEnabled = bool.fromEnvironment('LINA_PREFERRED_TIME_API');

  final LiNaApiClient _client;

  /// 后端接口是否已经上线。
  final bool enabled;

  /// 把当前用户最新一份问卷的偏好时间改成 [hour]:[minute]。
  ///
  /// `PUT /app/question/preferredTime`，请求体 `{"preferredTime": "HH:mm:ss"}`。
  /// 只改这一个字段，不重新生成方案。接口没上线时抛 [UnsupportedError]。
  Future<void> update({required int hour, required int minute}) async {
    if (!enabled) {
      throw UnsupportedError('偏好时间接口还没上线');
    }
    final hh = hour.toString().padLeft(2, '0');
    final mm = minute.toString().padLeft(2, '0');
    await _client.put(
      '/app/question/preferredTime',
      data: {'preferredTime': '$hh:$mm:00'},
    );
  }
}
