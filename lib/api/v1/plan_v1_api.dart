import '../../models/v1/today_plan.dart';
import '../../network/lina_api_client.dart';

/// 计划域 v1 接口（`GET /api/v1/plan/today` 今日计划）。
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
}