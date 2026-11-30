import '../../models/v1/remote_app_config.dart';
import '../../network/lina_api_client.dart';

/// 配置域 v1 接口（工程文档 §11 配置热更新）。
///
/// - `GET /api/v1/config/actions`  动作配置
/// - `GET /api/v1/config/rules`    判定规则阈值
///
/// 拉取失败由调用方决定回落策略（继续用本地缓存 / 默认值），本层只负责解析容错。
class ConfigV1Api {
  const ConfigV1Api(this._client);

  static final instance = ConfigV1Api(LiNaApiClient.instance);

  final LiNaApiClient _client;

  /// 动作配置（动作 code → 配置）。data 为空或结构不符时返回空表。
  Future<Map<String, ActionConfig>> getActions() async {
    final response = await _client.get('/api/v1/config/actions');
    var data = response['data'];
    // 兼容外层再包一层 actions 的返回结构。
    if (data is Map && data['actions'] is Map) {
      data = data['actions'];
    }
    if (data is! Map) return const {};
    return {
      for (final entry in data.entries)
        if (entry.value is Map)
          entry.key.toString(): ActionConfig.fromJson(
            Map<String, Object?>.from(entry.value as Map),
          ),
    };
  }

  /// 判定规则阈值。缺字段由 [RulesConfig.fromJson] 回落到默认值。
  Future<RulesConfig> getRules() async {
    final response = await _client.get('/api/v1/config/rules');
    var data = response['data'];
    // 兼容外层再包一层 rules 的返回结构。
    if (data is Map && data['rules'] is Map) {
      data = data['rules'];
    }
    if (data is! Map) return const RulesConfig();
    return RulesConfig.fromJson(Map<String, Object?>.from(data));
  }
}