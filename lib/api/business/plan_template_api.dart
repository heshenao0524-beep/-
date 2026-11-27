import '../../models/plan_template.dart';
import '../../network/lina_api_client.dart';

/// 训练计划模板（app/business/planTemplate）接口。
class PlanTemplateApi {
  const PlanTemplateApi(this._client);

  static final instance = PlanTemplateApi(LiNaApiClient.instance);

  final LiNaApiClient _client;

  /// 计划详情（App 自助接口，不需要管理端权限），返回值含 items（动作项，带动作名）。
  /// 后端只能查自己的计划或全局模板，越权会返回「无权访问该计划」。
  Future<PlanTemplate> getTemplate(Object id) async {
    final response = await _client.get('/app/business/planTemplate/mine/$id');
    final data = response['data'];
    if (data is! Map) {
      throw const FormatException('计划详情返回值不是 JSON 对象');
    }

    return PlanTemplate.fromJson(Map<String, Object?>.from(data));
  }

  /// 删除计划里的一个动作（只能删自己的计划；计划模板共用，所有日期会同步）。
  Future<void> deleteItem(int itemId) async {
    await _client.delete('/app/business/planTemplate/mine/item/$itemId');
  }
}
