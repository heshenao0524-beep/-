import '../../models/v1/today_plan.dart';
import '../../network/lina_api_client.dart';

/// 计划域 v1 接口。
///
/// - `GET  /api/v1/plan/today`   今日计划
/// - `POST /api/v1/plan/update`  调整计划（改重量 / 跳过 / 推迟）
class PlanV1Api {
  const PlanV1Api(this._client);

  static final instance = PlanV1Api(LiNaApiClient.instance);

  final LiNaApiClient _client;

  /// 读取今日计划。data 为对象或数组都能解析；为空时返回空计划。
  Future<TodayPlan> getTodayPlan() async {
    final response = await _client.get('/api/v1/plan/today');
    final data = response['data'];
    if (data is List) return TodayPlan.fromList(data);
    if (data is Map) {
      return TodayPlan.fromJson(Map<String, Object?>.from(data));
    }
    return const TodayPlan();
  }

  /// 更新计划，参数 Map 原样透传给后端。
  Future<void> update(Map<String, Object?> changes) async {
    await _client.post('/api/v1/plan/update', data: changes);
  }

  /// 调整某个动作的重量。请求体字段名待后端确认。
  Future<void> adjustWeight({
    required String actionCode,
    required double weight,
  }) {
    return update({
      'action': 'adjust_weight',
      'action_code': actionCode,
      'weight': weight,
    });
  }

  /// 跳过某个动作。请求体字段名待后端确认。
  Future<void> skip({required String actionCode, String? reason}) {
    return update({
      'action': 'skip',
      'action_code': actionCode,
      'reason': ?reason,
    });
  }

  /// 推迟某个动作（可指定目标日期）。请求体字段名待后端确认。
  Future<void> postpone({required String actionCode, String? toDate}) {
    return update({
      'action': 'postpone',
      'action_code': actionCode,
      'to_date': ?toDate,
    });
  }
}