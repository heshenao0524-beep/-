import 'package:flutter_lina/coach/coach_context.dart';
import 'package:flutter_lina/coach/coach_prompts.dart';
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/memory/profile_loader.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeProfile implements ProfileLoader {
  _FakeProfile(this.profile);
  final UserProfile profile;
  int calls = 0;

  @override
  Future<UserProfile> load({String? fallbackNickname}) async {
    calls++;
    return profile;
  }
}

class _BrokenProfile implements ProfileLoader {
  @override
  Future<UserProfile> load({String? fallbackNickname}) async =>
      throw StateError('no network');
}

MemoryService _memory(MemoryKeyValueStore kv, {String userId = 'u1'}) =>
    MemoryService(store: LocalMemoryStore(kv), userId: userId);

Future<CoachContext> _load(CoachContextLoader l) => l.load(
  exerciseName: '蝴蝶机夹胸',
  exerciseCode: 'pec_fly_handle',
  firstExerciseOfDay: true,
  targetReps: 12,
  totalSets: 3,
  now: DateTime(2026, 11, 28, 19),
);

void main() {
  test(
    'every training entry reads the same profile and the same memory',
    () async {
      final kv = MemoryKeyValueStore();
      final memory = _memory(kv);
      await memory.addPreference('组中少说点');
      await memory.addBodyStatus('最近膝盖不舒服');

      // 训练页和单独打开的识别页各建一个加载器，读的是同一个记忆库。
      final profile = _FakeProfile(
        const UserProfile(nickname: '小雨', goal: '减脂', injuries: ['左肩旧伤']),
      );
      final a = await _load(
        CoachContextLoader(memory: memory, profileLoader: profile),
      );
      final b = await _load(
        CoachContextLoader(memory: _memory(kv), profileLoader: profile),
      );
      for (final c in [a, b]) {
        final text = buildTrainingPrompt(c.prompt);
        expect(text, contains('减脂'));
        expect(text, contains('左肩旧伤'));
        // 名字和身体近况走开场事实，askReady 时告诉教练。
        expect(c.facts.nickname, '小雨');
        expect(c.facts.bodyStatusNote, contains('最近膝盖不舒服'));
      }
      expect(buildTrainingPrompt(a.prompt), buildTrainingPrompt(b.prompt));
    },
  );

  test(
    'the profile is loaded once and the memory is re-read each time',
    () async {
      final kv = MemoryKeyValueStore();
      final memory = _memory(kv);
      final profile = _FakeProfile(const UserProfile(nickname: '小雨'));
      final loader = CoachContextLoader(memory: memory, profileLoader: profile);
      await _load(loader);
      await memory.addBodyStatus('最近膝盖不舒服');
      final again = await _load(loader);
      expect(profile.calls, 1);
      expect(again.facts.bodyStatusNote, contains('最近膝盖不舒服'));
    },
  );

  test(
    'a failing profile falls back to the nickname, nothing else is invented',
    () async {
      final loader = CoachContextLoader(
        memory: _memory(MemoryKeyValueStore()),
        profileLoader: _BrokenProfile(),
        fallbackNickname: '小雨',
      );
      final c = await _load(loader);
      final text = buildTrainingPrompt(c.prompt);
      expect(c.facts.nickname, '小雨');
      expect(text, contains('训练目标：无'));
      expect(text, contains('伤病注意：无'));
    },
  );

  test(
    'without a logged-in user the coach still starts, with no memory',
    () async {
      final loader = CoachContextLoader(
        memory: _memory(MemoryKeyValueStore(), userId: ''),
        profileLoader: _FakeProfile(const UserProfile()),
      );
      final c = await _load(loader);
      expect(c.facts.nickname, isNull);
      expect(buildTrainingPrompt(c.prompt), contains('训练目标：无'));
      expect(c.facts.partOfDay, '晚上');
    },
  );

  test('the greeting period is one shared definition', () {
    expect(partOfDayOf(DateTime(2026, 1, 1, 3)), '凌晨');
    expect(partOfDayOf(DateTime(2026, 1, 1, 7)), '早上');
    expect(partOfDayOf(DateTime(2026, 1, 1, 10)), '上午');
    expect(partOfDayOf(DateTime(2026, 1, 1, 13)), '中午');
    expect(partOfDayOf(DateTime(2026, 1, 1, 15)), '下午');
    expect(partOfDayOf(DateTime(2026, 1, 1, 19)), '晚上');
  });
}
