/// 训练报告错误明细：一条 = 某一次训练某个动作里的一个错误点。
///
/// 对应后台 `WorkoutReportError` / `workout_report_errors` 表。
class WorkoutReportError {
  const WorkoutReportError({
    this.id,
    this.reportId,
    this.setNo,
    this.repIndex,
    this.errorCode,
    this.errorType,
    this.errorMessage,
    this.severity,
    this.occurredAt,
    this.createdAt,
  });

  final int? id;
  final int? reportId;
  final int? setNo;
  final int? repIndex;

  /// 错误编码，例如 elbow_flare。
  final String? errorCode;

  /// 错误分类，例如 幅度不足 / 速度过快。
  final String? errorType;

  final String? errorMessage;

  /// info / warning / critical。
  final String? severity;

  final DateTime? occurredAt;
  final DateTime? createdAt;

  factory WorkoutReportError.fromJson(Map<String, Object?> json) {
    return WorkoutReportError(
      id: _asInt(json['id']),
      reportId: _asInt(json['reportId']),
      setNo: _asInt(json['setNo']),
      repIndex: _asInt(json['repIndex']),
      errorCode: _asText(json['errorCode']),
      errorType: _asText(json['errorType']),
      errorMessage: _asText(json['errorMessage']),
      severity: _asText(json['severity']),
      occurredAt: _asDateTime(json['occurredAt']),
      createdAt: _asDateTime(json['createdAt']),
    );
  }
}

int? _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '');
}

String? _asText(Object? value) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? null : text;
}

DateTime? _asDateTime(Object? value) {
  final text = _asText(value);
  if (text == null) return null;
  return DateTime.tryParse(text);
}
