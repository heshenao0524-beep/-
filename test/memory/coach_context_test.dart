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
  firstExerciseOfDay: firstOfDay,
  targetReps: 12,
  totalSets: 3,
  partOfDay: '晚上',
);

void main() {
  test('profile reaches the prompt, memory reaches the opening facts', () {
    final c = build(
      profile: const UserProfile(
        nickname: '小雨',
        goal: '减脂',
        level: '新手',
        injuries: ['膝盖', '左肩'],
      ),
      memory: const MemorySnapshot(
        preferences: ['组中少说点'],
        bodyStatus: ['最近膝盖不舒服（3 天前）'],
        recentSummaries: ['昨天：上次夹胸最后一组塌腕明显'],
        firstTimeUser: false,
      ),
    );
    final text = buildTrainingPrompt(c.prompt);
    // 模板变量只填档案里拿得到的事实。
    expect(text, contains('训练目标：减脂'));
    expect(text, contains('经验等级：新手'));
    expect(text, contains('伤病注意：膝盖、左肩'));
    expect(text, contains('动作：蝴蝶机夹胸'));
    expect(text, contains('第 1/3 组，第 0 次'));
    // 名字、身体近况走开场事实（askReady 观察），不在提示词里编。
    expect(c.facts.nickname, '小雨');
    expect(c.facts.bodyStatusNote, '最近膝盖不舒服（3 天前）');
    expect(c.facts.partOfDay, '晚上');
  });

  test(
    'opposite counting preferences produce different training context; disabled memory contributes none',
    () {
      String prompt(String preference, {bool enabled = true}) =>
          buildTrainingPrompt(
            build(
              memory: MemorySnapshot(
                enabled: enabled,
                preferences: [preference],
              ),
            ).prompt,
          );
      expect(prompt('每次都报数'), contains('每次都报数'));
      expect(prompt('让我安静练'), isNot(contains('每次都报数')));
      expect(prompt('让我安静练', enabled: false), isNot(contains('让我安静练')));
    },
  );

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
    expect(text, contains('训练目标：无'));
    expect(text, contains('经验等级：无'));
    expect(text, contains('伤病注意：无'));
    expect(text, contains('性别：无'));
    expect(c.facts.lastTimeNote, isNull);
    expect(c.facts.nickname, isNull);
    expect(c.facts.bodyStatusNote, isNull);
  });

  test('first-time guidance follows the memory, not the profile', () {
    expect(build().facts.firstTimeUser, isTrue);
    expect(
      build(
        memory: const MemorySnapshot(firstTimeUser: false),
      ).facts.firstTimeUser,
      isFalse,
    );
  });

  test(
    'with memory switched off the coach knows nothing and gives no first-time guide',
    () {
      final c = build(
        profile: const UserProfile(nickname: '小雨', goal: '减脂'),
        memory: const MemorySnapshot(enabled: false, firstTimeUser: false),
      );
      final text = buildTrainingPrompt(c.prompt);
      expect(text, contains('减脂'), reason: '档案不是记忆，仍然可用');
      expect(c.facts.nickname, '小雨');
      expect(c.facts.lastTimeNote, isNull);
      expect(c.facts.bodyStatusNote, isNull);
      expect(c.facts.firstTimeUser, isFalse);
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

  test('the current exercise growth profile is carried for observations', () {
    final c = build(
      memory: const MemorySnapshot(
        thisExerciseGrowth: '蝴蝶机夹胸：塌腕已经改好了',
        firstTimeUser: false,
      ),
    );
    expect(c.exerciseGrowth, '蝴蝶机夹胸：塌腕已经改好了');
    expect(build().exerciseGrowth, isNull);
  });
}