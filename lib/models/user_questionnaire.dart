/// 用户问卷，对应后台 user_questionnaire 以及 `/app/question/list` 返回。
class UserQuestionnaire {
  const UserQuestionnaire({
    this.id,
    this.goalCode,
    this.trainPartCodes = const [],
    this.currentWeightKg,
    this.targetWeightKg,
    this.bodyTypeCode,
    this.targetBodyTypeCode,
    this.statusCodes = const [],
    this.conditionCode,
    this.courseLevelCode,
    this.injuryCodes = const [],
    this.activityCode,
    this.scheduleWeekdays = const [],
    this.preferredTime,
    this.durationeachworkout,
    this.createTime,
    this.updateTime,
  });

  final int? id;
  final String? goalCode;
  final List<String> trainPartCodes;
  final double? currentWeightKg;
  final double? targetWeightKg;
  final String? bodyTypeCode;
  final String? targetBodyTypeCode;
  final List<String> statusCodes;
  final String? conditionCode;
  final String? courseLevelCode;
  final List<String> injuryCodes;
  final String? activityCode;
  final List<int> scheduleWeekdays;
  final String? preferredTime;
  final int? durationeachworkout;
  final DateTime? createTime;
  final DateTime? updateTime;

  /// HH:mm，后台返回 HH:mm:ss。
  String get preferredTimeLabel {
    final raw = preferredTime?.trim() ?? '';
    if (raw.isEmpty) {
      return '';
    }
    return raw.length >= 5 ? raw.substring(0, 5) : raw;
  }

  /// 周一…周日，后台是 ISO 1=周一。
  String get weekdaysLabel {
    const names = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    final labels = [
      for (final day in scheduleWeekdays)
        if (day >= 1 && day <= 7) names[day - 1],
    ];
    return labels.join('、');
  }

  factory UserQuestionnaire.fromJson(Map<String, Object?> json) {
    return UserQuestionnaire(
      id: int.tryParse('${json['id']}'),
      goalCode: json['goalCode']?.toString(),
      trainPartCodes: _split(json['trainPartCodes']),
      currentWeightKg: double.tryParse('${json['currentWeightKg']}'),
      targetWeightKg: double.tryParse('${json['targetWeightKg']}'),
      bodyTypeCode: json['bodyTypeCode']?.toString(),
      targetBodyTypeCode: json['targetBodyTypeCode']?.toString(),
      statusCodes: _split(json['statusCodes']),
      conditionCode: json['conditionCode']?.toString(),
      courseLevelCode: json['courseLevelCode']?.toString(),
      injuryCodes: _split(json['injuryCodes']),
      activityCode: json['activityCode']?.toString(),
      scheduleWeekdays: [
        for (final value in _split(json['scheduleWeekdays']))
          if (int.tryParse(value) != null) int.parse(value),
      ]..sort(),
      preferredTime: json['preferredTime']?.toString(),
      durationeachworkout: int.tryParse('${json['durationeachworkout']}'),
      createTime: _date(json['createTime']),
      updateTime: _date(json['updateTime']),
    );
  }

  static List<String> _split(Object? raw) {
    if (raw is List) {
      return [
        for (final item in raw)
          if (item.toString().trim().isNotEmpty) item.toString().trim(),
      ];
    }
    final text = raw?.toString().trim() ?? '';
    if (text.isEmpty) {
      return const [];
    }
    return [
      for (final item in text.split(','))
        if (item.trim().isNotEmpty) item.trim(),
    ];
  }

  static DateTime? _date(Object? raw) {
    return DateTime.tryParse(raw?.toString() ?? '');
  }
}
