import '../api/business/preferred_time_api.dart';
import '../api/business/schedule_api.dart';
import '../models/user_plan_schedule.dart';
import 'call_models.dart';

/// 电话和文字里能做的计划改动。
///
/// **后端现有接口只支持改排期的日期和时间**（`PUT /app/business/schedule`）。
/// 换动作、改组数次数、设休息日、改计划里的动作，后端都没有对应接口，
/// 这里不做，也不假装做。需要时由后端补接口，再在这里加。
class PlanEditor {
  PlanEditor({
    ScheduleApi? api,
    PreferredTimeApi? preferredTime,
    DateTime Function()? now,
  }) : _api = api ?? ScheduleApi.instance,
       _preferredOverride = preferredTime,
       _now = now ?? DateTime.now;

  final ScheduleApi _api;
  final PreferredTimeApi? _preferredOverride;

  /// 用到时才取默认实例：只改单次的场景不需要它。
  PreferredTimeApi get _preferred =>
      _preferredOverride ?? PreferredTimeApi.instance;
  final DateTime Function() _now;

  /// 当前时钟（供 [PlanTools] 等复用同一测试时钟）。
  DateTime now() => _now();

  /// 教练能做的事（写进工具说明，也用来拒绝做不到的请求）。
  /// - postpone：只改某一天的这一次训练。
  /// - preferred_time：长期改训练时间：偏好时间改掉，之后没练的排期都挪到这个时刻。
  static const supportedKinds = {'postpone', 'preferred_time'};

  /// 今天及以后的排期，按时间升序。给教练看计划用。
  Future<List<UserPlanSchedule>> upcoming({int days = 7}) async {
    final today = _day(_now());
    final list = await _api.listMine(
      beginDate: today,
      endDate: today.add(Duration(days: days)),
    );
    final sorted = [...list]
      ..sort((a, b) => a.scheduledDate.compareTo(b.scheduledDate));
    return sorted;
  }

  /// 把某一天的训练改到新的时间。校验不通过返回原因，不写任何东西。
  ///
  /// [to] 必须是将来的时间，且和已有排期不冲突（同一时间不放两个）。
  Future<({PendingChange? change, String? error})> planPostpone({
    required DateTime to,
    DateTime? onDate,
  }) async {
    final list = await upcoming(days: 14);
    final day = _day(onDate ?? _now());
    final target = [
      for (final s in list)
        if (_day(s.scheduledDate) == day && s.status != 'done') s,
    ];
    if (target.isEmpty) {
      return (change: null, error: '${_label(day)}没有待训练的安排');
    }
    if (target.length > 1) {
      return (change: null, error: '${_label(day)}有多个训练安排，需要用户说清楚改哪一个');
    }
    final s = target.single;
    if (s.id == null || s.planTemplateId == null) {
      return (change: null, error: '这条安排缺少信息，不能修改');
    }
    if (!to.isAfter(_now())) {
      return (change: null, error: '新的时间已经过去了');
    }
    // 同一时间不放两个排期。
    for (final other in list) {
      if (other.id != s.id && other.scheduledDate == to) {
        return (change: null, error: '那个时间已经有一个训练安排了');
      }
    }
    if (s.scheduledDate == to) {
      return (change: null, error: '新的时间和原来一样');
    }
    return (
      change: PendingChange(
        kind: 'postpone',
        scheduleId: s.id,
        from: s.scheduledDate,
        to: to,
        summary:
            '${_label(day)}的训练：${_time(s)} → ${_hm(to)}'
            '${_day(to) == day ? '' : '（${_label(_day(to))}）'}',
        detail: {'planTemplateId': s.planTemplateId, 'status': s.status},
      ),
      error: null,
    );
  }

