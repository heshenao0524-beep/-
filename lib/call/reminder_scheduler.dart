import '../models/user_plan_schedule.dart';
import '../utils/lina_log.dart';
import '../api/business/schedule_api.dart';
import 'reminder_planner.dart';

/// 把提醒来电交给系统的后端。
///
/// 真正的“到点弹来电”需要原生能力：安卓全屏通知加铃声，iOS 带铃声的时间敏感通知
/// （方案 10.4）。这些依赖本地通知插件和原生权限，**尚未接入**，所以现在默认用
/// [NoopReminderBackend]：规则和重排都正常运行，只是不会真的在后台弹出来电。
/// App 在前台时用应用内来电弹窗（见 [IncomingCallWatcher]）。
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

  /// 上一次排好的提醒，用来算要取消哪些。
  List<PlannedReminder> _current = const [];
  List<PlannedReminder> get current => List.unmodifiable(_current);

  /// 同步一次。返回新排了几个、取消了几个。失败不抛异常，保留上一次的结果。
  Future<({int scheduled, int cancelled, bool ok})> reconcile(
    ReminderSettings settings,
  ) async {
    try {
      final today = DateTime(_now().year, _now().month, _now().day);
      final schedules = await _api.listMine(
        beginDate: today,
        endDate: today.add(const Duration(days: 8)),
      );
      final next = planner.plan(
        schedules: schedules,
        settings: settings,
        now: _now(),
      );
      _explain(schedules, settings, next);
      final cancelIds = planner.toCancel(before: _current, after: next);
      for (final id in cancelIds) {
        await backend.cancel(id);
      }
      final before = {for (final r in _current) r};
      var added = 0;
      for (final r in next) {
        if (before.contains(r)) continue; // 没变的不重复安排
        await backend.schedule(r);
        added++;
      }
      _current = next;
      linaLog(
        'remind',
        '重排完成：新排 $added 个，取消 ${cancelIds.length} 个，当前共 ${next.length} 个',
      );
      return (scheduled: added, cancelled: cancelIds.length, ok: true);
    } catch (e) {
      linaLog('remind', '重排失败，保留上一次的结果：${e.runtimeType}: $e');
      return (scheduled: 0, cancelled: 0, ok: false);
    }
  }

  /// 取消全部（退出登录时）。
  Future<void> cancelAll() async {
    for (final r in _current) {
      try {
        await backend.cancel(r.id);
      } catch (_) {}
    }
    _current = const [];
    // 上一个进程排的通知调度器不认识：让后端整体清一遍。
    try {
      await backend.cancelAll();
    } catch (_) {}
  }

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
