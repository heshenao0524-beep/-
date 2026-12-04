import '../api/business/body_metrics_api.dart';
import '../api/business/plan_template_api.dart';
import '../api/business/questionnaire_api.dart';
import '../api/business/schedule_api.dart';
import '../api/business/user_feedback_api.dart';
import '../api/business/user_preferences_api.dart';
import '../api/system/user_api.dart';
import '../api/system/dict/dict_service.dart';
import '../api/v1/plan_v1_api.dart';
import '../api/v1/report_v1_api.dart';
import '../api/v1/video_v1_api.dart';
import '../call/chat_inbox.dart';
import '../call/reminder_settings_store.dart';
import '../memory/memory_provider.dart';
import '../memory/prefs_key_value_store.dart';
import '../models/v1/training_report.dart';
import '../network/lina_api_client.dart';
import '../pages/mine/training_profile_store.dart';
import '../video/training_video_store.dart';
import 'period_record_store.dart';
import 'training_records.dart';
import 'training_journal.dart';
import 'session_sync.dart';

String dayKey(DateTime d) => ScheduleApi.formatDate(d);

class CoachDataFailure implements Exception {
  const CoachDataFailure(this.status, this.reason);
  final String status, reason;
}

typedef _Row = Map<String, Object?>;
const _size = 8;
_Row _page(
  Iterable<_Row> items,
  int number,
  String source, {
  String? warning,
  int? serverTotal,
  bool alreadyPaged = false,
}) {
  final rows = items.toList();
  final total = serverTotal ?? rows.length;
  final offset = (number - 1) * _size;
  final selected = (alreadyPaged ? rows : rows.skip(offset))
      .take(_size)
      .toList();
  return {
    'ok': true,
    'status': warning != null
        ? 'partial'
        : selected.isEmpty
        ? 'empty'
        : 'ok',
    'source': source,
    'items': selected,
    'total': total,
    'page': number,
    if (selected.isNotEmpty && offset + selected.length < total)
      'next_page': number + 1,
    'note': ?warning,
  };
}

/// Uses the same typed APIs and stores as the user-facing pages. No model-supplied
/// account, filesystem path, URL, or arbitrary service method is accepted.
class CoachDataSource {
  CoachDataSource({this.api, this.videos, this.dictLoader, this.journal});
  final TrainingJournal? journal;
  final DictLoader? dictLoader;
  final LiNaApiClient? api;
  final TrainingVideoStore? videos;
  LiNaApiClient get _client => api ?? LiNaApiClient.instance;

  Future<void> record(
    DateTime date,
    double kg,
    double? fat,
    void Function() guard,
  ) async {
    final api = BodyMetricsApi(_client);
    // The endpoint upserts a whole day (null can clear fat). Preserve the same
    // day's value, never copy yesterday's measurement onto a new day.
    if (fat == null) {
      final rows = await api.listMine();
      fat = rows
          .where(
            (r) =>
                r.recordDate != null &&
                dayKey(r.recordDate!.toLocal()) == dayKey(date),
          )
          .firstOrNull
          ?.bodyFatPct;
    }
    guard();
    await api.saveMine(weightKg: kg, bodyFatPct: fat, recordDate: date);
  }

