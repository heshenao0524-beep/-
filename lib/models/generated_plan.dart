import 'plan_template.dart';

/// `/app/question` 返回的 AI 方案。
///
/// 后端返回 questionnaire / planTemplate / schedule / meta 四块，这里只保留
/// 移动端展示需要的部分；动作项复用 [PlanTemplateItem]。
class GeneratedPlan {
  const GeneratedPlan({
    required this.planName,
    this.intro,
    this.weeks,
    this.weeklyCount,
    this.sessionMinutes,
    this.days = const [],
    this.meta = const {},
    this.questionnaire = const {},
    this.raw = const {},
  });

  final String planName;
  final String? intro;
  final int? weeks;
  final int? weeklyCount;
  final int? sessionMinutes;
  final List<GeneratedPlanDay> days;
  final Map<String, Object?> meta;
  final Map<String, Object?> questionnaire;

  /// `/app/question` 的原始返回，确认方案时原样回传。
  final Map<String, Object?> raw;

  Map<String, Object?> get confirmPayload => {
    'questionnaire': raw['questionnaire'] ?? questionnaire,
    'planTemplate': raw['planTemplate'],
    'schedule': raw['schedule'],
    'meta': raw['meta'] ?? meta,
  };

  bool get isEmpty => planName.trim().isEmpty && days.isEmpty;

  /// 第一周训练日；后端没给 weekNo 时取前 7 天。
  List<GeneratedPlanDay> get firstWeek {
    final week = days.where((day) => day.weekNo == 1).toList();
    if (week.isNotEmpty) {
      return week;
    }
    return days.take(7).toList();
  }

  int get effectiveWeeklyCount => weeklyCount ?? firstWeek.length;

  int get effectiveSessionMinutes {
    final firstWeek = this.firstWeek;
    if (sessionMinutes != null) {
      return sessionMinutes!;
    }
    return firstWeek.isEmpty ? 0 : firstWeek.first.durationMinutes ?? 0;
  }

  factory GeneratedPlan.fromJson(Map<String, dynamic> json) {
    final template = json['planTemplate'];
    final plan = template is Map
        ? Map<String, Object?>.from(template)
        : const {};
    final schedule = json['schedule'];
    final meta = json['meta'];
    final questionnaire = json['questionnaire'];
    return GeneratedPlan(
      planName: plan['name']?.toString() ?? '',
      intro: plan['intro']?.toString(),
      weeks: int.tryParse('${plan['weeks']}'),
      weeklyCount: int.tryParse('${plan['weeklyCount']}'),
      sessionMinutes:
          int.tryParse('${plan['sessionMinutes']}') ??
          int.tryParse('${plan['estMinutes']}'),
      days: [
        if (schedule is List)
          for (final entry in schedule)
            if (entry is Map)
              GeneratedPlanDay.fromJson(Map<String, Object?>.from(entry)),
      ],
      meta: meta is Map
          ? Map<String, Object?>.from(meta)
          : const <String, Object?>{},
      questionnaire: questionnaire is Map
          ? Map<String, Object?>.from(questionnaire)
          : const <String, Object?>{},
      raw: Map<String, Object?>.from(json),
    );
  }
}

class GeneratedPlanDay {
  const GeneratedPlanDay({
    this.date,
    this.dayOfWeek,
    this.dayName = '',
    this.weekNo,
    this.scheduledDate,
    this.time,
    this.durationMinutes,
    this.planName,
    this.status = 'planned',
    this.items = const [],
  });

  final String? date;
  final int? dayOfWeek;
  final String dayName;
  final int? weekNo;
  final String? scheduledDate;
  final String? time;
  final int? durationMinutes;
  final String? planName;
  final String status;
  final List<PlanTemplateItem> items;

  String get dayLabel {
    final name = dayName.trim();
    if (name.isNotEmpty) {
      return name.substring(name.length - 1);
    }
    const labels = ['一', '二', '三', '四', '五', '六', '日'];
    final index = (dayOfWeek ?? 1) - 1;
    return index >= 0 && index < labels.length ? labels[index] : '';
  }

  String get itemSummary =>
      '${items.length} 个动作${(time ?? '').isEmpty ? '' : ' · ${time!}'}';

  factory GeneratedPlanDay.fromJson(Map<String, Object?> json) {
    final items = json['items'];
    return GeneratedPlanDay(
      date: json['date']?.toString(),
      dayOfWeek: int.tryParse('${json['dayOfWeek']}'),
      dayName: json['dayOfWeekName']?.toString() ?? '',
      weekNo: int.tryParse('${json['weekNo']}'),
      scheduledDate: json['scheduledDate']?.toString(),
      time: json['time']?.toString(),
      durationMinutes:
          int.tryParse('${json['durationMinutes']}') ??
          int.tryParse('${json['estMinutes']}'),
      planName: json['planName']?.toString(),
      status: json['status']?.toString() ?? 'planned',
      items: [
        if (items is List)
          for (final item in items)
            if (item is Map)
              PlanTemplateItem.fromJson(Map<String, Object?>.from(item)),
      ],
    );
  }
}
