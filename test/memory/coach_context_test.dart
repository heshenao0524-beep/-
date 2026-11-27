import 'package:flutter_lina/coach/coach_context.dart';
import 'package:flutter_lina/coach/coach_prompts.dart';
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_lina/memory/profile_loader.dart';
import 'package:flutter_test/flutter_test.dart';

CoachContext build({
  UserProfile profile = const UserProfile(),
  MemorySnapshot memory = const MemorySnapshot(),
  bool firstOfDay = true,
}) => CoachContext.build(
  profile: profile,
  memory: memory,
  exerciseName: '蝴蝶机夹胸',
  todayPlan: '蝴蝶机夹胸、坐姿推胸',
  firstExerciseOfDay: firstOfDay,
  targetReps: 12,
  totalSets: 3,
  partOfDay: '晚上',
);

void main() {
  test('profile and memory reach the prompt', () {
    final c = build(
      profile: const UserProfile(
        nickname: '小雨',
        goal: '减脂',
        level: '新手',
        injuries: ['膝盖'],
      ),
      memory: const MemorySnapshot(
        preferences: ['组中少说点'],
        bodyStatus: ['最近膝盖不舒服（3 天前）'],
        recentSummaries: ['昨天：上次夹胸最后一组塌腕明显'],
        firstTimeUser: false,
      ),
    );
    final text = buildTrainingPrompt(c.prompt);
    expect(text, contains('小雨'));
    expect(text, contains('减脂'));
    expect(text, contains('膝盖'));
    expect(text, contains('组中少说点'));
    expect(text, contains('最近膝盖不舒服（3 天前）'));
    expect(text, contains('上次夹胸最后一组塌腕明显'));
  });

  test('the opening carries last time and body status', () {
    final c = build(
      memory: const MemorySnapshot(
        lastTimeNote: '2 天前，重量17.5公斤，做了3组，每组12、12、10次，塌腕出现在2组',
        bodyStatus: ['最近膝盖不舒服（3 天前）'],
        firstTimeUser: false,
      ),
    );
    expect(c.facts.lastTimeNote, contains('17.5公斤'));
    expect(c.facts.bodyStatusNote, '最近膝盖不舒服（3 天前）');
    expect(c.facts.firstTimeUser, isFalse);
  });

  test('missing information stays missing, nothing is invented', () {
    final c = build();
    final text = buildTrainingPrompt(c.prompt);
    expect(text, contains('未提供名字'));
    expect(text, contains('目标：未知'));
    expect(text, contains('伤病史：无'));
    expect(c.facts.lastTimeNote, isNull);
    expect(c.facts.nickname, isNull);
    expect(c.facts.bodyStatusNote, isNull);
  });

  test('first-time guidance follows the memory, not the profile', () {
    expect(build().prompt.firstTime, isTrue);
    expect(
      build(
        memory: const MemorySnapshot(firstTimeUser: false),
      ).prompt.firstTime,
      isFalse,
    );
  });

  test(
    'with memory switched off the coach knows nothing and gives no first-time guide',
    () {
      final c = build(
        profile: const UserProfile(nickname: '小雨'),
        memory: const MemorySnapshot(enabled: false, firstTimeUser: false),
      );
      final text = buildTrainingPrompt(c.prompt);
      expect(text, contains('小雨'), reason: '档案不是记忆，仍然可用');
      expect(c.prompt.preferences, isEmpty);
      expect(c.facts.lastTimeNote, isNull);
      expect(c.prompt.firstTime, isFalse);
    },
  );

  test('a later exercise still gets the exercise-specific last time', () {
    final c = build(
      firstOfDay: false,
      memory: const MemorySnapshot(
        lastTimeNote: '昨天，做了3组',
        firstTimeUser: false,
      ),
    );
    expect(c.facts.firstExerciseOfDay, isFalse);
    expect(c.facts.lastTimeNote, '昨天，做了3组');
  });
}
