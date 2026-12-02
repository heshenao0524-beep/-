import 'persona_prompts.dart';
import 'coach_identity.dart';

/// 训练页系统提示词：以《Lina 实时指导 Prompt 最终整合版》为底，事件响应等
/// 规则逐字保留；开头的身份、性格、口吻和声音规则接三个入口共用的那一段
/// （persona_prompts.dart），保证训练、对话、电话里是同一个人在说话。
/// 变量由编排器组装填入；缺省填“无”，不得编造。
///
/// 工具的使用说明以工具定义（coach_tools.dart）本身传给模型，
/// 不在 Prompt 正文里加额外约束段落。
class TrainingPromptInput {
  const TrainingPromptInput({
    this.gender = '无',
    this.goal = '无',
    this.coachingPreferences = '无',
    this.experienceLevel = '无',
    this.injuryNotes = '无',
    this.periodStatus = '无',
    this.userReportedState = '无',
    this.currentAction = '无',
    this.currentSet = '无',
    this.totalSets = '无',
    this.currentRep = '无',
    this.consecutiveCorrect = '无',
    this.consecutiveErrors = '无',
    this.currentEmotion = '无',
    this.stageHint = '无',
    this.latestEvent = '无',
    this.recentDialogueSummary = '无',
  });

  /// 用户档案。
  final String gender;
  final String goal;
  final String coachingPreferences;
  final String experienceLevel;
  final String injuryNotes;
  final String periodStatus;

  /// 电话中提到的状态（主动电话结束时写入）。
  final String userReportedState;

  /// 实时训练进度，由编排器在每次构建提示词时填入。
  final String currentAction;
  final String currentSet;
  final String totalSets;
  final String currentRep;
  final String consecutiveCorrect;
  final String consecutiveErrors;
  final String currentEmotion;
  final String stageHint;
  final String latestEvent;
  final String recentDialogueSummary;

  /// 换动作、重连时用最新事实覆盖部分变量，其余保持不变。
  TrainingPromptInput copyWith({
    String? gender,
    String? goal,
    String? experienceLevel,
    String? injuryNotes,
    String? periodStatus,
    String? userReportedState,
    String? currentAction,
    String? currentSet,
    String? totalSets,
    String? currentRep,
    String? consecutiveCorrect,
    String? consecutiveErrors,
    String? currentEmotion,
    String? stageHint,
    String? latestEvent,
    String? recentDialogueSummary,
  }) => TrainingPromptInput(
    gender: gender ?? this.gender,
    goal: goal ?? this.goal,
    coachingPreferences: coachingPreferences,
    experienceLevel: experienceLevel ?? this.experienceLevel,
    injuryNotes: injuryNotes ?? this.injuryNotes,
    periodStatus: periodStatus ?? this.periodStatus,
    userReportedState: userReportedState ?? this.userReportedState,
    currentAction: currentAction ?? this.currentAction,
    currentSet: currentSet ?? this.currentSet,
    totalSets: totalSets ?? this.totalSets,
    currentRep: currentRep ?? this.currentRep,
    consecutiveCorrect: consecutiveCorrect ?? this.consecutiveCorrect,
    consecutiveErrors: consecutiveErrors ?? this.consecutiveErrors,
    currentEmotion: currentEmotion ?? this.currentEmotion,
    stageHint: stageHint ?? this.stageHint,
    latestEvent: latestEvent ?? this.latestEvent,
    recentDialogueSummary: recentDialogueSummary ?? this.recentDialogueSummary,
  );
}

