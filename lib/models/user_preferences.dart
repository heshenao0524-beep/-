import 'dart:convert';

/// 用户偏好，对应后台 `user_preferences` 表和 `AppUserPreferencesController`。
///
/// 字段口径与现有注册页保持一致：
/// - 训练目标 / 训练经验 / 可用器械存字典的 label（如 `健康与体能`）；
/// - [trainEquipment] 在库里是 JSON 字符串，如 `["自重"]`（本页单选，只存一项）；
/// - 昵称与隐私 JSON 不在本页编辑：昵称走编辑资料页，隐私字段保存时原样保留。
class UserPreferences {
  const UserPreferences({
    this.nickName,
    this.goalType,
    this.trainingExperience,
    this.goalWeekly,
    this.goalNote,
    this.trainEquipment = const [],
  });

  /// 昵称（后台从 sys_user 带出，只读）。
  final String? nickName;

  /// 训练目标，如 健康与体能。
  final String? goalType;

  /// 训练经验，如 零基础。
  final String? trainingExperience;

  /// 每周训练次数。
  final int? goalWeekly;

  /// 目标备注，如 全身基础训练。
  final String? goalNote;

  /// 可用器械（单选，最多一项）。
  final List<String> trainEquipment;

  factory UserPreferences.fromJson(Map<String, Object?> json) {
    return UserPreferences(
      nickName: _asText(json['nickName']),
      goalType: _asText(json['goalType']),
      trainingExperience: _asText(json['trainingExperience']),
      goalWeekly: _asInt(json['goalWeekly']),
      goalNote: _asText(json['goalNote']),
      trainEquipment: _parseEquipment(json['trainEquipment']),
    );
  }

  /// 保存用请求体。
  ///
  /// 不提交 `nickName` / `privacyJson` / 通知开关：页面没有这些入口，
  /// 不提交可以避免把已有值覆盖掉。
  Map<String, Object?> toJson() {
    return {
      if (goalType != null) 'goalType': goalType,
      if (trainingExperience != null) 'trainingExperience': trainingExperience,
      if (goalWeekly != null) 'goalWeekly': goalWeekly,
      if (goalNote != null) 'goalNote': goalNote,
      // 始终提交 JSON 数组，传 [] 可以清空器械。
      'trainEquipment': jsonEncode(trainEquipment),
    };
  }
}

String? _asText(Object? value) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? null : text;
}

int? _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is bool) {
    return value ? 1 : 0;
  }
  return int.tryParse(value?.toString() ?? '');
}

/// 兼容三种历史数据：JSON 数组字符串、List、以及纯文本（当成单个器械）。
List<String> _parseEquipment(Object? value) {
  if (value == null) {
    return const [];
  }
  if (value is List) {
    return [
      for (final item in value)
        if (item.toString().trim().isNotEmpty) item.toString().trim(),
    ];
  }
  final text = value.toString().trim();
  if (text.isEmpty) {
    return const [];
  }
  try {
    final decoded = jsonDecode(text);
    if (decoded is List) {
      return [
        for (final item in decoded)
          if (item.toString().trim().isNotEmpty) item.toString().trim(),
      ];
    }
    return [text];
  } on FormatException {
    return [text];
  }
}
