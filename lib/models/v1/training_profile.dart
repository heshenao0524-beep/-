/// 训练档案，对应契约 `GET/PUT /api/v1/user/profile`。
///
/// 字段与后端契约一一对应（snake_case），不得增删；
/// 解析对缺失字段容错，序列化只输出契约字段。
class TrainingProfile {
  const TrainingProfile({
    this.userId = '',
    this.gender = '',
    this.experienceLevel = 'beginner',
    this.goal = '',
    this.injuries = const [],
    this.dailyTrainingTime = '',
    this.periodTrackingEnabled = false,
  });

  /// 用户 id。
  final String userId;

  /// 性别：male | female。
  final String gender;

  /// 训练经验：beginner | novice | intermediate | experienced。
  final String experienceLevel;

  /// 训练目标描述。
  final String goal;

  /// 伤病部位 / 描述列表。
  final List<String> injuries;

  /// 每日可训练时长，格式 HH:mm。
  final String dailyTrainingTime;

  /// 是否开启经期追踪。
  final bool periodTrackingEnabled;

  factory TrainingProfile.fromJson(Map<String, Object?> json) {
    return TrainingProfile(
      userId: _asString(json['user_id']),
      gender: _asString(json['gender']),
      experienceLevel: _asString(
        json['experience_level'],
        fallback: 'beginner',
      ),
      goal: _asString(json['goal']),
      injuries: _asStringList(json['injuries']),
      dailyTrainingTime: _asString(json['daily_training_time']),
      periodTrackingEnabled: _asBool(json['period_tracking_enabled']),
    );
  }

  /// 保存用请求体，只包含契约字段。
  Map<String, Object?> toJson() {
    return {
      'user_id': userId,
      'gender': gender,
      'experience_level': experienceLevel,
      'goal': goal,
      'injuries': injuries,
      'daily_training_time': dailyTrainingTime,
      'period_tracking_enabled': periodTrackingEnabled,
    };
  }
}

String _asString(Object? value, {String fallback = ''}) {
  final text = value?.toString() ?? '';
  return text.isEmpty ? fallback : text;
}

bool _asBool(Object? value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  final text = value?.toString().toLowerCase();
  return text == 'true' || text == '1';
}

List<String> _asStringList(Object? value) {
  if (value is List) {
    return [
      for (final item in value)
        if (item != null && item.toString().isNotEmpty) item.toString(),
    ];
  }
  return const [];
}