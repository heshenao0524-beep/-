import '../app/app_session.dart';
import '../voice/live/live_bridge.dart';
import 'user_data_source.dart';

const schedulePlanTopics = ['today_actions', 'schedule', 'planned_actions'];

const trainingRecordTopics = [
  'live_session',
  'reports',
  'set_history',
  'monthly_history',
  'video_plans',
  'cloud_videos',
];

const userProfileTopics = [
  'profile',
  'training_profile',
  'preferences',
  'questionnaires',
  'body_metrics',
];

const memoriesAndSettingsTopics = [
  'memories',
  'summaries',
  'settings',
  'call_notices',
  'feedback',
];

const _queryToolTopics = <String, List<String>>{
  'query_schedule_plan': schedulePlanTopics,
  'query_training_records': trainingRecordTopics,
  'query_user_profile': userProfileTopics,
  'query_memories_and_settings': memoriesAndSettingsTopics,
};

// Shared across Live calls, live coaching, and text / push-to-talk chat.
const coachDataTools = <ToolDef>[
  ToolDef(
    name: 'query_schedule_plan',
    description:
        '按需查当前用户的训练排期与计划动作。today_actions 查今日动作、组数次数与建议重量；schedule 查日历排期（日期、时间、是否完成）；planned_actions 按日期范围展开排期里的动作。partial 仅代表部分来源，不把 unavailable 当没有数据。不念原始字段。',
    parameters: {
      'type': 'object',
      'additionalProperties': false,
      'properties': {
        'topic': {'type': 'string', 'enum': schedulePlanTopics},
        'from': {
          'type': 'string',
          'description': '仅 schedule/planned_actions，起始日期 YYYY-MM-DD。',
        },
        'to': {
          'type': 'string',
          'description':
              '仅 schedule/planned_actions，结束日期 YYYY-MM-DD。不指定日期默认今天起七天。',
        },
        'page': {
          'type': 'integer',
          'minimum': 1,
          'description': '从 1 开始；有 next_page 才继续翻页。',
        },
      },
      'required': ['topic'],
    },
  ),
  ToolDef(
    name: 'query_training_records',
    description:
        '按需查当前用户的训练实绩、动作历史与录像元数据。live_session 是此刻的训练进度、算法观察问题及用户异议（暂停识别或无观察不代表动作完美）；刚才、上次或某一场训练实绩用 reports 按训练时间查，传该条 report_id 取逐组实绩和异议，不能用长期摘要代替，区分本机待同步和云端核对；set_history 含逐组负重、纠错和用户异议，monthly_history 是已压缩的月统计；video_plans 是按计划保存的本机录像，cloud_videos 是云端录像元数据。不念原始字段。',
    parameters: {
      'type': 'object',
      'additionalProperties': false,
      'properties': {
        'topic': {'type': 'string', 'enum': trainingRecordTopics},
        'report_id': {
          'type': 'string',
          'description': '仅 reports；用列表返回的 report_id 查单条报告明细。',
        },
        'exercise': {
          'type': 'string',
          'description': '仅 reports/set_history/monthly_history，可按动作名或代码筛选。',
        },
        'page': {
          'type': 'integer',
          'minimum': 1,
          'description': '从 1 开始；有 next_page 才继续翻页。',
        },
      },
      'required': ['topic'],
    },
  ),
  ToolDef(
    name: 'query_user_profile',
    description:
        '按需查当前用户的个人资料、问卷与实测身体数据。profile 是账号基本资料；training_profile 是训练档案；preferences 和 questionnaires 是训练偏好及历次问卷（含目标体重）；body_metrics 是身体数据页按日期实测的体重与体脂。区分实测体重、目标体重与器械负重。不念原始字段。',
    parameters: {
      'type': 'object',
      'additionalProperties': false,
      'properties': {
        'topic': {'type': 'string', 'enum': userProfileTopics},
        'page': {
          'type': 'integer',
          'minimum': 1,
          'description': '从 1 开始；有 next_page 才继续翻页。',
        },
      },
      'required': ['topic'],
    },
  ),
  ToolDef(
    name: 'query_memories_and_settings',
    description:
        '按需查当前用户的记忆条目、会话摘要、设置与通知反馈。memories 是带日期的历史偏好与身体近况；summaries 是近期交流与训练摘要；settings 是长期记忆、录像与提醒设置；call_notices 是未接提醒和电话改期通知；feedback 是用户反馈处理状态。不念原始字段。',
    parameters: {
      'type': 'object',
      'additionalProperties': false,
      'properties': {
        'topic': {'type': 'string', 'enum': memoriesAndSettingsTopics},
        'page': {
          'type': 'integer',
          'minimum': 1,
          'description': '从 1 开始；有 next_page 才继续翻页。',
        },
      },
      'required': ['topic'],
    },
  ),
  ToolDef(
    name: 'record_body_metrics',
    description:
        '用户明确要把实测的个人体重记入身体数据页时调用；不是器械负重、目标体重或猜测。单位不清先问。未提供体脂就不改变已有体脂。等成功回执再说已记；不猜日期。',
    parameters: {
      'type': 'object',
      'additionalProperties': false,
      'properties': {
        'weight_kg': {'type': 'number', 'exclusiveMinimum': 0, 'maximum': 300},
        'body_fat_pct': {'type': 'number', 'minimum': 0, 'maximum': 100},
        'date': {
          'type': 'string',
          'description': '测量日期 YYYY-MM-DD，默认今天，不可晚于今天。',
        },
      },
      'required': ['weight_kg'],
    },
  ),
];

