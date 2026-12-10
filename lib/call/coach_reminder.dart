import '../api/business/schedule_api.dart';
import '../voice/live/live_bridge.dart';
import 'plan_tools.dart';
import 'reminder_planner.dart';
import 'reminder_scheduler.dart';
import 'reminder_settings_store.dart';
import 'reminder_system.dart';

const scheduleReminderTool = ToolDef(
  name: 'schedule_reminder_call',
  description:
      '约定或修改下一次训练提醒电话的响铃时刻。用户明确让你在某时打电话提醒，就调用它。来电时间和训练开始时间可以不同。工具成功后才告诉他约好了。',
  parameters: {
    'type': 'object',
    'properties': {
      'call_at': {
        'type': 'string',
        'description': '明确钟点时提供本地来电时间，yyyy-MM-dd HH:mm',
      },
      'after_minutes': {
        'type': 'integer',
        'minimum': 1,
        'description': '用户说几分钟后打来时，提供该分钟数。和 call_at 只提供一个。',
      },
    },
  },
);

/// Store the explicit callback only after the OS accepts it. A replacement
/// keeps the old appointment until its successor has been saved.
class CoachReminder {
  CoachReminder({
    required this.store,
    required this.backend,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;
  factory CoachReminder.forUser(String id) => CoachReminder(
    store: ReminderSettingsStore.forUser(id),
    backend: NativeReminderSystem.instance.backend,
  );
  final ReminderSettingsStore store;
  final ReminderBackend backend;
  final DateTime Function() _now;

  Future<Map<String, Object?>> schedule(Map<String, Object?> args) async {
    final now = _now();
    final minutes = args['after_minutes'];
    final absolute = args['call_at'];
    final DateTime? at;
    if (minutes == null && absolute is String) {
      at = PlanTools.parseTime(absolute);
    } else if (absolute == null &&
        minutes is int &&
        minutes >= 1 &&
        minutes <= 525600) {
      at = now.add(Duration(minutes: minutes));
    } else {
      at = null;
    }
    if (at == null || !at.isAfter(now)) {
      return {'ok': false, 'reason': '请确认一个将来的本地来电时刻'};
    }
    if (store.userId.isEmpty) return {'ok': false, 'reason': '请先登录'};
    final scheduled = at;
    return store.updateCallback((settings) async {
      if (!settings.enabled) {
        return {'ok': false, 'reason': '训练提醒来电已关闭，可以在设置中开启'};
      }
      if (settings.isQuiet(scheduled)) {
        return {'ok': false, 'reason': '这个时刻在免打扰时段，请选别的时间'};
      }
      if (!await backend.isPermitted()) {
        return {'ok': false, 'reason': '系统通知权限未开启，请先到提醒来电设置开启'};
      }
      final next = PlannedReminder.callback(scheduled);
      try {
        await backend.schedule(next);
        await store.save(settings.copyWith(callbackAt: scheduled));
      } catch (_) {
        if (settings.callbackAt != scheduled) await backend.cancel(next.id);
        return {'ok': false, 'reason': '系统没能登记准点来电，请检查通知和精确闹钟权限后重试'};
      }
      final old = settings.callbackAt;
      if (old != null && old != scheduled) {
        await backend.cancel(PlannedReminder.callback(old).id);
      }
      return {'ok': true, 'call_at': ScheduleApi.formatDateTime(scheduled)};
    });
  }
}
