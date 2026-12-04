import '../../models/body_metrics.dart';
import '../../network/lina_api_client.dart';

/// 身体数据接口：
/// - GET  /app/business/bodyMetrics/mine（当前登录用户）
/// - POST /app/business/bodyMetrics/mine（记录/更新今天，后台按用户+日期 upsert）
class BodyMetricsApi {
  const BodyMetricsApi(this._client);

  static final instance = BodyMetricsApi(LiNaApiClient.instance);

  final LiNaApiClient _client;

  Future<List<BodyMetrics>> listMine() async {
    final response = await _client.get('/app/business/bodyMetrics/mine');
    final data = response['data'];
    if (data is! List) {
      throw const LiNaRequestException('身体数据返回格式不正确');
    }
    return [
      for (final row in data)
        if (row is Map) BodyMetrics.fromJson(Map<String, Object?>.from(row)),
    ];
  }

  /// 记录今日体重/体脂率；同一天再次保存会更新原记录。
  Future<void> saveMine({
    required double weightKg,
    double? bodyFatPct,
    DateTime? recordDate,
  }) async {
    final date = recordDate ?? DateTime.now();
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    await _client.post(
      '/app/business/bodyMetrics/mine',
      data: {
        'recordDate': '${date.year}-$month-$day',
        'weightKg': weightKg,
        'bodyFatPct': bodyFatPct,
      },
    );
  }
}
