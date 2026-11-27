import 'exercise_rule.dart';

/// 动作库实体，对应表 exercise。
class Exercise {
  const Exercise({
    this.id,
    required this.code,
    required this.name,
    this.nameEn,
    this.primaryMuscle,
    this.primaryMuscleName,
    this.muscleTags,
    this.equipment,
    this.difficulty,
    this.aiCoaching,
    this.videoUrl,
    this.imageUrl,
    this.thumbUrl,
    this.view = 'front',
    this.status = 'draft',
    this.version,
    this.isActive,
    this.note,
    this.createdAt,
    this.updatedAt,
    this.rules = const [],
  });

  final int? id;
  final String code; // 例如 pec_fly_handle
  final String name;
  final String? nameEn;
  final String? primaryMuscle; // 字典 muscle_group_classification 的 dict_value
  final String? primaryMuscleName; // 字典翻译后的分类名，非表字段
  final String? muscleTags; // 涉及肌群，JSON 字符串
  final String? equipment; // 字典 exercise_equipment 的器械
  final String? difficulty; // beginner / basic / advanced
  final int? aiCoaching; // 是否支持 AI 指导：0 否 1 是
  final String? videoUrl;
  final String? imageUrl;
  final String? thumbUrl;
  final String view;
  final String status; // draft / experimental / validated
  final int? version; // 动作版本号
  final int? isActive; // 是否启用：0 否 1 是
  final String? note;
  final String? createdAt;
  final String? updatedAt;
  final List<ExerciseRule> rules; // 仅 listWithRules 接口返回

  /// 列表里的 AI 标签。
  bool get aiEnabled => aiCoaching == 1;

  factory Exercise.fromJson(Map<String, Object?> json) {
    return Exercise(
      id: int.tryParse('${json['id']}'),
      code: json['code']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      nameEn: json['nameEn']?.toString(),
      primaryMuscle: json['primaryMuscle']?.toString(),
      primaryMuscleName: json['primaryMuscleName']?.toString(),
      muscleTags: json['muscleTags']?.toString(),
      equipment: json['equipment']?.toString(),
      difficulty: json['difficulty']?.toString(),
      aiCoaching: int.tryParse('${json['aiCoaching']}'),
      videoUrl: json['videoUrl']?.toString(),
      imageUrl: json['imageUrl']?.toString(),
      thumbUrl: json['thumbUrl']?.toString(),
      view: json['view']?.toString() ?? 'front',
      status: json['status']?.toString() ?? 'draft',
      version: int.tryParse('${json['version']}'),
      isActive: int.tryParse('${json['isActive']}'),
      note: json['note']?.toString(),
      createdAt: json['createdAt']?.toString(),
      updatedAt: json['updatedAt']?.toString(),
      rules: [
        if (json['rules'] is List)
          for (final r in json['rules'] as List)
            if (r is Map) ExerciseRule.fromJson(Map<String, Object?>.from(r)),
      ],
    );
  }

  /// 提交给新增/修改接口；createdAt / updatedAt 由数据库生成，不提交。
  Map<String, Object?> toJson() => {
    if (id != null) 'id': id,
    'code': code,
    'name': name,
    if (nameEn != null) 'nameEn': nameEn,
    if (primaryMuscle != null) 'primaryMuscle': primaryMuscle,
    if (muscleTags != null) 'muscleTags': muscleTags,
    if (equipment != null) 'equipment': equipment,
    if (difficulty != null) 'difficulty': difficulty,
    if (aiCoaching != null) 'aiCoaching': aiCoaching,
    if (videoUrl != null) 'videoUrl': videoUrl,
    if (imageUrl != null) 'imageUrl': imageUrl,
    if (thumbUrl != null) 'thumbUrl': thumbUrl,
    'view': view,
    'status': status,
    if (version != null) 'version': version,
    if (isActive != null) 'isActive': isActive,
    'note': note,
  };
}
