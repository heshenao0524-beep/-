import '../../models/v1/training_report.dart';
import '../../network/lina_api_client.dart';

/// 报告域 v1 接口。
///
/// - `GET /api/v1/reports`      训练报告列表
/// - `GET /api/v1/reports/{id}` 训练报告详情
class ReportV1Api {
  const ReportV1Api(this._client);

  static final instance = ReportV1Api(LiNaApiClient.instance);

  final LiNaApiClient _client;

  /// 报告列表。兼容 data 直接为数组，或 RuoYi 分页结构（rows / list / records）。
  Future<List<TrainingReport>> list() async {
    final response = await _client.get('/api/v1/reports');
    final items = _extractList(response['data'] ?? response);
    return [
      for (final item in items)
        if (item is Map)
          TrainingReport.fromJson(Map<String, Object?>.from(item)),
    ];
  }

  /// 报告详情。服务端未返回报告对象时视为异常。
  Future<TrainingReport> detail(String id) async {
    final response = await _client.get('/api/v1/reports/$id');
    final data = response['data'];
    if (data is! Map || data.isEmpty) {
      throw const LiNaRequestException('服务端未返回训练报告');
    }
    return TrainingReport.fromJson(Map<String, Object?>.from(data));
  }

  List<Object?> _extractList(Object? data) {
    if (data is List) return data;
    if (data is Map) {
      for (final key in const ['rows', 'list', 'records']) {
        final value = data[key];
        if (value is List) return value;
      }
    }
    throw const LiNaRequestException('列表返回格式不正确');
  }
}