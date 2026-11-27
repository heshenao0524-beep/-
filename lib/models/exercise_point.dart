/// 动作要领 / 注意事项，对应表 exercise_point。
///
/// 两类数据同表，用 [pointType] 区分：K=动作要领，A=注意事项；
/// 一个动作可对应多条要领、多条注意事项。
class ExercisePoint {
  const ExercisePoint({
    required this.id,
    required this.exerciseId,
    required this.pointType,
    required this.title,
    required this.content,
    this.sortNo,
  });

  static const typeKeyPoint = 'K';
  static const typeAttention = 'A';

  final int id;
  final int exerciseId;
  final String pointType;
  final String title;
  final String content;
  final int? sortNo;

  bool get isAttention => pointType == typeAttention;

  factory ExercisePoint.fromJson(Map<String, Object?> json) {
    return ExercisePoint(
      id: int.tryParse('${json['id']}') ?? 0,
      exerciseId: int.tryParse('${json['exerciseId']}') ?? 0,
      pointType: json['pointType']?.toString() ?? typeKeyPoint,
      title: json['title']?.toString() ?? '',
      content: json['content']?.toString() ?? '',
      sortNo: int.tryParse('${json['sortNo']}'),
    );
  }
}

/// 某个动作的动作要领 / 注意事项分组结果。
class ExercisePoints {
  const ExercisePoints({
    required this.exerciseId,
    this.keyPoints = const [],
    this.attentions = const [],
  });

  final int exerciseId;
  final List<ExercisePoint> keyPoints;
  final List<ExercisePoint> attentions;

  bool get isEmpty => keyPoints.isEmpty && attentions.isEmpty;

  factory ExercisePoints.fromJson(Map<String, Object?> json) {
    List<ExercisePoint> parse(Object? raw) {
      if (raw is! List) return const [];
      return [
        for (final item in raw)
          if (item is Map)
            ExercisePoint.fromJson(Map<String, Object?>.from(item)),
      ];
    }

    return ExercisePoints(
      exerciseId: int.tryParse('${json['exerciseId']}') ?? 0,
      keyPoints: parse(json['keyPoints']),
      attentions: parse(json['attentions']),
    );
  }
}
