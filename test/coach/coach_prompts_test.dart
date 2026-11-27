import 'package:flutter_lina/coach/coach_prompts.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'prompt carries memory and tells the coach not to read system content',
    () {
      final p = buildTrainingPrompt(
        const TrainingPromptInput(
          nickname: '小雨',
          goal: '减脂',
          injuries: ['左肩旧伤'],
          bodyStatus: ['最近膝盖不舒服'],
          preferences: ['组中少说点'],
          recentSummaries: ['上次夹胸最后一组塌腕明显'],
          exerciseName: '蝴蝶机夹胸',
        ),
      );
      expect(p, contains('小雨'));
      expect(p, contains('左肩旧伤'));
      expect(p, contains('最近膝盖不舒服'));
      expect(p, contains('组中少说点'));
      expect(p, contains('蝴蝶机夹胸'));
      expect(p, contains('绝不念出来'));
      expect(p, contains('不提“观察”“系统”“日志”“工具”'));
      expect(p, contains('绝不鼓励坚持'));
    },
  );

  test('missing memory is marked, not invented', () {
    final p = buildTrainingPrompt(const TrainingPromptInput());
    expect(p, contains('未提供名字'));
    expect(p, contains('伤病史：无'));
    expect(p, contains('目标：未知'));
  });

  test('first-time hint only appears for first-time users', () {
    expect(
      buildTrainingPrompt(const TrainingPromptInput(firstTime: true)),
      contains('第一次使用，开场后告诉他'),
    );
    expect(
      buildTrainingPrompt(const TrainingPromptInput()),
      isNot(contains('第一次使用，开场后告诉他')),
    );
  });

  test('prompt never hard-codes a coach line to repeat', () {
    final p = buildTrainingPrompt(const TrainingPromptInput());
    expect(p, isNot(contains('说：“')));
    expect(p, isNot(contains('回答：“')));
  });

  test(
    'the training prompt carries his whole history and leaves the timing to her',
    () {
      final p = buildTrainingPrompt(
        const TrainingPromptInput(
          growth: ['蝴蝶机夹胸：塌腕已经改好了', '坐姿推胸：重量从15公斤加到17.5公斤'],
        ),
      );
      expect(p, contains('塌腕已经改好了'));
      expect(p, contains('重量从15公斤加到17.5公斤'));
      expect(p, contains('什么时候提、提哪件你自己判断'));
    },
  );

  group('she is a coach who talks like one', () {
    final p = buildTrainingPrompt(const TrainingPromptInput());

    test('the prompt says who she is, how she sounds, and when she speaks', () {
      expect(p, contains('【你是谁】'));
      expect(p, contains('【你的声音】'));
      expect(p, contains('【什么时候开口】'));
    });

    test('tone is made with the voice, never written out', () {
      expect(p, contains('括号或方括号里的动作、语气、“安静”“停顿”这类说明都不要写'));
      expect(p, contains('语速、音量、停顿、尾音'));
    });

    test(
      'whether to speak is her judgment, with principles and no schedule',
      () {
        expect(p, contains('说不说、说什么由你判断'));
        expect(p, contains('大部分时候安静就好'));
        expect(p, contains('别让他不知道你还在'));
        expect(p, contains('不要把漏掉的数补出来'));
        for (final rule in ['第 1 下', '最后 3 下', '每隔', '每第']) {
          expect(p, isNot(contains(rule)), reason: '提示词里也不写成排好的时刻表：$rule');
        }
      },
    );

    test('counting and commenting are two different things', () {
      expect(p, contains('报数是一回事，评语和提醒是另一回事'));
    });

    test('the your-turn hint means she must answer', () {
      expect(p, contains('写着“你的回合”的，是该你开口的时候'));
      expect(p, contains('组中每一下动作的情况说明没有这个提示'));
      expect(p, isNot(contains('[观察]')), reason: '模型看到的历史里没有方括号标记，提示词也别引用');
    });

    test('no fixed praise words she would repeat', () {
      expect(p, contains('不说“太棒了”“漂亮”“节奏很好”这类空话'));
    });

    test('speaking needs grounds: what was observed, said or recorded', () {
      expect(p, contains('有依据才开口'));
      expect(p, contains('记录里没有的进步，不要编'));
    });

    test('there is no hard twelve-character cap any more', () {
      expect(p, isNot(contains('不超过 12 个字')));
    });

    test('every action that needs a tool is named with its tool', () {
      for (final tool in [
        'start_set',
        'pause_training',
        'resume_training',
        'end_set',
        'correct_rep_count',
        'set_rest_time',
        'finish_training',
      ]) {
        expect(p, contains(tool), reason: tool);
      }
    });

    test(
      'finish_training is described one way: call, get asked, ask, call again',
      () {
        expect(p, contains('第一次调用一定会被拒绝'));
        expect(p, contains('他说要，再调用一次才真的结束'));
        expect(p, isNot(contains('先问他，他明确说结束，再调用')));
      },
    );

    test('what she cannot do is said plainly, no pretending', () {
      expect(p, contains('换动作、改计划这里做不到'));
      expect(p, contains('器械有人'));
    });

    test('his count wins over hers when he says so', () {
      expect(p, contains('先调用 correct_rep_count，不要先开口；工具返回成功后，用一句话认下来，以他为准'));
    });

    test('pain: stop first, then care', () {
      expect(p, contains('先让他停下，再放慢放稳地关心他'));
    });

    test('no ready-made coaching line in quotes she would copy', () {
      expect(p, isNot(contains('手肘放低一点')));
    });

    test('the familiarity matches the records she really has', () {
      final blank = buildTrainingPrompt(const TrainingPromptInput());
      expect(blank, contains('你们刚开始练，还没有多少记录'));
      final known = buildTrainingPrompt(
        const TrainingPromptInput(growth: ['夹胸：塌腕已经改好了']),
      );
      expect(known, contains('你带他练过，了解他'));
    });
  });
}
