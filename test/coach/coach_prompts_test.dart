import 'package:flutter_lina/coach/coach_prompts.dart';
import 'package:flutter_lina/coach/persona_prompts.dart';
import 'package:flutter_test/flutter_test.dart';

/// 训练提示词承载本场稳定的用户档案、今日通话临时状态与当前动作总组数；
/// 逐次计数与瞬态状态统一走 Live 动态观察与静默背景，不在静态模板维护。
void main() {
  test('prompt carries stable profile, today call state, and action plan', () {
    final p = buildTrainingPrompt(
      const TrainingPromptInput(
        gender: '男',
        goal: '减脂',
        coachingPreferences: '组中少报数',
        experienceLevel: '新手',
        injuryNotes: '左肩旧伤',
        userReportedState: '今天只睡了五小时有点累',
        currentAction: '蝴蝶机夹胸',
        totalSets: '3',
      ),
    );
    expect(p, contains('性别：男'));
    expect(p, contains('训练目标：减脂'));
    expect(p, contains('带教偏好：组中少报数'));
    expect(p, contains('经验等级：新手'));
    expect(p, contains('伤病注意：左肩旧伤'));
    expect(p, contains('用户提到：今天只睡了五小时有点累'));
    expect(p, contains('动作：蝴蝶机夹胸'));
    expect(p, contains('计划组数：3'));
    // 瞬态计次和连续对错不在静态模板里维护。
    expect(p, isNot(contains('连续正确：')));
    expect(p, isNot(contains('连续错误：')));
    expect(p, isNot(contains('【最新事件】')));
    expect(p, isNot(contains('【最近对话摘要】')));
  });

  test('missing values are marked 无, not invented', () {
    final p = buildTrainingPrompt(const TrainingPromptInput());
    expect(p, contains('性别：无'));
    expect(p, contains('训练目标：无'));
    expect(p, contains('伤病注意：无'));
    expect(p, contains('动作：无'));
    expect(p, contains('计划组数：无'));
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
    final next = base.copyWith(totalSets: '5', userReportedState: '今天有点累');
    expect(next.goal, '减脂');
    expect(next.currentAction, '夹胸');
    expect(next.totalSets, '5');
    expect(next.userReportedState, '今天有点累');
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

    test('pain requires stopping; slower reps do not establish fatigue', () {
      expect(p, contains('先让他停下'));
      expect(p, contains('别把用时变长说成他已经累了'));
      expect(p, contains('严重安全类问题必须明确说明'));
    });

    test('tool intents are executed through tools', () {
      expect(p, contains('调整重量、跳过动作、延长休息、结束训练、暂停、继续'));
      expect(p, contains('直接通过工具调用执行'));
    });

    test('observations inform coaching without forcing her to interrupt', () {
      expect(p, contains('上一句是背景，眼前的变化才决定下一句'));
      expect(p, contains('不用先评价上一处'));
      expect(p, contains('以那一项的正式通过为依据'));
      expect(p, isNot(contains('先肯定他撑住了')));
      expect(p, contains('不说就什么都不输出'));
      expect(p, isNot(contains('每组最多 1 次')));
      expect(p, contains('次数用来弄清哪些变化发生在一起'));
      expect(p, contains('身体哪里动、往哪儿动'));
      expect(p, contains('看不到你的手势'));
      expect(p, isNot(contains('默认保持沉默')));
    });

    test('echo of her own voice is ignored', () {
      expect(p, contains('自身语音的回声'));
      expect(p, contains('直接忽略，不要回应或打断'));
    });
  });
}
