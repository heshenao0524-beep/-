/// 用户每日训练排期，对应表 user_plan_schedule。
class UserPlanSchedule {
  const UserPlanSchedule({
    this.id,
    this.planTemplateId,
    required this.scheduledDate,
    this.status = 'planned',
    this.planName,
    this.estMinutes,
    this.createdAt,
  });

  final int? id;
  final int? planTemplateId;

  /// 排期时间（接口返回 yyyy-MM-dd HH:mm；00:00 表示尚未设置具体时间）。
  final DateTime scheduledDate;

  /// 后台自动生成的两周排期默认 00:00，此时列表不需要展示时间。
  bool get hasScheduledTime =>
      scheduledDate.hour != 0 || scheduledDate.minute != 0;

  /// HH:mm，用于排期列表展示。
  String get scheduledTimeLabel {
    final hour = scheduledDate.hour.toString().padLeft(2, '0');
    final minute = scheduledDate.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }

  /// planned / done / skipped
  final String status;

  /// 计划名称，连表查询返回，可能为空。
  final String? planName;

  /// 预计时长（分钟），连表查询返回，可能为空。
  final int? estMinutes;

  final String? createdAt;

  factory UserPlanSchedule.fromJson(Map<String, Object?> json) {
    final rawDate = json['scheduledDate']?.toString() ?? '';
    final date = DateTime.tryParse(rawDate);
    if (date == null) {
      throw FormatException('排期日期无法解析：$rawDate');
    }

    return UserPlanSchedule(
      id: int.tryParse('${json['id']}'),
      planTemplateId: int.tryParse('${json['planTemplateId']}'),
      scheduledDate: date,
      status: json['status']?.toString() ?? 'planned',
      planName: json['planName']?.toString(),
      estMinutes: int.tryParse('${json['estMinutes']}'),
      createdAt: json['createdAt']?.toString(),
    );
  }

  /// 只改时间 / 状态时用，其余字段原样保留。
  UserPlanSchedule copyWith({DateTime? scheduledDate, String? status}) {
    return UserPlanSchedule(
      id: id,
      planTemplateId: planTemplateId,
      scheduledDate: scheduledDate ?? this.scheduledDate,
      status: status ?? this.status,
      planName: planName,
      estMinutes: estMinutes,
      createdAt: createdAt,
    );
  }
}