  Future<Map<String, Object?>> read(
    String topic,
    String owner,
    int page,
    DateTime from,
    DateTime to,
    String? exercise,
    void Function() guard, {
    String? reportId,
  }) async {
    _Row result(Iterable<_Row> rows, String source) =>
        _page(rows, page, source);
    switch (topic) {
      case 'profile':
        final raw = (await UserApi(_client).getUserProfile())['data'];
        if (raw is! Map ||
            (raw['userId'] != null && '${raw['userId']}' != owner)) {
          throw StateError('invalid profile');
        }
        final data = <String, Object?>{
          for (final key in [
            'nickName',
            'sex',
            'birthday',
            'heightCm',
            'weightKg',
          ])
            if (raw[key] is num ||
                (raw[key] is String && (raw[key] as String).trim().isNotEmpty))
              key: raw[key],
        };
        return result([if (data.isNotEmpty) data], 'account_profile');
      case 'training_profile':
        final p = await TrainingProfileStore.loadRecorded();
        if (p != null && p.userId.isNotEmpty && p.userId != owner) {
          throw StateError('wrong profile');
        }
        PeriodStatusSummary? period;
        if (p != null && p.gender != 'male' && p.periodTrackingEnabled) {
          period = await PeriodRecordStore().readStatus(owner);
        }
        return result([
          if (p != null)
            {
              ...(p.toJson()..remove('user_id')),
              if (period != null) 'period_status': period.promptSummary,
            },
        ], 'training_profile');
      case 'preferences':
        final p = await UserPreferencesApi(_client).getMine();
        final data = <String, Object?>{
          'nickname': ?p.nickName,
          'goal': ?p.goalType,
          'experience': ?p.trainingExperience,
          'weekly_goal': ?p.goalWeekly,
          'goal_note': ?p.goalNote,
          if (p.trainEquipment.isNotEmpty) 'equipment': p.trainEquipment,
        };
        return result([if (data.isNotEmpty) data], 'preferences');
      case 'questionnaires':
        final rows = await QuestionnaireApi(_client).listMine();
        final selected = <_Row>[
          for (final q in rows.skip((page - 1) * _size).take(_size))
            {
              'updated': ?(q.updateTime ?? q.createTime)?.toIso8601String(),
              'goal': ?q.goalCode,
              'parts': q.trainPartCodes,
              'self_reported_kg': ?q.currentWeightKg,
              'target_kg': ?q.targetWeightKg,
              'body_type': ?q.bodyTypeCode,
              'target_body_type': ?q.targetBodyTypeCode,
              'status': q.statusCodes,
              'condition': ?q.conditionCode,
              'course_level': ?q.courseLevelCode,
              'injuries': q.injuryCodes,
              'activity': ?q.activityCode,
              'schedule_weekdays': q.scheduleWeekdays,
              'preferred_time': ?q.preferredTime,
              'minutes': ?q.durationeachworkout,
            },
        ];
        guard();
        return _describeQuestionnaires(selected, page, rows.length);
      case 'body_metrics':
        final rows = await BodyMetricsApi(_client).listMine();
        rows.sort(
          (a, b) => (b.recordDate?.millisecondsSinceEpoch ?? 0).compareTo(
            a.recordDate?.millisecondsSinceEpoch ?? 0,
          ),
        );
        return result([
          for (final r in rows)
            {
              if (r.recordDate != null) 'date': dayKey(r.recordDate!.toLocal()),
              'weight_kg': ?r.weightKg,
              'body_fat_pct': ?r.bodyFatPct,
            },
        ], 'body_metrics');
      case 'today_actions':
        var primaryFailed = false;
        try {
          final p = await PlanV1Api(_client).getTodayPlan();
          if (p.actions.isNotEmpty) {
            return result([
              for (final a in p.actions)
                {'plan': ?p.name, ...(a.toJson()..remove('demo_video'))},
            ], 'today_plan');
          }
        } catch (_) {
          primaryFailed = true; // Same fallback as Home: scheduled templates.
        }
        guard();
        final fallback = await _calendar(page, from, from, true, guard);
        if (primaryFailed && fallback['total'] == 0) {
          return {
            ...fallback,
            'status': 'partial',
            'note': '日历没有排期，但今日计划接口暂不可用，不能断定今天没有计划',
          };
        }
        return fallback;
      case 'schedule':
      case 'planned_actions':
        return _calendar(page, from, to, topic == 'planned_actions', guard);
      case 'live_session':
        final progress = SessionSync.currentProgress(owner);
        return result([?progress], 'active_training_on_this_device');
      case 'reports':
        var local = <TrainingReport>[];
        String? warning;
        bool cloud = true;
        try {
          local = await deviceReports(owner, journal: journal);
        } catch (_) {
          warning = '本机记录暂时读不到，只有云端来源。';
        }
        guard();
        if (reportId != null) {
          final cached = local
              .where(
                (r) =>
                    r.fromJournal &&
                    (r.clientId == reportId || r.id == reportId),
              )
              .firstOrNull;
          if (cached != null) {
            return _page(
              [_reportRow(cached, detail: true)],
              1,
              'device_record_detail',
              warning: cached.verified ? null : '本场已存本机，尚未完成云端核对。',
            );
          }
        }
        var reports = local;
        try {
          reports = mergeTrainingReports(
            local,
            await ReportV1Api(_client).list(),
          );
        } catch (_) {
          if (local.isEmpty) rethrow;
          cloud = false;
          warning = '只有本机记录，不能推断其他设备上的训练。';
        }
        guard();
        if (reportId != null) {
          final summary = reports
              .where((r) => r.id == reportId || r.clientId == reportId)
              .firstOrNull;
          if (summary == null) {
            if (warning != null) throw StateError('incomplete list');
            return result([], 'reports');
          }
          guard();
          var report = summary;
          if (summary.setFacts.isEmpty && cloud) {
            try {
              final detail = await ReportV1Api(_client).detail(summary.id);
              if (detail.id != summary.id) {
                throw StateError('report mismatch');
              }
              report = detail;
            } catch (_) {
              warning = '报告明细暂时读不到，只有摘要';
            }
          }
          return _page(
            [_reportRow(report, detail: true)],
            1,
            'report_detail',
            warning: warning,
          );
        }
        DateTime? when(TrainingReport r) =>
            DateTime.tryParse(r.date.replaceAll('/', '-'));
        final ordered =
            reports
                .where(
                  (r) =>
                      exercise == null ||
                      r.actions.any(
                        (a) => a.code == exercise || a.name == exercise,
                      ),
                )
                .toList()
              ..sort(
                (a, b) => (when(b)?.millisecondsSinceEpoch ?? 0).compareTo(
                  when(a)?.millisecondsSinceEpoch ?? 0,
                ),
              );
        return _page(
          [for (final r in ordered) _reportRow(r)],
          page,
          cloud
              ? (warning == null
                    ? 'reports_remote_and_device'
                    : 'cloud_reports')
              : 'device_reports',
          warning: warning,
        );
      case 'set_history':
      case 'monthly_history':
      case 'memories':
      case 'summaries':
        return _memory(topic, owner, page, exercise, guard);
      case 'settings':
        final s = await MemoryProvider.loadSettings();
        guard();
        final r = await ReminderSettingsStore.forUser(owner).load();
        return result([
          {
            ...s.toJson(),
            'quiet_start_minutes': ?r.quietStartMinutes,
            'quiet_end_minutes': ?r.quietEndMinutes,
          },
        ], 'app_settings');
      case 'call_notices':
        final rows = await ChatInbox(
          store: PrefsKeyValueStore(),
          userId: owner,
        ).all();
        return result([
          for (final n in rows.reversed)
            {
              'type': n.kind,
              'date': n.at.toIso8601String(),
              'text': n.text,
              'details': n.lines,
              'read': n.read,
            },
        ], 'device_call_notices');
      case 'video_plans':
        final clips = await (videos ?? TrainingVideoStore()).loadClips();
        final plans = TrainingVideoPlan.group(
          clips.where((c) => c.ownerId == owner),
        );
        return result([
          for (final p in plans)
            {
              'plan': p.title,
              'date': p.date.toIso8601String(),
              'actions': p.actions,
              'clips': p.clips.length,
              'uploaded_clips': p.clips.where((c) => c.uploaded).length,
            },
        ], 'device_video_plans');
      case 'cloud_videos':
        final videos = await VideoV1Api(_client).list();
        return result([
          for (final v in videos)
            {
              'archived': true,
              for (final k in const [
                'createTime',
                'create_time',
                'uploadTime',
                'upload_time',
                'createdAt',
              ])
                if (v[k] is String && DateTime.tryParse(v[k]) != null)
                  'date': v[k],
            },
        ], 'cloud_video_metadata');
      case 'feedback':
        final data = await UserFeedbackApi(
          _client,
        ).listMine(pageNum: page, pageSize: _size);
        return _page(
          [
            for (final f in data.rows)
              {
                'type': f.feedbackType,
                'status': f.status,
                'created': ?f.createdAt?.toIso8601String(),
                'replied': ?f.repliedAt?.toIso8601String(),
              },
          ],
          page,
          'feedback_status',
          serverTotal: data.total,
          alreadyPaged: true,
        );
      default:
        throw StateError('unknown topic');
    }
  }

