/// 训练计划模板，对应表 plan_templates。
class PlanTemplate {
  const PlanTemplate({
    this.id,
    this.name = '',
    this.weekNo,
    this.estMinutes,
    this.intro,
    this.isActive,
    this.items = const [],
  });

  final int? id;

  /// 计划名称，例如「全身基础」。
  final String name;

  /// 第几周。
  final int? weekNo;

  /// 预计时长（分钟）。
  final int? estMinutes;

  final String? intro;
  final int? isActive;

  /// 计划动作项，按 orderNo 升序。
  final List<PlanTemplateItem> items;

  factory PlanTemplate.fromJson(Map<String, Object?> json) {
    return PlanTemplate(
      id: int.tryParse('${json['id']}'),
      name: json['name']?.toString() ?? '',
      weekNo: int.tryParse('${json['weekNo']}'),
      estMinutes: int.tryParse('${json['estMinutes']}'),
      intro: json['intro']?.toString(),
      isActive: int.tryParse('${json['isActive']}'),
      items: [
        if (json['items'] is List)
          for (final item in json['items'] as List)
            if (item is Map)
              PlanTemplateItem.fromJson(Map<String, Object?>.from(item)),
      ],
    );
  }
}

/// 计划动作项，对应表 plan_template_items（含连表返回的动作名/编码）。
class PlanTemplateItem {
  const PlanTemplateItem({
    this.id,
    this.planTemplateId,
    this.exerciseId,
    this.orderNo,
    this.targetSets,
    this.targetType,
    this.targetReps,
    this.targetSeconds,
    this.recordMode,
    this.exerciseName,
    this.exerciseCode,
  });

  final int? id;
  final int? planTemplateId;
  final int? exerciseId;
  final int? orderNo;

  /// 目标组数。
  final int? targetSets;

  /// reps / duration。
  final String? targetType;

  /// 每组次数。
  final int? targetReps;

  /// 每组秒数（平板支撑这类按时间计的动作）。
  final int? targetSeconds;

  /// ai_coaching / manual。
  final String? recordMode;

  final String? exerciseName;
  final String? exerciseCode;

  bool get isAiCoaching => recordMode == 'ai_coaching';

  String get displayName {
    final name = exerciseName?.trim() ?? '';
    if (name.isNotEmpty) {
      return name;
    }
    final code = exerciseCode?.trim() ?? '';
    return code.isEmpty ? '未命名动作' : code;
  }

  /// 「3 组 × 8 次」/「3 组 × 30 秒」，字段缺失时降级显示。
  String get targetLabel {
    final measure = switch (targetType) {
      'duration' => targetSeconds == null ? null : '$targetSeconds 秒',
      'reps' => targetReps == null ? null : '$targetReps 次',
      _ =>
        targetSeconds != null
            ? '$targetSeconds 秒'
            : targetReps == null
            ? null
            : '$targetReps 次',
    };
    if (targetSets != null && measure != null) {
      return '$targetSets 组 × $measure';
    }
    if (measure != null) {
      return measure;
    }
    if (targetSets != null) {
      return '$targetSets 组';
    }

    return '按计划完成';
  }

  factory PlanTemplateItem.fromJson(Map<String, Object?> json) {
    return PlanTemplateItem(
      id: int.tryParse('${json['id']}'),
      planTemplateId: int.tryParse('${json['planTemplateId']}'),
      exerciseId: int.tryParse('${json['exerciseId']}'),
      orderNo: int.tryParse('${json['orderNo']}'),
      targetSets: int.tryParse('${json['targetSets']}'),
      targetType: json['targetType']?.toString(),
      targetReps: int.tryParse('${json['targetReps']}'),
      targetSeconds: int.tryParse('${json['targetSeconds']}'),
      recordMode: json['recordMode']?.toString(),
      exerciseName: json['exerciseName']?.toString(),
      exerciseCode: json['exerciseCode']?.toString(),
    );
  }
}
