import '../../models/app_version.dart';
import '../../network/lina_api_client.dart';

/// App 版本（`/app/appVersion`）。
///
/// 对应后台 `AppForVersionController`：
/// - `GET /published?platform=android` 指定平台的已发布版本列表（按 versionCode 倒序）；
/// - `GET /latest?platform=android` 指定平台已发布的最新版本（本页未使用）。
class AppVersionApi {
  const AppVersionApi(this._client);

  static final instance = AppVersionApi(LiNaApiClient.instance);

  final LiNaApiClient _client;

  /// 查询指定平台的全部已发布版本。
  Future<List<AppVersion>> listPublished(String platform) async {
    final response = await _client.get(
      '/app/appVersion/published',
      queryParameters: {'platform': platform},
    );
    final data = response['data'];
    if (data is List) {
      return [
        for (final item in data)
          if (item is Map) AppVersion.fromJson(Map<String, Object?>.from(item)),
      ];
    }
    return const <AppVersion>[];
  }
}