  /// 长期改训练时间到每天 [hour]:[minute]。校验不通过返回原因，不写任何东西。
  ///
  /// 今天及以后、还没练的排期都挪到新时刻（日期不变）。今天的如果新时刻已经过了，
  /// 今天那一次不动，免得把今天的训练挪到过去。
  Future<({PendingChange? change, String? error})> planLongTerm({
    required int hour,
    required int minute,
  }) async {
    if (hour < 0 || hour > 23 || minute < 0 || minute > 59) {
      return (change: null, error: '时间不对');
    }
    final list = await upcoming(days: 14);
    final now = _now();
    final moves = <Map<String, Object?>>[];
    for (final s in list) {
      if (s.status == 'done' || s.id == null || s.planTemplateId == null) {
        continue;
      }
      final d = s.scheduledDate;
      final to = DateTime(d.year, d.month, d.day, hour, minute);
      if (!to.isAfter(now) || to == d) continue;
      moves.add({
        'id': s.id,
        'planTemplateId': s.planTemplateId,
        'status': s.status,
        'from': d.toIso8601String(),
        'to': to.toIso8601String(),
      });
    }
    final hm =
        '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';
    return (
      change: PendingChange(
        kind: 'preferred_time',
        scheduleId: null,
        from: null,
        to: null,
        summary:
            '以后每天的训练改到 $hm'
            '${moves.isEmpty ? '' : '（${moves.length} 次已排好的训练一起改）'}',
        detail: {'hour': hour, 'minute': minute, 'moves': moves},
      ),
      error: null,
    );
  }

  /// 执行一项改动。失败不抛异常，返回原因。
  Future<AppliedChange> apply(PendingChange c) async {
    if (c.kind == 'preferred_time') return _applyLongTerm(c);
    if (!supportedKinds.contains(c.kind)) {
      return AppliedChange(change: c, ok: false, reason: '这种改法我还做不了');
    }
    final id = c.scheduleId;
    final to = c.to;
    final planId = c.detail['planTemplateId'];
    if (id == null || to == null || planId is! int) {
      return AppliedChange(change: c, ok: false, reason: '这次改动的信息不全，我没法改');
    }
    try {
      await _api.updateSchedule(
        UserPlanSchedule(
          id: id,
          planTemplateId: planId,
          scheduledDate: to,
          status: '${c.detail['status'] ?? 'planned'}',
        ),
      );
      return AppliedChange(change: c, ok: true);
    } catch (e) {
      return AppliedChange(change: c, ok: false, reason: '我这边没存上，你可以在计划页自己改一下');
    }
  }

  Future<AppliedChange> _applyLongTerm(PendingChange c) async {
    final moves = c.detail['moves'];
    var failed = 0;
    if (moves is List) {
      for (final m in moves) {
        if (m is! Map) continue;
        final to = DateTime.tryParse('${m['to']}');
        final id = m['id'];
        final plan = m['planTemplateId'];
        if (to == null || id is! int || plan is! int) continue;
        try {
          await _api.updateSchedule(
            UserPlanSchedule(
              id: id,
              planTemplateId: plan,
              scheduledDate: to,
              status: '${m['status'] ?? 'planned'}',
            ),
          );
        } catch (_) {
          failed++;
        }
      }
    }
    // 偏好时间：后端接口没上线时只改排期，如实告诉用户。
    String? note;
    try {
      // 接口没上线时不去碰网络客户端（它要读配置，可能还没初始化）。
      if (_preferredOverride == null && !PreferredTimeApi.defaultEnabled) {
        throw UnsupportedError('偏好时间接口还没上线');
      }
      await _preferred.update(
        hour: c.detail['hour'] as int,
        minute: c.detail['minute'] as int,
      );
    } on UnsupportedError {
      note = '已排好的训练我改好了；问卷里的偏好时间暂时改不了，之后新排的训练可能还是原来的时间';
    } catch (_) {
      note = '已排好的训练我改好了；偏好时间没存上，你在偏好设置里再改一下';
    }
    if (failed > 0) {
      return AppliedChange(
        change: c,
        ok: false,
        reason: '有 $failed 次训练我没改成，你在计划页自己调一下',
      );
    }
    return AppliedChange(change: c, ok: true, reason: note);
  }

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

  String _label(DateTime day) {
    final diff = day.difference(_day(_now())).inDays;
    return switch (diff) {
      0 => '今天',
      1 => '明天',
      2 => '后天',
      _ => '${day.month}月${day.day}日',
    };
  }

  static String _hm(DateTime d) =>
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  static String _time(UserPlanSchedule s) =>
      s.hasScheduledTime ? s.scheduledTimeLabel : '未设时间';
}
