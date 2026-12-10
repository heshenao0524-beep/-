import '../models/user_plan_schedule.dart';

/// 提醒来电的设置。方案第 10.4 节：提前 30 分钟、可关闭、有免打扰时段。
class ReminderSettings {
  const ReminderSettings({
    this.enabled = true,
    this.leadTime = const Duration(minutes: 30),
    this.quietStartMinutes,
    this.quietEndMinutes,
    this.callbackAt,
  });

  /// 在对话中明确约定的下一次来电（用户本地时刻）。
  final DateTime? callbackAt;

  /// 总开关。
  final bool enabled;

  /// 训练前多久打。
  final Duration leadTime;

  /// 免打扰时段，用当天的分钟数表示（0 到 1439）。两个都为空表示没有免打扰。
  /// 可以跨午夜，如 22:00 到 07:00 是 1320 和 420。
  final int? quietStartMinutes;
  final int? quietEndMinutes;

  bool get hasQuietHours =>
      quietStartMinutes != null && quietEndMinutes != null;

  /// 可选的提前时间（分钟）。与契约 reminder_advance_minutes 的选项一致。
  static const leadOptions = [15, 30, 60];

  ReminderSettings copyWith({
    bool? enabled,
    Duration? leadTime,
    int? quietStartMinutes,
    int? quietEndMinutes,
    bool clearQuiet = false,
    DateTime? callbackAt,
  }) => ReminderSettings(
    callbackAt: callbackAt ?? this.callbackAt,
    enabled: enabled ?? this.enabled,
    leadTime: leadTime ?? this.leadTime,
    quietStartMinutes: clearQuiet
        ? null
        : (quietStartMinutes ?? this.quietStartMinutes),
    quietEndMinutes: clearQuiet
        ? null
        : (quietEndMinutes ?? this.quietEndMinutes),
  );

  Map<String, Object?> toJson() => {
    if (callbackAt != null) 'callbackAt': callbackAt!.toUtc().toIso8601String(),
    'enabled': enabled,
    'leadMinutes': leadTime.inMinutes,
    if (quietStartMinutes != null) 'quietStart': quietStartMinutes,
    if (quietEndMinutes != null) 'quietEnd': quietEndMinutes,
  };

  /// 读取。缺字段、类型不对、数值越界都回退到默认值，不抛异常。
  static ReminderSettings fromJson(Object? raw) {
    if (raw is! Map) return const ReminderSettings();
    int? minutes(Object? v) {
      if (v is! num) return null;
      final i = v.toInt();
      return (i >= 0 && i < 24 * 60) ? i : null;
    }

    final lead = raw['leadMinutes'];
    final leadMin = (lead is num && lead >= 1 && lead <= 24 * 60)
        ? lead.toInt()
        : 30;
    final qs = minutes(raw['quietStart']);
    final qe = minutes(raw['quietEnd']);
    // 免打扰要成对出现，只有一边当作没有。
    final pair = qs != null && qe != null;
    return ReminderSettings(
      callbackAt: DateTime.tryParse('${raw['callbackAt']}')?.toLocal(),
      enabled: raw['enabled'] != false,
      leadTime: Duration(minutes: leadMin),
      quietStartMinutes: pair ? qs : null,
      quietEndMinutes: pair ? qe : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ReminderSettings &&
      other.enabled == enabled &&
      other.callbackAt == callbackAt &&
      other.leadTime == leadTime &&
      other.quietStartMinutes == quietStartMinutes &&
      other.quietEndMinutes == quietEndMinutes;

  @override
  int get hashCode => Object.hash(
    enabled,
    leadTime,
    quietStartMinutes,
    quietEndMinutes,
    callbackAt,
  );

  /// [at] 是否落在免打扰时段里。
  bool isQuiet(DateTime at) {
    if (!hasQuietHours) return false;
    final m = at.hour * 60 + at.minute;
    final s = quietStartMinutes!, e = quietEndMinutes!;
    if (s == e) return false;
    return s < e ? (m >= s && m < e) : (m >= s || m < e);
  }
}

/// 一次计划好的提醒来电。
class PlannedReminder {
  const PlannedReminder({
    required this.id,
    required this.fireAt,
    required this.trainingAt,
    required this.scheduleId,
  });

  factory PlannedReminder.callback(DateTime at) => PlannedReminder(
    id: 'callback-${at.millisecondsSinceEpoch}',
    fireAt: at,
    trainingAt: at,
    scheduleId: null,
  );

  bool get isCallback => id.startsWith('callback-');

  /// 稳定的标识，同一个排期同一个时间得到同一个 id，方便重排时去重和取消。
  final String id;

  /// 什么时候打。
  final DateTime fireAt;

  /// 训练时间。
  final DateTime trainingAt;

  final int? scheduleId;

  @override
  bool operator ==(Object other) =>
      other is PlannedReminder && other.id == id && other.fireAt == fireAt;

  @override
  int get hashCode => Object.hash(id, fireAt);
}

/// 根据排期算出该打哪些提醒来电。纯函数，不碰系统通知，所以能完整测试。
///
/// 规则：
/// - 只给**设置了具体时间**的排期打。没设时间（00:00）没法算“提前 30 分钟”。
/// - 已完成或已跳过的不打。
/// - 提前 [ReminderSettings.leadTime] 打；这个时间已经过去就不打（不补打）。
/// - 当天已经训练过（有已完成的排期）就不再给当天其他排期打。
/// - 落在免打扰时段里的不打，也不顺延——顺延会把电话打到用户不想被打扰的别的时间。
/// - 开关关闭一个都不打。
class ReminderPlanner {
  const ReminderPlanner();

  List<PlannedReminder> plan({
    required List<UserPlanSchedule> schedules,
    required ReminderSettings settings,
    required DateTime now,
    int maxAheadDays = 7,
  }) {
    if (!settings.enabled) return const [];
    final horizon = now.add(Duration(days: maxAheadDays));

    // 当天已经练过的日期。
    final trainedDays = <DateTime>{
      for (final s in schedules)
        if (s.status == 'done') _day(s.scheduledDate),
    };

    final callback = settings.callbackAt;
    final out = <PlannedReminder>[
      if (callback != null &&
          callback.isAfter(now) &&
          !settings.isQuiet(callback))
        PlannedReminder.callback(callback),
    ];
    for (final s in schedules) {
      if (s.status != 'planned') continue; // 已完成、已跳过
      if (!s.hasScheduledTime) continue;
      if (trainedDays.contains(_day(s.scheduledDate))) continue;

      final fire = s.scheduledDate.subtract(settings.leadTime);
      if (!fire.isAfter(now)) continue; // 已经过了，不补打
      if (fire.isAfter(horizon)) continue;
      if (settings.isQuiet(fire) || fire == callback) continue;

      out.add(
        PlannedReminder(
          id: 'remind-${s.id ?? s.scheduledDate.millisecondsSinceEpoch}',
          fireAt: fire,
          trainingAt: s.scheduledDate,
          scheduleId: s.id,
        ),
      );
    }
    out.sort((a, b) => a.fireAt.compareTo(b.fireAt));
    return out;
  }

  /// 重排后要取消哪些：之前排过、现在不该再有的（改期、完成、关闭、删除）。
  List<String> toCancel({
    required Iterable<PlannedReminder> before,
    required Iterable<PlannedReminder> after,
  }) {
    final keep = {
      for (final r in after) '${r.id}@${r.fireAt.toIso8601String()}',
    };
    return [
      for (final r in before)
        if (!keep.contains('${r.id}@${r.fireAt.toIso8601String()}')) r.id,
    ];
  }

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);
}