  // Use exactly the same labels as the questionnaire page. Do not send an
  // opaque injury code as if we knew the user's condition.
  Future<_Row> _describeQuestionnaires(
    List<_Row> rows,
    int page,
    int total,
  ) async {
    const dicts = {
      'goal': 'training_goal',
      'parts': 'muscle_group_classification',
      'body_type': 'current_body_type',
      'target_body_type': 'target_body_type',
      'course_level': 'course_level',
      'activity': 'exercise_frequency',
      'status': 'current_state',
      'condition': 'health_status',
      'injuries': 'injury_history',
    };
    var incomplete = false;
    await Future.wait(
      dicts.entries.map((entry) async {
        final key = entry.key;
        if (!rows.any(
          (r) =>
              r[key] is String ||
              (r[key] is List && (r[key] as List).isNotEmpty),
        )) {
          return;
        }
        final values = <String, String>{};
        try {
          for (final item in await (dictLoader ?? DictService.instance.load)(
            entry.value,
          )) {
            values[item.value] = item.label;
            values[item.label] = item.label;
          }
        } catch (_) {
          /* Already readable labels remain usable offline. */
        }
        String? label(String value) {
          if (values[value] != null) return values[value];
          if (RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(value)) {
            incomplete = true;
            return null;
          }
          return value;
        }

        for (final row in rows) {
          final field = row[key];
          if (field is String) {
            final text = label(field);
            if (text == null) {
              row.remove(key);
            } else {
              row[key] = text;
            }
          }
          if (field is List<String>) {
            row[key] = field.map(label).nonNulls.toList();
          }
        }
      }),
    );
    return _page(
      rows,
      page,
      'questionnaires',
      serverTotal: total,
      alreadyPaged: true,
      warning: incomplete ? '部分选项的名称未能核实，不推测其含义' : null,
    );
  }

