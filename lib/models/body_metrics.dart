/// 身体数据，对应后台 body_metrics。
class BodyMetrics {
  const BodyMetrics({
    this.id,
    this.recordDate,
    this.weightKg,
    this.bodyFatPct,
    this.createdAt,
  });

  final int? id;
  final DateTime? recordDate;
  final double? weightKg;
  final double? bodyFatPct;
  final DateTime? createdAt;

  factory BodyMetrics.fromJson(Map<String, Object?> json) {
    return BodyMetrics(
      id: int.tryParse('${json['id']}'),
      recordDate: DateTime.tryParse(json['recordDate']?.toString() ?? ''),
      weightKg: double.tryParse('${json['weightKg']}'),
      bodyFatPct: double.tryParse('${json['bodyFatPct']}'),
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? ''),
    );
  }
}
