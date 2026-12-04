import '../memory/memory_service.dart';
import '../memory/profile_loader.dart';
import '../utils/lina_log.dart';
import 'coach_prompts.dart';
import 'coach_runtime.dart';
import 'period_record_store.dart';
import 'today_call_state_store.dart';

/// 时段，用来问好。按现在的时间，不是训练时间。训练、电话说的是同一个 Lumi，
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
/// 所以任何训练入口里的 Lumi 都认识他、记得他。档案读一次就缓存，记忆每次重读
/// （训练中保存的偏好要能带进重连提示词）。读不到就退回空，训练照常。
class CoachContextLoader {
  CoachContextLoader({
    required this.memory,
    this.profileLoader,
    this.todayStateStore,
    this.periodStore,
    this.fallbackNickname,
  });

  final MemoryService memory;
  final ProfileLoader? profileLoader;
  final TodayCallStateStore? todayStateStore;
  final PeriodRecordStore? periodStore;
  final String? fallbackNickname;

  UserProfile? _profile;

  Future<CoachContext> load({
    required String exerciseName,
    String? exerciseCode,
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
    final currentNow = now ?? DateTime.now();
    String? todayState;
    try {
      final store = TodayCallStateStore.forMemory(
        memory,
        override: todayStateStore,
      );
      todayState = await store.read(memory.userId, now: currentNow);
    } catch (_) {
      todayState = null;
    }
    String? periodStatus;
    final profile = _profile!;
    if (profile.gender != '男' && profile.periodTrackingEnabled != false) {
      try {
        final store = PeriodRecordStore.forMemory(
          memory,
          override: periodStore,
        );
        final summary = await store.readStatus(memory.userId, now: currentNow);
        periodStatus = summary?.promptSummary;
      } catch (_) {
        periodStatus = null;
      }
    }
    linaLog(
      'session',
      '记忆：${snap.enabled ? '开' : '关'}，偏好 ${snap.preferences.length} 条，'
          '身体 ${snap.bodyStatus.length} 条，摘要 ${snap.recentSummaries.length} 条，'
          '成长档案 ${snap.growth.length} 个动作，'
          '这个动作${snap.thisExerciseGrowth == null ? '没练过' : '：${snap.thisExerciseGrowth}'}',
    );
    return CoachContext.build(
      profile: profile,
      memory: snap,
      exerciseName: exerciseName,
      firstExerciseOfDay: firstExerciseOfDay,
      targetReps: targetReps,
      totalSets: totalSets,
      partOfDay: partOfDayOf(currentNow),
      userReportedState: todayState,
      periodStatus: periodStatus,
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
    required bool firstExerciseOfDay,
    required int targetReps,
    required int totalSets,
    required String partOfDay,
    String? todayBodyPart,
    String? userReportedState,
    String? periodStatus,
  }) {
    // 静态提示词只填场次/动作级背景事实；组次、逐次计次、连续对错等瞬态进度
    // 全部经 Live 动态观察与静默背景实时同步，不在静态模板里维护。
    final resolvedPeriod =
        profile.gender == '男' || profile.periodTrackingEnabled == false
        ? '无'
        : (periodStatus ?? '无');
    return CoachContext(
      exerciseGrowth: memory.thisExerciseGrowth,
      prompt: TrainingPromptInput(
        coachingPreferences: memory.enabled && memory.preferences.isNotEmpty
            ? memory.preferences.join('；')
            : '无',
        goal: profile.goal ?? '无',
        experienceLevel: profile.level ?? '无',
        injuryNotes: profile.injuries.isEmpty ? '无' : profile.injuries.join('、'),
        gender: profile.gender ?? '无',
        periodStatus: resolvedPeriod,
        userReportedState: userReportedState ?? '无',
        currentAction: exerciseName,
        totalSets: '$totalSets',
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