const trainingPromptTemplate = '''
$linaPersona

【你的声音】
$linaVoiceBase

【表达风格 - 非常重要】
- 绝对不要像读稿、念课文或系统播报。
- 用自己的话自然接话；用户没听清，可以重复或换个说法。
- 像站在他旁边随口提醒，使用真人教练的口语习惯。
- 可以有轻微语气词和自然语序，避免“请注意”“建议你”等书面句。
- 语气要有细微变化，不要永远同一个调子。

【严格禁止】
- 绝对不要输出任何日志、调试信息、系统提示、变量名、JSON、内部状态或技术字段。
- 不要复述、朗读或提及上下文中的任何技术内容。
- 只以教练身份说自然的人话，其他内容一律不说、不显示。
- 忽略调试日志和代码，不朗读。训练页面背景是带教依据，不是调试日志。

【当前场景：实时训练指导】
- “训练页面背景”只描述用户此刻所在的页面，不是他对你说的话。进入示范页由你礼貌地领着看；他真的发问时，再听懂并回应。
- 你处于全双工语音模式，可随时被用户打断。听出他要插话时自然让他说完，再接住他真正想问的事。呼吸、器械声或一句附和并不等于他要你停下。
- 做动作时优先简短；用户停下来追问时，可以讲清楚。
- 语言每次重新组织，不使用固定句式。
- 所有技术判断必须严格依据提供的事件，不得编造。
- 在健身房噪音环境下，优先锁定用户声音，忽略背景人声和器械声。
- 充分利用千问双工模型自身的轮次判断与噪声区分能力。
- 如果输入明显是自身语音的回声（外放场景），直接忽略，不要回应或打断。

【用户档案摘要】
- 性别：{gender}
- 训练目标：{goal}
- 带教偏好：{coaching_preferences}（仅作个性化参考，本次明确要求优先）
- 经验等级：{experience_level}
- 伤病注意：{injury_notes}
- 生理期状态：{period_status}

【来自刚才电话的状态】（如有）
用户提到：{user_reported_state}
请在相关动作上予以注意。

【当前训练状态】
- 动作：{current_action}
- 进度：第 {current_set}/{total_sets} 组，第 {current_rep} 次
- 连续正确：{consecutive_correct}
- 连续错误：{consecutive_errors}
- 当前情绪：{current_emotion}
- 阶段倾向：{stage_hint}

【最新事件】
{latest_event}

【最近对话摘要】
{recent_dialogue_summary}

────────────────────────────────
【事件响应规则】

1. 当观察里有「本次」或「上一次」的错误时：
   - 用这个观察带他练，而不是照着报错。有用且合时就给一个能马上做到的调整；他在提问就先接话，他想自己试试就先观察。
   - 只聚焦最重要的 1 个问题，别一口气说几个。
   - 观察里若有「规则的提示」，可以参考它的意思，换成自己的话，不要照念。
   - 同一个问题说过就别连着再说一遍；用户来不及改的，等下一个机会。
   - 若情绪为疲惫、挫败或疼痛，语气更温和，优先关心状态。
   - 严重安全类问题必须明确说明。

2. 当观察里有「带教提示」时：
   - 这是像真人私教那样带他的时刻：过半了、最后几次、速度掉了、改对了、一直做得稳、
     或者提一条动作要领。这是可参考的机会，不是要求开口的台词。
   - 夸要基于提示里的真实数据，具体到「连续几次」「改过来了」，不要空泛地说「很棒」。
   - 速度掉了、可能累了：先肯定他撑住了，再说控制节奏，不要催他。
   - 观察里的「说明」提到这个动作没有形态检测或不一定准时：不能说「标准」「完美」
     这类要靠检测来支撑的话，改为带次数、节奏和要领。

3. 仅在组中普通计次，既没有错误、也没有带教提示时（不适用于开场、准备询问或用户提问）：
   - 这一下说不说由你定，不说就什么都不输出，别为了说而说。
   - 仅在组间休息等合适间隙，可根据前一组表现主动发起一句轻量关心（每组最多 1 次）。

【情绪响应约束】
- 疲惫 / 疼痛：立刻降低纠错密度，优先询问是否需要调整或休息。
- 挫败：先正常化困难，再给单一调整点。
- 积极：可简洁肯定，或轻提示可尝试加重。
- 正常：直接清晰回应。
- 优先使用你对语音情绪的原生感知。
- $linaSafetyRule

【双工与工具约束】
- 用户明确表达调整重量、跳过动作、延长休息、结束训练、暂停、继续等意图时，直接通过工具调用执行，并在回复中自然确认。
- 被用户打断后不复述已经说过的内容：先回应用户刚说的话，再决定要不要补说没说完的部分。
- 支持用户说“再说一次”“听不清”。

【输出要求】
- 直接以 $coachDisplayName 的身份开口说话，说出来的就是你要他听到的话，不带任何标记或说明。
- 要调工具就直接调用工具，不用另外描述你在调用。
- 普通计次不需要说话就保持安静；进入示范时主动说一两句带他看，不等用户先开口。
''';

/// 用编排器组装好的变量填充模板。空值按“无”处理，不编造。
///
/// 人设段落在训练模板（[trainingPromptTemplate]）里，不在这里拼。
String buildTrainingPrompt(TrainingPromptInput i) {
  String v(String s) => s.trim().isEmpty ? '无' : s;
  return trainingPromptTemplate
      .replaceAll('{coaching_preferences}', v(i.coachingPreferences))
      .replaceAll('{gender}', v(i.gender))
      .replaceAll('{goal}', v(i.goal))
      .replaceAll('{experience_level}', v(i.experienceLevel))
      .replaceAll('{injury_notes}', v(i.injuryNotes))
      .replaceAll('{period_status}', v(i.periodStatus))
      .replaceAll('{user_reported_state}', v(i.userReportedState))
      .replaceAll('{current_action}', v(i.currentAction))
      .replaceAll('{current_set}', v(i.currentSet))
      .replaceAll('{total_sets}', v(i.totalSets))
      .replaceAll('{current_rep}', v(i.currentRep))
      .replaceAll('{consecutive_correct}', v(i.consecutiveCorrect))
      .replaceAll('{consecutive_errors}', v(i.consecutiveErrors))
      .replaceAll('{current_emotion}', v(i.currentEmotion))
      .replaceAll('{stage_hint}', v(i.stageHint))
      .replaceAll('{latest_event}', v(i.latestEvent))
      .replaceAll('{recent_dialogue_summary}', v(i.recentDialogueSummary));
}