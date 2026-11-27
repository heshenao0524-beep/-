import '../memory/memory_service.dart';
import '../memory/profile_loader.dart';
import 'coach_prompts.dart';
import 'coach_runtime.dart';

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
