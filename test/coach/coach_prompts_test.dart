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
}
