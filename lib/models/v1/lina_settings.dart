/// LiNa 设置项，对应契约 `GET/PUT /api/v1/user/settings`。
///
/// 字段与后端契约一一对应（snake_case），不得增删；
/// 后端未返回时使用这里的默认值。
class LinaSettings {
  const LinaSettings({
    this.memoryEnabled = true,
    this.videoConsent = false,
    this.reminderCallEnabled = true,
    this.reminderAdvanceMinutes = 30,
  });

  /// 是否允许 LiNa 记住训练偏好与近况。
  final bool memoryEnabled;

  /// 是否同意上传训练视频（隐私开关，默认关闭）。
  final bool videoConsent;

  /// 是否开启训练提醒来电。
  final bool reminderCallEnabled;

  /// 提醒来电提前量（分钟）。
  final int reminderAdvanceMinutes;

  factory LinaSettings.fromJson(Map<String, Object?> json) {
    return LinaSettings(
      memoryEnabled: _asBool(json['memory_enabled'], fallback: true),
      videoConsent: _asBool(json['video_consent']),
      reminderCallEnabled: _asBool(
        json['reminder_call_enabled'],
        fallback: true,
      ),
      reminderAdvanceMinutes: _asInt(
        json['reminder_advance_minutes'],
        fallback: 30,
      ),
    );
  }

  /// 保存用请求体，只包含契约字段。
  Map<String, Object?> toJson() {
    return {
      'memory_enabled': memoryEnabled,
      'video_consent': videoConsent,
      'reminder_call_enabled': reminderCallEnabled,
      'reminder_advance_minutes': reminderAdvanceMinutes,
    };
  }
}

bool _asBool(Object? value, {bool fallback = false}) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  final text = value?.toString().toLowerCase();
  if (text == 'true' || text == '1') return true;
  if (text == 'false' || text == '0') return false;
  return fallback;
}

int _asInt(Object? value, {int fallback = 0}) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? fallback;
}