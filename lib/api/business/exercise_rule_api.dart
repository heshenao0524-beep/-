import '../../network/lina_api_client.dart';

/// 动作规则（exercise_rule）接口。
class ExerciseRuleApi {
  const ExerciseRuleApi(this._client);

  static final instance = ExerciseRuleApi(LiNaApiClient.instance);

  final LiNaApiClient _client;

  /// 分页查询规则，支持 exerciseId、dim、name、axis、stat、enabled、ready。
  Future<Map<String, dynamic>> listRule(Map<String, Object?> query) {
    return _client.get('/business/exerciseRule/list', queryParameters: query);
  }

  /// 查询某个动作的全部规则（不分页）。
  Future<Map<String, dynamic>> listRuleByExercise(
    Object exerciseId, {
    bool onlyEnabled = false,
  }) {
    return _client.get(
      '/business/exerciseRule/exercise/$exerciseId',
      queryParameters: {if (onlyEnabled) 'enabled': 1},
    );
  }

  /// 查询规则详情。
  Future<Map<String, dynamic>> getRule(Object id) {
    return _client.get('/business/exerciseRule/$id');
  }

  /// 新增规则。
  Future<Map<String, dynamic>> addRule(Map<String, Object?> data) {
    return _client.post('/business/exerciseRule', data: data);
  }

  /// 修改规则。
  Future<Map<String, dynamic>> updateRule(Map<String, Object?> data) {
    return _client.put('/business/exerciseRule', data: data);
  }

  /// 删除规则，多个 id 用逗号分隔。
  Future<Map<String, dynamic>> delRule(Object ids) {
    return _client.delete('/business/exerciseRule/$ids');
  }
}
