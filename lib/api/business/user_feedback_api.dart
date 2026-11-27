import '../../models/user_feedback.dart';
import '../../network/lina_api_client.dart';

/// 我的反馈分页结果（LiNa TableDataInfo 的 total + rows）。
class UserFeedbackPageData {
  const UserFeedbackPageData({required this.rows, required this.total});

  final List<UserFeedback> rows;
  final int total;
}

/// 用户反馈接口，对应后台 `AppUserFeedbackController`。
///
/// - `POST /app/monitor/feedback` 提交反馈；
/// - `GET /app/monitor/feedback/mine` 我的反馈列表（分页）；
/// - `GET /app/monitor/feedback/mine/{id}` 我的反馈详情。
class UserFeedbackApi {
  const UserFeedbackApi(this._client);

  static final instance = UserFeedbackApi(LiNaApiClient.instance);

  final LiNaApiClient _client;

  Future<UserFeedback> submit({
    required String feedbackType,
    required String content,
    String? contact,
    List<String> images = const [],
  }) async {
    final response = await _client.post(
      '/app/monitor/feedback',
      data: {
        'feedbackType': feedbackType,
        'content': content,
        if (contact != null && contact.isNotEmpty) 'contact': contact,
        if (images.isNotEmpty) 'images': images,
      },
    );
    final data = response['data'];
    if (data is Map) {
      return UserFeedback.fromJson(Map<String, Object?>.from(data));
    }
    throw const FormatException('提交反馈返回值不是 JSON 对象');
  }

  Future<UserFeedbackPageData> listMine({
    String? feedbackType,
    String? status,
    int pageNum = 1,
    int pageSize = 10,
  }) async {
    final response = await _client.get(
      '/app/monitor/feedback/mine',
      queryParameters: {
        'pageNum': pageNum,
        'pageSize': pageSize,
        if (feedbackType != null && feedbackType.isNotEmpty)
          'feedbackType': feedbackType,
        if (status != null && status.isNotEmpty) 'status': status,
      },
    );

    final rawRows = response['rows'];
    final rows = <UserFeedback>[];
    if (rawRows is List) {
      for (final row in rawRows) {
        if (row is Map) {
          rows.add(UserFeedback.fromJson(Map<String, Object?>.from(row)));
        }
      }
    }
    final total = int.tryParse('${response['total']}') ?? rows.length;
    return UserFeedbackPageData(rows: rows, total: total);
  }

  Future<UserFeedback> getMine(int id) async {
    final response = await _client.get('/app/monitor/feedback/mine/$id');
    final data = response['data'];
    if (data is Map) {
      return UserFeedback.fromJson(Map<String, Object?>.from(data));
    }
    throw const FormatException('反馈详情返回值不是 JSON 对象');
  }
}
