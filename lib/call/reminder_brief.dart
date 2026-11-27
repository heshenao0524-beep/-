import '../api/business/exercise_api.dart';
import '../api/business/plan_template_api.dart';
import '../models/user_plan_schedule.dart';
import '../utils/lina_log.dart';

/// 提醒来电要说的事实：今天练什么部位、练多久、几点开始、还有多久。
///
/// 全部在客户端算好交给模型，模型只负责说得自然。真机实测：只给“问好、提醒训练”
/// 时，凌晨三点它说“早上好”，也不说几点开始、还有多久，因为它根本不知道这些。
class ReminderBrief {
  const ReminderBrief({
    required this.trainingAt,
    required this.now,
    this.bodyParts = const [],
    this.planName,
    this.minutes,
  });

  final DateTime trainingAt;
  final DateTime now;

  /// 练的部位，去重后按计划顺序，如 [胸, 肩]。不报具体动作。
  final List<String> bodyParts;
  final String? planName;
  final int? minutes;

  /// 时段，用来问好。按现在的时间，不是训练时间。
  static String partOfDay(DateTime t) {
    final h = t.hour;
    if (h < 5) return '凌晨';
    if (h < 9) return '早上';
    if (h < 12) return '上午';
    if (h < 14) return '中午';
    if (h < 18) return '下午';
    return '晚上';
  }

  /// “七点半”“十九点零五”这类口语说法，避免模型念出“19:05”。
  static String spokenTime(DateTime t) {
    final h = t.hour;
    final m = t.minute;
    final hour = h <= 12 ? h : h - 12;
    final prefix = h < 5
        ? '凌晨'
        : h < 12
        ? '上午'
        : h < 13
        ? '中午'
        : h < 18
        ? '下午'
        : '晚上';
    final minute = m == 0
        ? '点'
        : m == 30
        ? '点半'
        : '点${m.toString()}分';
    return '$prefix$hour$minute';
  }

  /// 还有多久，口语。不足一分钟算“马上”。
  static String spokenUntil(Duration d) {
    final minutes = d.inMinutes;
    if (minutes < 1) return '马上就开始';
    if (minutes < 60) return '还有$minutes分钟';
    final h = minutes ~/ 60;
    final m = minutes % 60;
    return m == 0 ? '还有$h个小时' : '还有$h个小时$m分钟';
  }

  /// 写进提示词的事实。字段缺失时如实写“不知道”，让模型不要编。
  String facts() {
    final parts = bodyParts.isEmpty ? '不知道（不要编，就说今天的训练）' : bodyParts.join('、');
    final length = minutes == null ? '不知道（不要编，不提时长）' : '大约$minutes分钟';
    return '''
现在：${partOfDay(now)}（${_hm(now)}）
今天练的部位：$parts
${planName == null || planName!.isEmpty ? '' : '计划名称：$planName\n'}练多久：$length
几点开始：${spokenTime(trainingAt)}（${_hm(trainingAt)}）
离开始：${spokenUntil(trainingAt.difference(now))}''';
  }

  static String _hm(DateTime d) =>
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  /// 查这次排期的部位和时长。查不到的部分留空，不影响打电话。
  static Future<ReminderBrief> load({
    required DateTime trainingAt,
    required DateTime now,
    required List<UserPlanSchedule> schedules,
    PlanTemplateApi? plans,
    ExerciseApi? exercises,
  }) async {
    UserPlanSchedule? schedule;
    for (final s in schedules) {
      if (s.scheduledDate == trainingAt) schedule = s;
    }
    if (schedule == null) {
      return ReminderBrief(trainingAt: trainingAt, now: now);
    }
    final parts = <String>[];
    try {
      final id = schedule.planTemplateId;
      if (id != null) {
        final plan = await (plans ?? PlanTemplateApi.instance).getTemplate(id);
        final api = exercises ?? ExerciseApi.instance;
        for (final item in plan.items) {
          try {
            final e = await api.getLibraryExercise(
              id: item.exerciseId,
              code: item.exerciseCode,
            );
            final part = e?.primaryMuscleName?.trim() ?? '';
            if (part.isNotEmpty && !parts.contains(part)) parts.add(part);
          } catch (_) {}
        }
      }
    } catch (e) {
      linaLog('call', '查训练部位失败：$e');
    }
    linaLog(
      'call',
      '提醒来电：部位 ${parts.isEmpty ? '未知' : parts.join('、')}，${schedule.estMinutes ?? '?'} 分钟',
    );
    return ReminderBrief(
      trainingAt: trainingAt,
      now: now,
      bodyParts: parts,
      planName: schedule.planName,
      minutes: schedule.estMinutes,
    );
  }
}