typedef DataResult = Map<String, Object?>;

class CoachDataTools {
  CoachDataTools({
    String Function()? currentOwner,
    CoachDataSource? source,
    DateTime Function()? clock,
  }) : _currentOwner = currentOwner ?? signedInOwner,
       owner = (currentOwner ?? signedInOwner)(),
       _source = source ?? CoachDataSource(),
       _clock = clock ?? DateTime.now;

  static String signedInOwner() {
    final s = AppSession.current;
    return s != null && s.isLoggedIn ? s.id : '';
  }

  static bool handles(String name) =>
      name == 'record_body_metrics' || _queryToolTopics.containsKey(name);

  final String owner;
  final String Function() _currentOwner;
  final CoachDataSource _source;
  final DateTime Function() _clock;
  bool get sameOwner => _currentOwner() == owner;

  void _guard() {
    if (owner.isEmpty || !sameOwner) {
      throw const CoachDataFailure('unauthenticated', '需要当前用户重新进入会话');
    }
  }

  static const _invalid = CoachDataFailure('invalid', '参数或日期不正确，请确认后再试');

  static DateTime? _date(Object? v) {
    if (v == null) return null;
    if (v is String && RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(v)) {
      final d = DateTime.tryParse(v);
      if (d != null && dayKey(d) == v) return d;
    }
    throw _invalid;
  }

  Future<DataResult> handle(
    String name,
    DataResult args, {
    bool Function()? active,
  }) async {
    void guard() {
      _guard();
      if (active != null && !active()) {
        throw const CoachDataFailure('inactive', '这次会话已结束');
      }
    }

    try {
      guard();
      final now = _clock().toLocal();
      final today = DateTime(now.year, now.month, now.day);
      DataResult result;
      if (name == 'record_body_metrics') {
        if (args.keys.any(
          (k) => !{'weight_kg', 'body_fat_pct', 'date'}.contains(k),
        )) {
          throw _invalid;
        }
        final w = args['weight_kg'], f = args['body_fat_pct'];
        final date = _date(args['date']) ?? today;
        if (w is! num ||
            !w.isFinite ||
            w <= 0 ||
            w > 300 ||
            (f != null && (f is! num || !f.isFinite || f < 0 || f > 100)) ||
            date.isAfter(today)) {
          throw _invalid;
        }
        await _source.record(
          date,
          w.toDouble(),
          (f as num?)?.toDouble(),
          guard,
        );
        result = {
          'ok': true,
          'status': 'saved',
          'date': dayKey(date),
          'weight_kg': w,
          'body_fat_pct': ?f,
        };
      } else if (_queryToolTopics[name] case final allowedTopics?) {
        final allowedKeys = switch (name) {
          'query_schedule_plan' => const {'topic', 'from', 'to', 'page'},
          'query_training_records' => const {
            'topic',
            'report_id',
            'exercise',
            'page',
          },
          _ => const {'topic', 'page'},
        };
        if (args.keys.any((k) => !allowedKeys.contains(k))) {
          throw _invalid;
        }
        final topic = args['topic'];
        final page = args['page'] ?? 1;
        if (topic is! String ||
            !allowedTopics.contains(topic) ||
            page is! int ||
            page < 1 ||
            page > 100000) {
          throw _invalid;
        }
        final reportId = args['report_id'];
        if (reportId != null &&
            (topic != 'reports' ||
                reportId is! String ||
                !RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(reportId) ||
                page != 1)) {
          throw _invalid;
        }
        final calendar = topic == 'schedule' || topic == 'planned_actions';
        if (!calendar && (args.containsKey('from') || args.containsKey('to'))) {
          throw _invalid;
        }
        final exercise = args['exercise'];
        if (exercise != null &&
            (exercise is! String ||
                exercise.length > 80 ||
                !{'set_history', 'monthly_history', 'reports'}.contains(
                  topic,
                ))) {
          throw _invalid;
        }
        final from =
            _date(args['from']) ??
            (args['to'] == null ? today : _date(args['to'])!);
        final to =
            _date(args['to']) ??
            (args['from'] == null
                ? DateTime(today.year, today.month, today.day + 6)
                : from);
        if (to.isBefore(from) || to.difference(from).inDays > 366) {
          throw _invalid;
        }
        final data = await _source.read(
          topic,
          owner,
          page,
          from,
          to,
          (exercise as String?)?.trim().toLowerCase(),
          guard,
          reportId: reportId as String?,
        );
        result = {'topic': topic, 'as_of': now.toIso8601String(), ...data};
      } else {
        throw _invalid;
      }
      guard();
      return result;
    } on CoachDataFailure catch (e) {
      return {'ok': false, 'status': e.status, 'reason': e.reason};
    } catch (_) {
      return {
        'ok': false,
        'status': 'unavailable',
        'reason': '暂时无法确认结果，不要当作没有记录，也不要声称已保存',
      };
    }
  }
}
