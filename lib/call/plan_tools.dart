import 'dart:async';

import 'call_models.dart';
import 'plan_editor.dart';

/// 排期变了（改时间、新增、完成）的全局信号。提醒宿主听到后立刻重排来电，
/// 不用等 App 回到前台。
class ScheduleChanges {
  ScheduleChanges._();

  static final _controller = StreamController<void>.broadcast();

  static Stream<void> get stream => _controller.stream;

  static void notify() => _controller.add(null);
}

/// 看计划、改训练时间：电话和文字对话共用的实现。
///
/// 只做后端真的支持的事（改排期时间）。校验都在 [PlanEditor] 里。
class PlanTools {
  PlanTools(this.editor, {DateTime Function()? now})
    : _now = now ?? editor.now;

  final PlanEditor editor;
  final DateTime Function() _now;

  /// 今天排期的简短描述，给对话页和主动电话放进系统提示词。读取失败返回 `'未知'`。
  Future<String> describeToday() async {
    try {
      final list = await editor.upcoming(days: 1);
      final now = _now();
      final todayItems = [
        for (final s in list)
          if (_sameDay(s.scheduledDate, now) && s.status != 'skipped') s,
      ];
      if (todayItems.isEmpty) return '今天暂无训练排期';
      return [
        for (final s in todayItems)
          '${s.hasScheduledTime ? '${s.scheduledTimeLabel} ' : ''}'
              '${(s.planName ?? '').trim().isEmpty ? '训练安排' : s.planName!.trim()}'
              '${s.estMinutes != null && s.estMinutes! > 0 ? '（约${s.estMinutes}分钟）' : ''}'
              '${s.status == 'done' ? '（已完成）' : ''}',
      ].join('；');
    } catch (_) {
      return '未知';
    }
  }

  /// 一周内的安排，给模型看。
  Future<Map<String, Object?>> getPlan() async {
    final list = await editor.upcoming();
    final now = _now();
    return {
      'ok': true,
      'plans': [
        for (final s in list)
          {
            'date':
                '${s.scheduledDate.year}-'
                '${s.scheduledDate.month.toString().padLeft(2, '0')}-'
                '${s.scheduledDate.day.toString().padLeft(2, '0')}',
            'time': s.hasScheduledTime ? s.scheduledTimeLabel : null,
            'name': s.planName,
            'minutes': s.estMinutes,
            'done': s.status == 'done',
            'today': _sameDay(s.scheduledDate, now),
          },
      ],
    };
  }

  /// 解析模型给的参数并校验。通过时返回待执行的改动，不写任何东西。
  Future<({Map<String, Object?> result, PendingChange? change})> planChange(
    Map<String, Object?> args, {
    bool Function()? trainingInProgress,
  }) async {
    final to = parseTime('${args['new_time'] ?? ''}');
    if (to == null) {
      return (
        result: <String, Object?>{
          'ok': false,
          'reason': '时间格式不对，要 yyyy-MM-dd HH:mm',
        },
        change: null,
      );
    }
    final date = parseDate('${args['date'] ?? ''}');
    final isToday = _sameDay(date ?? _now(), _now());
    if (isToday && (trainingInProgress?.call() ?? false)) {
      return (
        result: <String, Object?>{
          'ok': false,
          'reason': '训练进行中，今天的计划已锁定，请在训练页里调整',
        },
        change: null,
      );
    }
    final planned = await editor.planPostpone(to: to, onDate: date);
    final c = planned.change;
    if (c == null) {
      return (
        result: <String, Object?>{
          'ok': false,
          'reason': planned.error ?? '改不了',
        },
        change: null,
      );
    }
    return (
      result: <String, Object?>{'ok': true, 'summary': c.summary},
      change: c,
    );
  }

  /// 长期改训练时间：解析 `time`（HH:mm）并校验。不写任何东西。
  Future<({Map<String, Object?> result, PendingChange? change})> planLongTerm(
    Map<String, Object?> args, {
    bool Function()? trainingInProgress,
  }) async {
    // 长期改时间会把已排好的训练（含今天的）一起挪：训练进行中不动。
    if (trainingInProgress?.call() ?? false) {
      return (
        result: <String, Object?>{
          'ok': false,
          'reason': '训练进行中，计划已锁定，请训练结束后再调整',
        },
        change: null,
      );
    }
    final m = RegExp(
      r'^(\d{1,2}):(\d{2})$',
    ).firstMatch('${args['time'] ?? ''}'.trim());
    if (m == null) {
      return (
        result: <String, Object?>{'ok': false, 'reason': '时间格式不对，要 HH:mm'},
        change: null,
      );
    }
    final planned = await editor.planLongTerm(
      hour: int.parse(m.group(1)!),
      minute: int.parse(m.group(2)!),
    );
    final c = planned.change;
    if (c == null) {
      return (
        result: <String, Object?>{
          'ok': false,
          'reason': planned.error ?? '改不了',
        },
        change: null,
      );
    }
    return (
      result: <String, Object?>{'ok': true, 'summary': c.summary},
      change: c,
    );
  }

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  static DateTime? parseTime(String raw) {
    final m = RegExp(
      r'^(\d{4})-(\d{1,2})-(\d{1,2})[ T](\d{1,2}):(\d{2})$',
    ).firstMatch(raw.trim());
    if (m == null) return null;
    final v = [for (var i = 1; i <= 5; i++) int.parse(m.group(i)!)];
    if (v[1] < 1 || v[1] > 12 || v[2] < 1 || v[2] > 31) return null;
    if (v[3] > 23 || v[4] > 59) return null;
    final d = DateTime(v[0], v[1], v[2], v[3], v[4]);
    // 例如 2 月 31 日会被 DateTime 滚动到 3 月，这种按非法处理。
    if (d.month != v[1] || d.day != v[2]) return null;
    return d;
  }

  static DateTime? parseDate(String raw) {
    final m = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})$').firstMatch(raw.trim());
    if (m == null) return null;
    final y = int.parse(m.group(1)!),
        mo = int.parse(m.group(2)!),
        d = int.parse(m.group(3)!);
    final date = DateTime(y, mo, d);
    return (date.month == mo && date.day == d) ? date : null;
  }
}
