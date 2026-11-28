import 'package:flutter_lina/coach/coach_prompts.dart';
import 'package:flutter_lina/coach/persona_prompts.dart';
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_lina/memory/profile_loader.dart';
import 'package:flutter_test/flutter_test.dart';

/// 训练、文字对话、电话（主动打和提醒来电）说的是同一个 Lina。
/// 这几条测试保证：改共用的人设段落只改一处，三个入口一起变，不会再各写各的。
void main() {
  const profile = UserProfile(
    nickname: '小雨',
    goal: '减脂',
    level: '新手',
    injuries: ['左肩旧伤'],
  );
  const memory = MemorySnapshot(
    preferences: ['组中少说点'],
    bodyStatus: ['最近膝盖不舒服（3 天前）'],
    recentSummaries: ['昨天：蝴蝶机夹胸做了3组'],
    growth: ['蝴蝶机夹胸：塌腕改好了'],
  );

  final training = buildTrainingPrompt(
    const TrainingPromptInput(
      nickname: '小雨',
      goal: '减脂',
      level: '新手',
      injuries: ['左肩旧伤'],
      bodyStatus: ['最近膝盖不舒服（3 天前）'],
      preferences: ['组中少说点'],
      recentSummaries: ['昨天：蝴蝶机夹胸做了3组'],
      growth: ['蝴蝶机夹胸：塌腕改好了'],
      exerciseName: '蝴蝶机夹胸',
    ),
  );
  final chat = buildChatPrompt(profile: profile, memory: memory);
  final reminderCall = buildCallPrompt(
    profile: profile,
    memory: memory,
    reminder: true,
    trainingTime: '19:00',
  );
  final manualCall = buildCallPrompt(
    profile: profile,
    memory: memory,
    reminder: false,
  );

  final all = {
    '训练': training,
    '文字对话': chat,
    '提醒来电': reminderCall,
    '主动电话': manualCall,
  };

  test(
    'every entry shares the same tone, temperament, safety, goals and memory rules',
    () {
      for (final e in all.entries) {
        expect(e.value, contains('你是 Lina，他的健身私教'), reason: e.key);
        expect(e.value, contains(linaTemperament), reason: e.key);
        expect(e.value, contains(linaTone), reason: e.key);
        expect(e.value, contains(linaSafetyRule), reason: e.key);
        expect(e.value, contains(linaGoals), reason: e.key);
        expect(e.value, contains(linaMemoryRules), reason: e.key);
      }
    },
  );

  test('every entry carries the identical user section for the same facts', () {
    final section = userSection(profile, memory);
    for (final e in all.entries) {
      expect(e.value, contains(section), reason: e.key);
    }
  });

  test('only the voice entries carry the voice rule', () {
    expect(training, contains(linaVoiceBase));
    expect(reminderCall, contains(linaVoiceBase));
    expect(manualCall, contains(linaVoiceBase));
    expect(chat, isNot(contains(linaVoiceBase)));
  });

  test('chat and call both keep the real-coach rule', () {
    expect(chat, contains(linaRealCoachRule));
    expect(reminderCall, contains(linaRealCoachRule));
    expect(manualCall, contains(linaRealCoachRule));
  });

  test('the identity sentence appears once in chat and call, not twice', () {
    const identity = '你是 Lina，他的健身私教。';
    for (final p in [chat, reminderCall, manualCall]) {
      expect(identity.allMatches(p).length, 1);
    }
  });

  test('the fallback instructions use the same persona', () {
    expect(linaFallbackInstructions, contains(linaTemperament));
    expect(linaFallbackInstructions, contains(linaTone));
  });
}