  static _Row _reportRow(TrainingReport r, {bool detail = false}) => {
    if (r.setFacts.isNotEmpty) ...{
      'source': !r.fromJournal
          ? 'server_report'
          : r.verified
          ? 'server_verified'
          : 'device_pending',
      'client_session_id': r.clientId,
      'end_reason': r.endReason,
      'assessment_note': '纠错命中次数不是质量评分；未观测不等于零错误，异议不是确认。',
      if (detail)
        'set_facts': [
          for (final f in r.setFacts)
            {
              for (final k in [
                'set',
                'attempt',
                'action_index',
                'action_code',
                'action_name',
                'reps',
                'target_reps',
                'weight_kg',
                'errors',
                'disputed',
                'coverage',
                'evaluated_reps',
                'stopped_early',
                'forced_pause',
              ])
                if (f.containsKey(k)) k: f[k],
            },
        ],
    },
    'report_id': r.id,
    'date': r.date,
    'sets': r.totalSets,
    'reps': r.totalReps,
    'errors': r.errorCount,
    'actions': [for (final a in r.actions) a.toJson()],
  };

  Future<_Row> _calendar(
    int page,
    DateTime from,
    DateTime to,
    bool details,
    void Function() guard,
  ) async {
    final schedules = await ScheduleApi(
      _client,
    ).listMine(beginDate: from, endDate: to);
    final selected = schedules.skip((page - 1) * _size).take(_size);
    var incomplete = false;
    final api = PlanTemplateApi(_client);
    final cache = <int, Future<List<_Row>>>{};
    final rows = await Future.wait(
      selected.map((s) async {
        final row = <String, Object?>{
          'date_time': s.scheduledDate.toIso8601String(),
          'name': ?s.planName,
          'minutes': ?s.estMinutes,
          'status': s.status,
        };
        if (details) {
          guard();
          try {
            final id = s.planTemplateId;
            if (id == null) throw StateError('missing template');
            row['actions'] = await cache.putIfAbsent(
              id,
              () async => [
                for (final a in (await api.getTemplate(id)).items)
                  {
                    'name': a.displayName,
                    'code': ?a.exerciseCode,
                    'sets': ?a.targetSets,
                    'reps': ?a.targetReps,
                    'seconds': ?a.targetSeconds,
                  },
              ],
            );
          } catch (_) {
            incomplete = true;
          }
        }
        return row;
      }),
    );
    return _page(
      rows,
      page,
      details ? 'schedule_templates' : 'schedule',
      warning: incomplete ? '部分计划只有排期，动作明细暂时不可用' : null,
      serverTotal: schedules.length,
      alreadyPaged: true,
    );
  }

  Future<_Row> _memory(
    String topic,
    String owner,
    int page,
    String? exercise,
    void Function() guard,
  ) async {
    const disabled = CoachDataFailure('disabled', '记忆未开启，不使用历史记忆');
    if (!(await MemoryProvider.loadSettings()).memoryEnabled) throw disabled;
    guard();
    final mem = MemoryProvider.forUser(owner);
    if (!await mem.isEnabled()) throw disabled;
    final m = await mem.raw();
    if (!m.enabled || !MemoryProvider.memoryEnabled) throw disabled;
    bool matches(String code, String name) =>
        exercise == null ||
        code.toLowerCase() == exercise ||
        name.toLowerCase().contains(exercise);
    final Iterable<_Row> rows = switch (topic) {
      'set_history' =>
        m.history.reversed
            .where((h) => matches(h.exerciseCode, h.exerciseName))
            .map((h) => h.toJson()),
      'monthly_history' =>
        m.monthly.reversed
            .where((h) => matches(h.exerciseCode, h.exerciseName))
            .map((h) => h.toJson()),
      'summaries' => m.summaries.reversed.map((s) => s.toJson()),
      _ => [
        for (final n in m.preferences) {'kind': 'preference', ...n.toJson()},
        for (final n in m.bodyStatus)
          {'kind': 'historical_body_status', ...n.toJson()},
      ]..sort((a, b) => '${b['at']}'.compareTo('${a['at']}')),
    };
    return _page(rows, page, 'coach_memory');
  }
}
