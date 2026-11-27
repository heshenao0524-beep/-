import 'workout_report_error.dart';

/// 训练报告：一条 = 一次训练里的一个动作，对应表 `workout_session_reports`。
class WorkoutSessionReport {
  const WorkoutSessionReport({
    this.id,
    this.exerciseId,
    this.planTemplateId,
    this.sessionDate,
    this.totalSets,
    this.targetReps,
    this.completedReps,
    this.validReps,
    this.durationSeconds,
    this.recordMode,
    this.formScore,
    this.caloriesPerRep,
    this.calories,
    this.feeling,
    this.errorCount,
    this.note,
    this.videoUrl,
    this.errors = const [],
    this.createdAt,
    this.exerciseName,
  });

  final int? id;
  final int? exerciseId;
  final int? planTemplateId;

  /// 训练日期（接口按 yyyy-MM-dd 返回）。
  final DateTime? sessionDate;

  final int? totalSets;
  final int? targetReps;
  final int? completedReps;
  final int? validReps;

  /// 该动作总用时（秒）。
  final int? durationSeconds;

  /// ai_coaching / manual。
  final String? recordMode;

  /// 姿态质量评分 0-100。
  final double? formScore;

  /// 动作每次消耗千卡（连表 exercises 返回，可空）。
  final double? caloriesPerRep;

  /// 本次动作预计消耗千卡 = 完成次数 × 每次消耗（后台计算，可空）。
  final double? calories;

  /// 主观感受：轻松 / 刚刚好 / 有点吃力。
  final String? feeling;

  final int? errorCount;
  final String? note;

  /// 训练视频地址。
  final String? videoUrl;

  /// 错误明细（详情接口返回；列表接口可能为空）。
  final List<WorkoutReportError> errors;

  final DateTime? createdAt;

  /// 动作名称（连表查询返回）。
  final String? exerciseName;

  factory WorkoutSessionReport.fromJson(Map<String, Object?> json) {
    return WorkoutSessionReport(
      id: _asInt(json['id']),
      exerciseId: _asInt(json['exerciseId']),
      planTemplateId: _asInt(json['planTemplateId']),
      sessionDate: _asDate(json['sessionDate']),
      totalSets: _asInt(json['totalSets']),
      targetReps: _asInt(json['targetReps']),
      completedReps: _asInt(json['completedReps']),
      validReps: _asInt(json['validReps']),
      durationSeconds: _asInt(json['durationSeconds']),
      recordMode: _asText(json['recordMode']),
      formScore: _asDouble(json['formScore']),
      caloriesPerRep: _asDouble(json['caloriesPerRep']),
      calories: _asDouble(json['calories']),
      feeling: _asText(json['feeling']),
      errorCount: _asInt(json['errorCount']),
      note: _asText(json['note']),
      videoUrl: _asText(json['videoUrl']),
      errors: _asErrors(json['errors']),
      createdAt: _asDateTime(json['createdAt']),
      exerciseName: _asText(json['exerciseName']),
    );
  }
}

List<WorkoutReportError> _asErrors(Object? value) {
  if (value is! List) return const [];
  return [
    for (final row in value)
      if (row is Map)
        WorkoutReportError.fromJson(Map<String, Object?>.from(row)),
  ];
}

int? _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return int.tryParse(value?.toString() ?? '');
}

double? _asDouble(Object? value) {
  if (value is num) {
    return value.toDouble();
  }
  return double.tryParse(value?.toString() ?? '');
}

String? _asText(Object? value) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? null : text;
}

DateTime? _asDate(Object? value) {
  final date = _asDateTime(value);
  return date == null ? null : DateTime(date.year, date.month, date.day);
}

DateTime? _asDateTime(Object? value) {
  final text = _asText(value);
  if (text == null) {
    return null;
  }
  return DateTime.tryParse(text);
}
