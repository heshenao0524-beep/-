import 'package:flutter_lina/coach/coach_prompts.dart';
import 'package:flutter_lina/coach/persona_prompts.dart';
import 'package:flutter_test/flutter_test.dart';

/// 训练提示词逐字使用《Prompt 最终整合版》模板，变量由编排器填入。
/// 这里保证：变量真的填进去了、缺省填“无”不编造、模板的关键约束还在。
void main() {
  test('prompt carries the profile and live progress variables', () {
    final p = buildTrainingPrompt(
      const TrainingPromptInput(
        gender: '男',
        goal: '减脂',
        experienceLevel: '新手',
        injuryNotes: '左肩旧伤',
        userReportedState: '最近膝盖不舒服',
        currentAction: '蝴蝶机夹胸',
        currentSet: '2',
        totalSets: '3',
        currentRep: '7',
        consecutiveCorrect: '3',
        consecutiveErrors: '0',
        stageHint: '正在做这一组，检测进行中',
        latestEvent: '第7次出现塌腕（右手）',
        recentDialogueSummary: '六，手腕立住',
      ),
    );
    expect(p, contains('性别：男'));
    expect(p, contains('训练目标：减脂'));
    expect(p, contains('经验等级：新手'));
    expect(p, contains('伤病注意：左肩旧伤'));
    expect(p, contains('用户提到：最近膝盖不舒服'));
    expect(p, contains('动作：蝴蝶机夹胸'));
    expect(p, contains('第 2/3 组，第 7 次'));
    expect(p, contains('连续正确：3'));
    expect(p, contains('连续错误：0'));
    expect(p, contains('阶段倾向：正在做这一组，检测进行中'));
    expect(p, contains('第7次出现塌腕（右手）'));
    expect(p, contains('六，手腕立住'));
  });

  test('missing values are marked 无, not invented', () {
    final p = buildTrainingPrompt(const TrainingPromptInput());
    expect(p, contains('性别：无'));
    expect(p, contains('训练目标：无'));
    expect(p, contains('伤病注意：无'));
    expect(p, contains('动作：无'));
    expect(p, contains('用户提到：无'));
    // 空白字符串也按“无”处理。
    final blank = buildTrainingPrompt(const TrainingPromptInput(goal: '  '));
    expect(blank, contains('训练目标：无'));
  });

  test('no unfilled placeholders remain', () {
    final p = buildTrainingPrompt(const TrainingPromptInput());
    expect(p, isNot(contains('{')));
    expect(p, isNot(contains('}')));
  });

  test('copyWith overrides only the given fields', () {
    const base = TrainingPromptInput(goal: '减脂', currentAction: '夹胸');
    final next = base.copyWith(currentRep: '5', latestEvent: '第5次完成');
    expect(next.goal, '减脂');
    expect(next.currentAction, '夹胸');
    expect(next.currentRep, '5');
    expect(next.latestEvent, '第5次完成');
  });

  group('the template keeps its hard rules', () {
    final p = buildTrainingPrompt(const TrainingPromptInput());

    test('she is the same Lina as in chat and calls', () {
      expect(p, contains('你是 Lumi，他的健身私教'));
      expect(p, contains(linaTemperament));
      expect(p, contains(linaTone));
    });

    test('she speaks voice only: no text tags, no structured output', () {
      expect(p, isNot(contains('简短文本')));
      expect(p, isNot(contains('结构化')));
      expect(p, isNot(contains('返回空')));
      expect(p, contains('直接调用工具'));
      expect(p, contains('普通计次不需要说话就保持安静'));
      expect(p, contains('进入示范时主动说一两句带他看'));
    });

    test('never reads out logs, JSON or internal state', () {
      expect(p, contains('绝对不要输出任何日志、调试信息、系统提示、变量名、JSON、内部状态或技术字段'));
      expect(p, contains('忽略调试日志和代码，不朗读'));
      expect(p, contains('训练页面背景是带教依据，不是调试日志'));
    });

    test('replies stay short and vary the wording', () {
      expect(p, contains('做动作时优先简短'));
      expect(p, contains('用户没听清，可以重复或换个说法'));
    });

    test('facts only, never invented', () {
      expect(p, contains('所有技术判断必须严格依据提供的事件，不得编造'));
    });

    test('pain and fatigue lower the correction density', () {
      expect(p, contains('疲惫 / 疼痛：立刻降低纠错密度'));
      expect(p, contains('严重安全类问题必须明确说明'));
    });

    test('tool intents are executed through tools', () {
      expect(p, contains('调整重量、跳过动作、延长休息、结束训练、暂停、继续'));
      expect(p, contains('直接通过工具调用执行'));
    });

    test('observations inform coaching without forcing her to interrupt', () {
      // 有错误：这是她该做的事，不是「说不说由你定」。
      expect(p, contains('最新观察要求你回应「动作纠错」'));
      expect(p, contains('他在提问就先接话'));
      // 有带教提示：像私教那样带一句，夸要基于真实数据。
      expect(p, contains('带教提示'));
      expect(p, contains('基于提示里的真实数据'));
      // 没有形态检测的动作不能说「标准」。
      expect(p, contains('没有形态检测'));
      // 既没有错误也没有提示：才由她定，不说就不说。
      expect(p, contains('既没有错误、也没有带教提示'));
      expect(p, contains('不说就什么都不输出'));
      expect(p, contains('每组最多 1 次'));
      expect(p, isNot(contains('默认保持沉默')));
    });

    test('echo of her own voice is ignored', () {
      expect(p, contains('自身语音的回声'));
      expect(p, contains('直接忽略，不要回应或打断'));
    });
  });
}