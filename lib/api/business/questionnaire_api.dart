import '../../app/app_config.dart';
import '../../models/generated_plan.dart';
import '../../models/user_questionnaire.dart';
import '../../network/lina_api_client.dart';

/// 问卷 → AI 方案：POST /app/question。
class QuestionnaireApi {
  const QuestionnaireApi(this._client);

  static final instance = QuestionnaireApi(LiNaApiClient.instance);

  final LiNaApiClient _client;

  /// 问卷 → AI 方案：POST /app/question。
  ///
  /// 请求体额外带 `version`：APP_VERSION 去掉点号后的整数（1.0.1 → 101），
  /// 后台据此只使用 `exercises.version <= 该值` 的动作。
  Future<GeneratedPlan> generate(Map<String, Object?> questionnaire) async {
    final version = AppConfig.versionNumber;
    final response = await _client.post(
      '/app/question',
      data: {...questionnaire, 'version': ?version},
    );
    return GeneratedPlan.fromJson(response);
  }

  /// 确认方案：把 /app/question 的返回原样提交保存。
  Future<Map<String, dynamic>> confirm(Map<String, Object?> result) {
    return _client.post('/app/question/confirm', data: result);
  }

  /// 当前登录用户的问卷列表（按 id 倒序，后台可能返回多条历史记录）。
  Future<List<UserQuestionnaire>> listMine() async {
    final response = await _client.get('/app/question/list');
    final data = response['data'];
    if (data is! List) {
      throw const LiNaRequestException('服务端未返回记录列表');
    }
    return [
      for (final row in data)
        if (row is Map)
          UserQuestionnaire.fromJson(Map<String, Object?>.from(row)),
    ];
  }
}
