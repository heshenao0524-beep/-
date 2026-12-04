import '../../models/user_plan_schedule.dart';
import '../../network/lina_api_client.dart';

/// 用户训练排期（app/business/schedule）接口。
class ScheduleApi {
  const ScheduleApi(this._client);

  static final instance = ScheduleApi(LiNaApiClient.instance);

  final LiNaApiClient _client;

  /// 当前登录用户的排期列表，可按日期范围 / 状态过滤（含 beginDate、endDate 当天）。
  /// 不传日期时返回全部排期，按 scheduled_date 升序。
  Future<List<UserPlanSchedule>> listMine({
    DateTime? beginDate,
    DateTime? endDate,
    String? status,
  }) async {
    final response = await _client.get(
      '/app/business/schedule/mine',
      queryParameters: {
        if (beginDate != null) 'beginDate': formatDate(beginDate),
        if (endDate != null) 'endDate': formatDate(endDate),
        if (status != null && status.isNotEmpty) 'status': status,
      },
    );

    final data = response['data'];
    if (data is! List) {
      throw const LiNaRequestException('服务端未返回记录列表');
    }

    return [
      for (final row in data)
        if (row is Map)
          UserPlanSchedule.fromJson(Map<String, Object?>.from(row)),
    ];
  }

  /// 动作库加入今日动作：后台创建单动作私有模板 + 当天排期。
  Future<Map<String, dynamic>> addQuickAction({
    required int exerciseId,
    required int targetSets,
    required String targetType,
    int? targetReps,
    int? targetSeconds,
    required DateTime scheduledDate,
  }) {
    return _client.post(
      '/app/business/schedule/quick',
      data: {
        'exerciseId': exerciseId,
        'targetSets': targetSets,
        'targetType': targetType,
        'targetReps': ?targetReps,
        'targetSeconds': ?targetSeconds,
        'scheduledDate': formatDateTime(scheduledDate),
      },
    );
  }

  /// 某天已有排期数量，用于「最多 5 个排期」的置灰判断。
  Future<int> countOn(DateTime date) async {
    final schedules = await listMine(beginDate: date, endDate: date);
    return schedules.length;
  }

  /// 修改排期（改期 / 改状态）。后台要求 planTemplateId、scheduledDate 必填。
  Future<void> updateSchedule(UserPlanSchedule schedule) async {
    final id = schedule.id;
    final planTemplateId = schedule.planTemplateId;
    if (id == null) {
      throw ArgumentError('排期 ID 不能为空');
    }
    if (planTemplateId == null) {
      throw ArgumentError('排期缺少计划模板 ID');
    }
    await _client.put(
      '/app/business/schedule',
      data: {
        'id': id,
        'planTemplateId': planTemplateId,
        'scheduledDate': formatDateTime(schedule.scheduledDate),
        if (schedule.status.isNotEmpty) 'status': schedule.status,
      },
    );
  }

  /// 删除排期（后台会校验该排期属于当前登录用户）。
  Future<void> deleteSchedule(int id) async {
    await _client.delete('/app/business/schedule/$id');
  }

  /// 接口约定 yyyy-MM-dd。
  static String formatDate(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day';
  }

  /// 接口约定 yyyy-MM-dd HH:mm。
  static String formatDateTime(DateTime date) {
    final hour = date.hour.toString().padLeft(2, '0');
    final minute = date.minute.toString().padLeft(2, '0');
    return '${formatDate(date)} $hour:$minute';
  }
}
