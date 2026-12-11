import 'package:flutter_lina/api/business/exercise_api.dart';
import 'package:flutter_lina/api/business/plan_template_api.dart';
import 'package:flutter_lina/call/reminder_brief.dart';
import 'package:flutter_lina/coach/persona_prompts.dart';
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_lina/memory/profile_loader.dart';
import 'package:flutter_lina/models/exercise.dart';
import 'package:flutter_lina/models/plan_template.dart';
import 'package:flutter_lina/models/user_plan_schedule.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

class FakePlans extends PlanTemplateApi {
  FakePlans(this.plan) : super(LiNaApiClient(baseUrl: 'http://localhost'));
  final PlanTemplate? plan;
  @override
  Future<PlanTemplate> getTemplate(Object id) async {
    if (plan == null) throw StateError('network');
    return plan!;
  }
}

class FakeExercises extends ExerciseApi {
  FakeExercises(this.parts) : super(LiNaApiClient(baseUrl: 'http://localhost'));
  final Map<int, String?> parts;
  @override
  Future<Exercise?> getLibraryExercise({int? id, String? code}) async {
    if (!parts.containsKey(id)) throw StateError('network');
    return Exercise(code: 'c$id', name: 'e$id', primaryMuscleName: parts[id]);
  }
}

void main() {
  final at = DateTime(2026, 11, 27, 19, 30);
  final now = DateTime(2026, 11, 27, 19, 0);

  group('saying the time like a person', () {
    test('clock times', () {
      expect(ReminderBrief.spokenTime(DateTime(2026, 1, 1, 19, 30)), '晚上7点半');
      expect(ReminderBrief.spokenTime(DateTime(2026, 1, 1, 7, 0)), '上午7点');
      expect(ReminderBrief.spokenTime(DateTime(2026, 1, 1, 3, 44)), '凌晨3点44分');
      expect(ReminderBrief.spokenTime(DateTime(2026, 1, 1, 12, 5)), '中午12点5分');
      expect(ReminderBrief.spokenTime(DateTime(2026, 1, 1, 15, 0)), '下午3点');
    });

    test('how long until', () {
      expect(ReminderBrief.spokenUntil(const Duration(minutes: 30)), '还有30分钟');
      expect(ReminderBrief.spokenUntil(const Duration(seconds: 40)), '马上就开始');
      expect(ReminderBrief.spokenUntil(const Duration(minutes: 60)), '还有1个小时');
      expect(
        ReminderBrief.spokenUntil(const Duration(minutes: 95)),
        '还有1个小时35分钟',
      );
    });

    test('greeting follows the time now, not the training time', () {
      // 真机实测：凌晨三点它说了“早上好”。
      expect(ReminderBrief.partOfDay(DateTime(2026, 1, 1, 3, 14)), '凌晨');
      expect(ReminderBrief.partOfDay(DateTime(2026, 1, 1, 7)), '早上');
      expect(ReminderBrief.partOfDay(DateTime(2026, 1, 1, 19)), '晚上');
    });
  });

  group('what the call says', () {
    test('body parts, length, start and time left are all given', () {
      final b = ReminderBrief(
        trainingAt: at,
        now: now,
        bodyParts: const ['胸', '肩'],
        minutes: 34,
      );
      final f = b.facts();
      expect(f, contains('胸、肩'));
      expect(f, contains('大约34分钟'));
      expect(f, contains('晚上7点半'));
      expect(f, contains('还有30分钟'));
      expect(f, contains('晚上（19:00）'));
    });

    test('the greeting is for the time now, not the training time', () {
      // 凌晨三点打来提醒早上七点的训练：要按“凌晨”问好。
      final f = ReminderBrief(
        trainingAt: DateTime(2026, 11, 27, 7, 0),
        now: DateTime(2026, 11, 27, 3, 14),
      ).facts();
      expect(f, contains('现在：凌晨'));
      expect(f, contains('几点开始：上午7点'));
    });

    test('unknown facts are marked so she does not make them up', () {
      final f = ReminderBrief(trainingAt: at, now: now).facts();
      expect(f, contains('今天练的部位：不知道'));
      expect(f, contains('练多久：不知道'));
    });
  });

  group('looking up the body parts', () {
    final schedule = UserPlanSchedule(
      id: 1,
      planTemplateId: 7,
      scheduledDate: at,
      planName: '减脂',
      estMinutes: 34,
    );
    PlanTemplate plan(List<int> ids) => PlanTemplate(
      items: [for (final i in ids) PlanTemplateItem(exerciseId: i)],
    );

    test(
      'parts are de-duplicated in plan order, exercises are not listed',
      () async {
        final b = await ReminderBrief.load(
          trainingAt: at,
          now: now,
          schedules: [schedule],
          plans: FakePlans(plan([1, 2, 3])),
          exercises: FakeExercises({1: '胸', 2: '肩', 3: '胸'}),
        );
        expect(b.bodyParts, ['胸', '肩']);
        expect(b.minutes, 34);
        expect(b.planName, '减脂');
      },
    );

    test('one exercise failing to load does not drop the others', () async {
      final b = await ReminderBrief.load(
        trainingAt: at,
        now: now,
        schedules: [schedule],
        plans: FakePlans(plan([1, 9, 2])),
        exercises: FakeExercises({1: '胸', 2: '背'}),
      );
      expect(b.bodyParts, ['胸', '背']);
    });

    test('the plan failing to load still gives time and length', () async {
      final b = await ReminderBrief.load(
        trainingAt: at,
        now: now,
        schedules: [schedule],
        plans: FakePlans(null),
        exercises: FakeExercises({}),
      );
      expect(b.bodyParts, isEmpty);
      expect(b.minutes, 34);
    });

    test('only the schedule at this training time is used', () async {
      final other = UserPlanSchedule(
        id: 2,
        planTemplateId: 8,
        scheduledDate: at.add(const Duration(hours: 2)),
        estMinutes: 99,
      );
      final b = await ReminderBrief.load(
        trainingAt: at,
        now: now,
        schedules: [other, schedule],
        plans: FakePlans(plan([1])),
        exercises: FakeExercises({1: '腿'}),
      );
      expect(b.minutes, 34);
    });

    test('no matching schedule: just the time', () async {
      final b = await ReminderBrief.load(
        trainingAt: at,
        now: now,
        schedules: const [],
        plans: FakePlans(plan([1])),
        exercises: FakeExercises({1: '腿'}),
      );
      expect(b.bodyParts, isEmpty);
      expect(b.facts(), contains('晚上7点半'));
    });
  });

  test('the reminder prompt carries the facts, the purpose and the flow', () {
    final facts = ReminderBrief(
      trainingAt: at,
      now: now,
      bodyParts: const ['胸', '肩'],
      minutes: 34,
    ).facts();
    final p = buildCallPrompt(
      profile: const UserProfile(nickname: '幕清'),
      memory: const MemorySnapshot(),
      reminder: true,
      reminderFacts: facts,
    );
    expect(p, contains('胸、肩'));
    expect(p, contains('还有30分钟'));
    expect(p, contains('提醒他别忘了今天的训练'), reason: '这通电话的目的');
    expect(p, contains('别一个个报动作'));
    expect(p, contains('按“现在”的时段来'));
    expect(p, contains('别把事实一条条列完'));
    expect(p, contains('真心惦记'));
    expect(p, contains('重音落在他需要记住的那几个字上'));
    expect(p, contains('end_call'));
    expect(p, contains('说完等他回应'));
    // 真机实测：名字被单独拎出来、一字一顿地念。
    expect(p, contains('名字顺口带进句子里，不要单独念'));
    // 示例台词会被模型原样念，结束语也不给现成的词。
    expect(p, isNot(contains('待会见')));
  });

  test(
    'both chat and call ask whether a time change is one-off or long-term',
    () {
      final call = buildCallPrompt(
        profile: const UserProfile(),
        memory: const MemorySnapshot(),
        reminder: false,
      );
      final chat = buildChatPrompt(
        profile: const UserProfile(),
        memory: const MemorySnapshot(),
      );
      for (final p in [call, chat]) {
        expect(p, contains('只想改这一次，还是以后都想在这个时间练'));
        expect(p, contains('change_preferred_time'));
        expect(p, contains('他的话听得出来就不用问'), reason: '说清楚了就不用再问');
      }
      expect(call, contains('postpone_training'));
      expect(chat, contains('change_training_time'));
    },
  );

  test(
    'today\'s date is given, so "today" and "tomorrow" land on the right day',
    () {
      // 真实模型实测：没给日期时它把“今天”改成了 2026-07-19。
      final chat = buildChatPrompt(
        profile: const UserProfile(),
        memory: const MemorySnapshot(),
        now: DateTime(2026, 11, 27, 4, 10),
      );
      final call = buildCallPrompt(
        profile: const UserProfile(),
        memory: const MemorySnapshot(),
        reminder: false,
        now: DateTime(2026, 11, 27, 4, 10),
      );
      expect(chat, contains('今天是 2026-11-27（星期五）'));
      expect(call, contains('今天是 2026-11-27（星期五）'));
    },
  );

  test('the call prompt says to call the tool instead of only promising', () {
    final p = buildCallPrompt(
      profile: const UserProfile(),
      memory: const MemorySnapshot(),
      reminder: false,
    );
    // 真机：她说了“我先看一下”“我这就改”就停了，没调用工具，他干等。
    expect(p, contains('说了就要做'));
    expect(p, contains('不调用工具什么都不会发生'));
  });

  test('a failed change is never reported as done', () {
    final p = buildChatPrompt(
      profile: const UserProfile(),
      memory: const MemorySnapshot(),
    );
    expect(p, contains('工具返回成功就是已经改好了'));
    expect(p, contains('不要说改好了'));
  });

  test('the chat and the call know what time it is now', () {
    final now = DateTime(2026, 11, 27, 19, 5);
    final chat = buildChatPrompt(
      profile: const UserProfile(),
      memory: const MemorySnapshot(),
      now: now,
    );
    final call = buildCallPrompt(
      profile: const UserProfile(),
      memory: const MemorySnapshot(),
      reminder: false,
      now: now,
    );
    for (final p in [chat, call]) {
      expect(p, contains('2026-11-27（星期五）19:05'));
    }
  });

  test('on the phone, success means noted, applied after hanging up', () {
    final p = buildCallPrompt(
      profile: const UserProfile(),
      memory: const MemorySnapshot(),
      reminder: false,
    );
    expect(p, contains('挂断后才写入'));
    expect(p, contains('不要说已经改好了'));
    // 带引号的现成句子模型会照着念，不再给。
    for (final line in ['我记下了，挂电话后就改好', '这个我现在改不了，你可以在计划页自己调']) {
      expect(p, isNot(contains(line)), reason: line);
    }
  });

  test(
    'every entry speaks as the same Lina, and the call knows it is voice',
    () {
      final call = buildCallPrompt(
        profile: const UserProfile(),
        memory: const MemorySnapshot(),
        reminder: false,
      );
      final chat = buildChatPrompt(
        profile: const UserProfile(),
        memory: const MemorySnapshot(),
      );
      for (final p in [call, chat]) {
        expect(p, contains('【你是谁】'));
        expect(p, contains('温和、沉稳、话不多'));
      }
      expect(call, contains('【你的声音】'));
      expect(call, contains('括号或方括号里的动作、语气、“安静”“停顿”这类说明都不要写'));
      expect(call, contains(linaVoiceBase));
      expect(call, contains('叫他名字像熟人随口一叫'));
      expect(chat, contains(linaVoiceBase), reason: '按住说话和电话用同一声线');
    },
  );

  test('a call he makes himself has no reminder flow', () {
    final p = buildCallPrompt(
      profile: const UserProfile(),
      memory: const MemorySnapshot(),
      reminder: false,
    );
    expect(p, isNot(contains('提醒他别忘了今天的训练')));
  });
}
