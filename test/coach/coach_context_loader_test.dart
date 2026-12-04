import 'package:flutter_lina/call/call_controller.dart';
import 'package:flutter_lina/call/call_models.dart';
import 'package:flutter_lina/call/chat_inbox.dart';
import 'package:flutter_lina/call/plan_editor.dart';
import 'package:flutter_lina/api/business/schedule_api.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_lina/voice/live/live_bridge.dart';
import 'package:flutter_lina/coach/coach_context.dart';
import 'package:flutter_lina/coach/coach_prompts.dart';
import 'package:flutter_lina/coach/today_call_state_store.dart';
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/memory/profile_loader.dart';
import 'package:flutter_test/flutter_test.dart';

import '../call/call_controller_test.dart' as phone show FakeBridge, flush;

class _NoopSchedule extends ScheduleApi {
  _NoopSchedule() : super(LiNaApiClient(baseUrl: 'http://localhost'));
}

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

  test(
    'today-only state from a call reaches same-day training, isolates accounts, and expires tomorrow without polluting permanent memory',
    () async {
      final kv = MemoryKeyValueStore();
      final day1 = DateTime(2026, 12, 4, 18, 30);
      final day2 = DateTime(2026, 12, 5, 9, 0);
      final stateStore = TodayCallStateStore(store: kv, clock: () => day1);
      final memU1 = _memory(kv, userId: 'u1');
      final memU2 = _memory(kv, userId: 'u2');

      final bridge = phone.FakeBridge();
      final call = CallController(
        bridge: bridge,
        mode: CallMode.reminder,
        editor: PlanEditor(api: _NoopSchedule()),
        inbox: ChatInbox(store: kv, userId: 'u1'),
        memory: memU1,
        callId: 'c1',
        todayState: stateStore,
      )..start()..markConnected();
      addTearDown(() async {
        await call.dispose();
        await bridge.controller.close();
      });

      bridge.controller.add(
        const ToolCallEvent(
          ToolCall(
            callId: 't1',
            name: 'note_today_state',
            arguments: {'text': '只限今天，我有点累'},
          ),
        ),
      );
      await phone.flush();
      expect(bridge.results['t1'], {'ok': true});
      expect(bridge.replies['t1'], isFalse);
      // 不写入永久偏好或长期身体近况。
      expect(await memU1.entries(), isEmpty);

      // 当天进入训练：userReportedState 自动带上。
      final loaderU1 = CoachContextLoader(
        memory: memU1,
        profileLoader: _FakeProfile(const UserProfile(nickname: '小雨')),
        todayStateStore: stateStore,
      );
      final sameDay = await loaderU1.load(
        exerciseName: '蝴蝶机夹胸',
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 3,
        now: day1,
      );
      expect(
        buildTrainingPrompt(sameDay.prompt),
        contains('用户提到：只限今天，我有点累'),
      );

      // 其他账号隔离：u2 看不到 u1 的状态。
      final loaderU2 = CoachContextLoader(
        memory: memU2,
        profileLoader: _FakeProfile(const UserProfile(nickname: '阿乙')),
        todayStateStore: stateStore,
      );
      final otherUser = await loaderU2.load(
        exerciseName: '蝴蝶机夹胸',
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 3,
        now: day1,
      );
      expect(buildTrainingPrompt(otherUser.prompt), contains('用户提到：无'));

      // 第二天进入训练：临时状态自动失效，不会变成永久习惯。
      final nextDay = await loaderU1.load(
        exerciseName: '蝴蝶机夹胸',
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 3,
        now: day2,
      );
      expect(buildTrainingPrompt(nextDay.prompt), contains('用户提到：无'));
    },
  );
}
