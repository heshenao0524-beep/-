import '../api/business/exercise_api.dart';
import '../fitness/fitness_action.dart';
import '../models/exercise.dart';
import '../models/plan_template.dart';
import 'session_plan.dart';
import 'coach_identity.dart';

/// 能进入 AI 实时指导的一个动作：计划数据 + 动作库实体。
class SessionEntry {
  const SessionEntry({required this.planned, required this.exercise});

  final PlannedExercise planned;
  final Exercise exercise;
}

/// 一次加载的结果：能做的动作，和被跳过的动作（连同原因，页面要告诉用户）。
class SessionLoadResult {
  const SessionLoadResult({this.entries = const [], this.skipped = const []});

  final List<SessionEntry> entries;
  final List<SkippedExercise> skipped;

  bool get isEmpty => entries.isEmpty;
}

class SkippedExercise {
  const SkippedExercise(this.name, this.reason);
  final String name;
  final String reason;
}

typedef ActionIdResolver = Future<String?> Function(String code);

/// 把今日计划里的动作，补齐成流程页需要的完整数据。
///
/// 规则：
/// - 只带 AI 指导的动作（recordMode == ai_coaching 或动作库标记支持）。
/// - 动作库查不到、没有评价配置的动作跳过，并说明原因，不静默丢掉。
/// - 要领接口失败不影响这个动作，只是没有要领。
/// - 组数、次数缺失时用默认值。计时型动作（按秒）目前不支持，跳过。
class SessionLoader {
  SessionLoader({ExerciseApi? api, ActionIdResolver? resolveAction})
    : _api = api ?? ExerciseApi.instance,
      _resolve = resolveAction ?? FitnessAction.idForExerciseCode;

  final ExerciseApi _api;
  final ActionIdResolver _resolve;

  Future<SessionLoadResult> load(List<PlanTemplateItem> items) async {
    // 并发取，结果仍按计划顺序。
    final results = await Future.wait([for (final i in items) _one(i)]);
    final entries = <SessionEntry>[];
    final skipped = <SkippedExercise>[];
    for (final r in results) {
      if (r.entry != null) entries.add(r.entry!);
      if (r.skipped != null) skipped.add(r.skipped!);
    }
    return SessionLoadResult(entries: entries, skipped: skipped);
  }

  Future<({SessionEntry? entry, SkippedExercise? skipped})> _one(
    PlanTemplateItem item,
  ) async {
    final name = item.displayName;
    if (!item.isAiCoaching) {
      return (entry: null, skipped: null); // 不是 AI 动作：不算被跳过，本来就不在范围
    }
    // targetType 缺失但只有秒数（没有次数）：和 targetLabel 一样按计时处理。
    final isDuration =
        item.targetType == 'duration' ||
        (item.targetType == null &&
            item.targetSeconds != null &&
            item.targetReps == null);
    if (isDuration) {
      return (
        entry: null,
        skipped: SkippedExercise(name, '计时类动作 $coachDisplayName 暂时还不能实时指导'),
      );
    }
    Exercise? exercise;
    try {
      exercise = await _api.getLibraryExercise(
        id: item.exerciseId,
        code: item.exerciseCode,
      );
    } catch (_) {
      return (entry: null, skipped: SkippedExercise(name, '动作资料加载失败'));
    }
    if (exercise == null) {
      return (entry: null, skipped: SkippedExercise(name, '动作资料不存在'));
    }
    String? actionId;
    try {
      actionId = await _resolve(exercise.code);
    } catch (_) {
      actionId = null;
    }
    if (actionId == null) {
      return (entry: null, skipped: SkippedExercise(name, '暂不支持此动作的评价'));
    }

    var points = const <({String title, String detail})>[];
    final id = exercise.id;
    if (id != null) {
      try {
        final p = await _api.getExercisePoints(id);
        points = [
          for (final k in p.keyPoints.take(3))
            (title: k.title, detail: k.content),
        ];
      } catch (_) {
        // 没有要领也能训练。
      }
    }

    return (
      entry: SessionEntry(
        planned: PlannedExercise(
          name: exercise.name.isNotEmpty ? exercise.name : name,
          code: exercise.code,
          sets: item.targetSets ?? 3,
          reps: item.targetReps ?? 12,
          keyPoints: points,
        ),
        exercise: exercise,
      ),
      skipped: null,
    );
  }
}
