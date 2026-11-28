import '../memory/memory_service.dart';
import '../memory/profile_loader.dart';
import '../utils/lina_log.dart';
import 'coach_prompts.dart';
import 'coach_runtime.dart';

/// 时段，用来问好。按现在的时间，不是训练时间。训练、电话说的是同一个 Lina，
/// 同一时刻问好的说法也要一样，所以只留这一份。
String partOfDayOf(DateTime t) {
  final h = t.hour;
  if (h < 5) return '凌晨';
  if (h < 9) return '早上';
  if (h < 12) return '上午';
  if (h < 14) return '中午';
  if (h < 18) return '下午';
  return '晚上';
}

/// 训练入口读档案和记忆、合成教练上下文的唯一实现。
///
/// 首页的实时指导、单动作入口都经过训练页；训练页里的识别页单独使用时也走这里，
/// 所以任何训练入口里的 Lina 都认识他、记得他。档案读一次就缓存，记忆每次重读
/// （训练中保存的偏好要能带进重连提示词）。读不到就退回空，训练照常。
class CoachContextLoader {
  CoachContextLoader({
    required this.memory,
    this.profileLoader,
    this.fallbackNickname,
  });

  final MemoryService memory;
  final ProfileLoader? profileLoader;
  final String? fallbackNickname;

  UserProfile? _profile;

  Future<CoachContext> load({
    required String exerciseName,
    String? exerciseCode,
    required String todayPlan,
    required bool firstExerciseOfDay,
    required int targetReps,
    required int totalSets,
    DateTime? now,
  }) async {
    if (_profile == null) {
      try {
        _profile = await (profileLoader ?? ProfileLoader()).load(
          fallbackNickname: fallbackNickname,
        );
      } catch (_) {
        _profile = UserProfile(nickname: fallbackNickname);
      }
    }
    MemorySnapshot snap;
    try {
      snap = await memory.snapshot(exerciseCode: exerciseCode);
    } catch (_) {
      snap = const MemorySnapshot(firstTimeUser: false);
    }
    linaLog(
      'session',
      '记忆：${snap.enabled ? '开' : '关'}，偏好 ${snap.preferences.length} 条，'
          '身体 ${snap.bodyStatus.length} 条，摘要 ${snap.recentSummaries.length} 条，'
          '成长档案 ${snap.growth.length} 个动作，'
          '这个动作${snap.thisExerciseGrowth == null ? '没练过' : '：${snap.thisExerciseGrowth}'}',
    );
    return CoachContext.build(
      profile: _profile!,
      memory: snap,
      exerciseName: exerciseName,
      todayPlan: todayPlan,
      firstExerciseOfDay: firstExerciseOfDay,
      targetReps: targetReps,
      totalSets: totalSets,
      partOfDay: partOfDayOf(now ?? DateTime.now()),
    );
  }
}

/// 把档案和记忆合成教练会话需要的两样东西：提示词输入和开场事实。
///
/// 没有的信息保持为空，教练不会被告知，也就不会编造。
class CoachContext {
  const CoachContext({
    required this.prompt,
    required this.facts,
    this.exerciseGrowth,
  });

  final TrainingPromptInput prompt;
  final OpeningFacts facts;

  /// 当前动作的成长档案，组中和组间的观察里用。
  final String? exerciseGrowth;

  static CoachContext build({
    required UserProfile profile,
    required MemorySnapshot memory,
    required String exerciseName,
    required String todayPlan,
    required bool firstExerciseOfDay,
    required int targetReps,
    required int totalSets,
    required String partOfDay,
    String? todayBodyPart,
  }) {
    return CoachContext(
      exerciseGrowth: memory.thisExerciseGrowth,
      prompt: TrainingPromptInput(
        nickname: profile.nickname ?? '',
        goal: profile.goal ?? '未知',
        level: profile.level ?? '未知',
        injuries: profile.injuries,
        bodyStatus: memory.bodyStatus,
        preferences: memory.preferences,
        recentSummaries: memory.recentSummaries,
        todayPlan: todayPlan,
        firstTime: memory.firstTimeUser,
        exerciseName: exerciseName,
        growth: memory.growth,
      ),
      facts: OpeningFacts(
        exerciseName: exerciseName,
        firstExerciseOfDay: firstExerciseOfDay,
        targetReps: targetReps,
        totalSets: totalSets,
        nickname: profile.nickname,
        partOfDay: partOfDay,
        todayBodyPart: todayBodyPart,
        lastTimeNote: memory.lastTimeNote,
        bodyStatusNote: memory.bodyStatusNote,
        firstTimeUser: memory.firstTimeUser,
      ),
    );
  }
}
