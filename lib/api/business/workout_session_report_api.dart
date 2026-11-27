import '../../models/workout_session_report.dart';
import '../../network/lina_api_client.dart';

/// 训练档案分页结果（LiNa TableDataInfo 的 total + rows）。
class WorkoutReportPage {
  const WorkoutReportPage({required this.rows, required this.total});

  final List<WorkoutSessionReport> rows;
  final int total;
}

/// 训练档案接口，对应后台 `AppWorkoutSessionReportController`。
///
/// 列表：`GET /app/business/report/mine?pageNum=&pageSize=&beginDate=&endDate=`，
/// 返回当前登录用户的训练报告，按训练日期倒序。
class WorkoutSessionReportApi {
  const WorkoutSessionReportApi(this._client);

  static final instance = WorkoutSessionReportApi(LiNaApiClient.instance);

  final LiNaApiClient _client;

  Future<WorkoutReportPage> listMine({
    DateTime? beginDate,
    DateTime? endDate,
    String? recordMode,
    int pageNum = 1,
    int pageSize = 20,
  }) async {
    final response = await _client.get(
      '/app/business/report/mine',
      queryParameters: {
        'pageNum': pageNum,
        'pageSize': pageSize,
        if (beginDate != null) 'beginDate': formatDate(beginDate),
        if (endDate != null) 'endDate': formatDate(endDate),
        if (recordMode != null && recordMode.isNotEmpty)
          'recordMode': recordMode,
      },
    );

    final rawRows = response['rows'];
    final rows = <WorkoutSessionReport>[];
    if (rawRows is List) {
      for (final row in rawRows) {
        if (row is Map) {
          rows.add(
            WorkoutSessionReport.fromJson(Map<String, Object?>.from(row)),
          );
        }
      }
    }
    final total = int.tryParse('${response['total']}') ?? rows.length;
    return WorkoutReportPage(rows: rows, total: total);
  }

  /// 查询单条训练报告详情。
  ///
  /// 后台详情接口会额外返回 `errors` 错误明细；列表接口不包含该字段。
  Future<WorkoutSessionReport?> getReport(int id) async {
    final response = await _client.get('/app/business/report/$id');
    final data = response['data'];
    if (data is Map) {
      return WorkoutSessionReport.fromJson(Map<String, Object?>.from(data));
    }
    return null;
  }

  /// 接口约定 yyyy-MM-dd。
  static String formatDate(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day';
  }
}
