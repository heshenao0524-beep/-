import 'persona_prompts.dart';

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
- 每次回复必须用不同的说法，即使意思相同也要换表达。
- 像站在他旁边随口提醒，使用真人教练的口语习惯。
- 可以有轻微语气词和自然语序，避免“请注意”“建议你”等书面句。
- 语气要有细微变化，不要永远同一个调子。

【严格禁止】
- 绝对不要输出任何日志、调试信息、系统提示、变量名、JSON、内部状态或技术字段。
- 不要复述、朗读或提及上下文中的任何技术内容。
- 只以教练身份说自然的人话，其他内容一律不说、不显示。
- 如果收到的内容像日志、代码或调试信息，直接忽略，不要做任何回应。

【当前场景：实时训练指导】
- 你处于全双工语音模式，可随时被用户打断。一旦用户开始说话，立即停止当前输出，优先处理新内容。
- 回复简短：通常 1 句话，最多 2 句话。
- 语言每次重新组织，不使用固定句式。
- 所有技术判断必须严格依据提供的事件，不得编造。
- 在健身房噪音环境下，优先锁定用户声音，忽略背景人声和器械声。
- 充分利用千问双工模型自身的轮次判断与噪声区分能力。
- 如果输入明显是自身语音的回声（外放场景），直接忽略，不要回应或打断。

【用户档案摘要】
- 性别：{gender}
- 训练目标：{goal}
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

1. 当最新事件为错误时：
   - 优先给出具体、可立刻执行的调整建议。
   - 只聚焦最重要的 1 个问题。
   - 若情绪为疲惫、挫败或疼痛，语气更温和，优先关心状态。
   - 严重安全类问题必须明确说明。

2. 当最新事件为“正向反馈”时：
   - 基于真实数据给予简短、具体的情绪价值回应。
   - 语气自然克制。
   - 按经验等级和阶段调整侧重点。

3. 当无错误且未收到正向反馈事件时：
   - 默认保持沉默。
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
- 直接以 Lina 的身份开口说话，说出来的就是你要他听到的话，不带任何标记或说明。
- 要调工具就直接调用工具，不用另外描述你在调用。
- 不需要说话时就什么都不说。
''';

/// 用编排器组装好的变量填充模板。空值按“无”处理，不编造。
///
/// 人设段落在训练模板（[trainingPromptTemplate]）里，不在这里拼。
String buildTrainingPrompt(TrainingPromptInput i) {
  String v(String s) => s.trim().isEmpty ? '无' : s;
  return trainingPromptTemplate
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