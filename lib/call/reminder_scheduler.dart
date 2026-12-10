import '../models/user_plan_schedule.dart';
import '../utils/lina_log.dart';
import '../api/business/schedule_api.dart';
import 'reminder_planner.dart';

/// 把提醒来电交给系统的后端。
///
/// 安卓或 iOS 由本地通知负责后台来电，前台由 IncomingCallWatcher 提示。
abstract interface class ReminderBackend {
  /// 系统是否允许弹出提醒（通知权限等）。
  Future<bool> isPermitted();

  /// 安排一次来电。同一个 [PlannedReminder.id] 再次安排应当覆盖，不重复。
  Future<void> schedule(PlannedReminder r);

  Future<void> cancel(String id);

  /// 取消系统里所有已排的提醒，包括上一个进程排的（退出登录、换账号时用）。
  Future<void> cancelAll();
}

/// 什么都不做的后端：原生通知接入前使用，也是单测的默认值。
class NoopReminderBackend implements ReminderBackend {
  @override
  Future<bool> isPermitted() async => false;
  @override
  Future<void> schedule(PlannedReminder r) async {}
  @override
  Future<void> cancel(String id) async {}
  @override
  Future<void> cancelAll() async {}
}

/// 让系统里已排好的提醒和当前排期、设置保持一致：新增的安排，改期、完成、关闭、
/// 删除的取消。排期变化后（改计划、通话改期、训练完成、改设置）调用 [reconcile]。
class ReminderScheduler {
  ReminderScheduler({
    required this.backend,
    ScheduleApi? api,
    this.planner = const ReminderPlanner(),
    DateTime Function()? now,
  }) : _api = api ?? ScheduleApi.instance,
       _now = now ?? DateTime.now;

  final ReminderBackend backend;
  final ReminderPlanner planner;
  final ScheduleApi _api;
  final DateTime Function() _now;

  /// 当前前台需要关注的预约。系统闹钟的实际登记状态单独记录。
  List<PlannedReminder> _current = const [];
  List<PlannedReminder> get current => List.unmodifiable(_current);

  final _registered = <String, PlannedReminder>{};
  Future<void> _tail = Future.value();

  Future<T> _inOrder<T>(Future<T> Function() action) {
    final next = _tail.then((_) => action());
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  /// Serialize schedule changes, including logout, so an older fetch cannot
  /// overwrite a newer time or reinstate a cancelled alarm.
  Future<({int scheduled, int cancelled, bool ok})> reconcile(
    ReminderSettings settings,
  ) => _inOrder(() async {
    final now = _now();
    final today = DateTime(now.year, now.month, now.day);
    var ok = true;
    List<PlannedReminder> next;
    try {
      final schedules = settings.enabled
          ? await _api.listMine(
              beginDate: today,
              endDate: today.add(const Duration(days: 8)),
            )
          : <UserPlanSchedule>[];
      next = planner.plan(
        schedules: schedules,
        settings: settings,
        now: _now(),
      );
      _explain(schedules, settings, next);
    } catch (_) {
      // Explicit callbacks are local appointments, independent of the plan API.
      ok = false;
      final callback = planner.plan(
        schedules: const [],
        settings: settings,
        now: _now(),
      );
      next = [
        ...callback,
        for (final r in _current)
          if (!r.isCallback &&
              settings.enabled &&
              r.fireAt.isAfter(_now()) &&
              !settings.isQuiet(r.fireAt) &&
              !callback.any((c) => c.fireAt == r.fireAt))
            r,
      ];
    }
    _current = next;
    var cancelled = 0, added = 0;
    final ids = next.map((r) => r.id).toSet();
    for (final id in _registered.keys.toList()) {
      if (ids.contains(id)) continue;
      try {
        await backend.cancel(id);
        _registered.remove(id);
        cancelled++;
      } catch (_) {
        ok = false;
      }
    }
    for (final r in next) {
      if (_registered[r.id] == r) continue;
      try {
        await backend.schedule(r);
        _registered[r.id] = r;
        added++;
      } catch (_) {
        ok = false;
        linaLog('remind', '系统未登记 ${r.id}，保留前台提醒');
      }
    }
    linaLog('remind', '重排完成：新排 $added 个，取消 $cancelled 个，当前共 ${next.length} 个');
    return (scheduled: added, cancelled: cancelled, ok: ok);
  });

  /// 取消全部（退出登录时）。
  Future<void> cancelAll() => _inOrder(() async {
    for (final r in _current) {
      try {
        await backend.cancel(r.id);
      } catch (_) {}
    }
    _current = const [];
    _registered.clear();
    // 上一个进程排的通知调度器不认识：让后端整体清一遍。
    try {
      await backend.cancelAll();
    } catch (_) {}
  });

  /// 真机排查：把每条排期为什么打、为什么不打写进日志。规则本身在 [ReminderPlanner]。
  void _explain(
    List<UserPlanSchedule> schedules,
    ReminderSettings settings,
    List<PlannedReminder> next,
  ) {
    String hm(DateTime d) =>
        '${d.month}/${d.day} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    linaLog(
      'remind',
      '设置：${settings.enabled ? '开' : '关'}，提前 ${settings.leadTime.inMinutes} 分钟'
          '${settings.quietStartMinutes == null ? '' : '，有免打扰'}；取到 ${schedules.length} 条排期',
    );
    if (!settings.enabled) return;
    final planned = {for (final r in next) r.scheduleId};
    final now = _now();
    for (final x in schedules) {
      if (planned.contains(x.id)) {
        final r = next.firstWhere((r) => r.scheduleId == x.id);
        linaLog(
          'remind',
          '排期 ${x.id} ${hm(x.scheduledDate)}：会在 ${hm(r.fireAt)} 来电',
        );
        continue;
      }
      final fire = x.scheduledDate.subtract(settings.leadTime);
      final why = x.status != 'planned'
          ? '状态是 ${x.status}，不是待训练'
          : !x.hasScheduledTime
          ? '没有设置具体时间（时间是 00:00）'
          : !fire.isAfter(now)
          ? '来电时间 ${hm(fire)} 已经过了'
          : settings.isQuiet(fire)
          ? '来电时间在免打扰时段'
          : '当天已经练过，或超过 7 天';
      linaLog('remind', '排期 ${x.id} ${hm(x.scheduledDate)}：不打，$why');
    }
  }
}
