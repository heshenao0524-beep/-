import 'package:flutter_lina/memory/growth_profile.dart';
import 'package:flutter_lina/memory/memory_merge.dart';
import 'package:flutter_lina/memory/memory_models.dart';
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_test/flutter_test.dart';

SetHistory set(
  DateTime date, {
  String code = 'squat',
  int reps = 10,
  double? kg,
  Set<String> problems = const {},
  bool early = false,
}) => SetHistory(
  date: date,
  exerciseCode: code,
  exerciseName: code == 'squat' ? '深蹲' : code,
  setIndex: 1,
  reps: reps,
  targetReps: 10,
  weightKg: kg,
  errors: {for (final p in problems) p: 1},
  stoppedEarly: early,
);

MonthlyStat stat(String month, int sets, {String code = 'squat'}) =>
    MonthlyStat(
      exerciseCode: code,
      exerciseName: code,
      month: month,
      sets: sets,
    );

void main() {
  group('MonthlyStat.fold', () {
    test('accumulates sets in the same month', () {
      final out = MonthlyStat.fold([], [
        set(DateTime(2026, 1, 3), kg: 60, problems: {'膝盖内扣'}),
        set(DateTime(2026, 1, 20), kg: 80, problems: {'膝盖内扣', '含胸'}),
        set(DateTime(2026, 1, 21), reps: 8, early: true),
        set(DateTime(2026, 1, 22)),
      ]);
      expect(out, hasLength(1));
      final s = out.single;
      expect(s.month, '2026-01');
      expect(s.sets, 4);
      expect(s.reps, 38);
      expect(s.minKg, 60);
      expect(s.maxKg, 80);
      expect(s.problems, {'膝盖内扣': 2, '含胸': 1});
      expect(s.cleanSets, 2);
      expect(s.stoppedEarlySets, 1);
    });

    test('different months and exercises stay separate', () {
      final out = MonthlyStat.fold([], [
        set(DateTime(2026, 1, 31)),
        set(DateTime(2026, 2, 1)),
        set(DateTime(2026, 2, 2), code: 'bench'),
      ]);
      expect(out.map((s) => s.key), [
        'squat|2026-01',
        'bench|2026-02',
        'squat|2026-02',
      ]);
    });

    test('adds onto an existing stat without mutating it', () {
      final old = [stat('2026-01', 5)];
      final out = MonthlyStat.fold(old, [set(DateTime(2026, 1, 9))]);
      expect(out.single.sets, 6);
      expect(old.single.sets, 5);
    });

    test('drops months older than maxMonths and caps total entries', () {
      final aged = MonthlyStat.fold(
        [stat('2020-01', 1)],
        [set(DateTime(2026, 1, 5))],
        maxMonths: 36,
      );
      expect(aged.map((s) => s.month), ['2026-01']);

      final capped = MonthlyStat.fold([], [
        for (var i = 0; i < 5; i++) set(DateTime(2026, 1, 5), code: 'e$i'),
      ], maxEntries: 3);
      expect(capped, hasLength(3));
    });
  });

  group('recordSet', () {
    late MemoryKeyValueStore kv;
    late DateTime now;
    MemoryService service(int max) => MemoryService(
      store: LocalMemoryStore(kv),
      userId: 'u',
      limits: MemoryLimits(maxHistory: max),
      now: () => now,
    );

    setUp(() {
      kv = MemoryKeyValueStore();
      now = DateTime(2026, 11, 26, 20);
    });

    test('evicted sets are compressed instead of dropped', () async {
      final s = service(2);
      await s.recordSet(set(DateTime(2026, 1, 3), kg: 50));
      await s.recordSet(set(DateTime(2026, 1, 4), kg: 60));
      await s.recordSet(set(DateTime(2026, 2, 4)));
      await s.recordSet(set(DateTime(2026, 2, 5)));
      final m = await s.raw();
      expect(m.history, hasLength(2));
      expect(m.monthly.single.month, '2026-01');
      expect(m.monthly.single.sets, 2);
      expect(m.monthly.single.maxKg, 60);
      await s.recordSet(set(DateTime(2026, 2, 6)));
      final m2 = await s.raw();
      expect(m2.monthly.map((x) => '${x.month}:${x.sets}'), [
        '2026-01:2',
        '2026-02:1',
      ]);
    });

    test('nothing is compressed below the limit', () async {
      final s = service(5);
      await s.recordSet(set(DateTime(2026, 1, 3)));
      expect((await s.raw()).monthly, isEmpty);
    });

    test('clear empties monthly', () async {
      final s = service(1);
      await s.recordSet(set(DateTime(2026, 1, 3)));
      await s.recordSet(set(DateTime(2026, 1, 4)));
      expect((await s.raw()).monthly, isNotEmpty);
      await s.clear();
      expect((await s.raw()).monthly, isEmpty);
    });

    test('exerciseHistory and snapshot use monthly stats', () async {
      final s = service(1);
      await s.recordSet(set(DateTime(2026, 1, 3), kg: 50));
      await s.recordSet(set(DateTime(2026, 11, 4), kg: 80));
      final text = await s.exerciseHistory('深蹲');
      expect(text, contains('更早的记录（2026-01）共 1 组'));
      final snap = await s.snapshot(exerciseCode: 'squat');
      expect(snap.thisExerciseGrowth, contains('更早的记录'));
    });
  });

  group('json', () {
    test('round trips', () {
      final m = UserMemory(
        monthly: [
          MonthlyStat(
            exerciseCode: 'squat',
            exerciseName: '深蹲',
            month: '2026-01',
            sets: 3,
            reps: 30,
            minKg: 50,
            maxKg: 70.5,
            problems: const {'含胸': 2},
            cleanSets: 1,
            stoppedEarlySets: 1,
          ),
        ],
      );
      final back = UserMemory.fromJson(m.toJson()).monthly.single;
      expect(back.toJson(), m.monthly.single.toJson());
      expect(back.maxKg, 70.5);
      expect(back.problems, {'含胸': 2});
    });

    test('old data without the field loads as empty', () {
      expect(UserMemory.fromJson({'v': 1, 'history': []}).monthly, isEmpty);
      expect(const UserMemory().toJson().containsKey('monthly'), isFalse);
    });

    test('copyWith keeps and replaces monthly', () {
      final m = UserMemory(monthly: [stat('2026-01', 1)]);
      expect(m.copyWith(firstTimeDone: true).monthly, hasLength(1));
      expect(m.copyWith(monthly: const []).monthly, isEmpty);
    });
  });

  group('merge', () {
    test('same key keeps the one with more sets, no double counting', () {
      final out = mergeMemory(
        UserMemory(monthly: [stat('2026-01', 5)]),
        UserMemory(monthly: [stat('2026-01', 8), stat('2026-02', 1)]),
      );
      expect(out.monthly.map((s) => '${s.month}:${s.sets}'), [
        '2026-01:8',
        '2026-02:1',
      ]);
    });

    test('empty remote does not wipe local, and vice versa', () {
      final a = UserMemory(monthly: [stat('2026-01', 5)]);
      expect(mergeMemory(a, const UserMemory()).monthly, hasLength(1));
      expect(mergeMemory(const UserMemory(), a).monthly, hasLength(1));
      expect(
        mergeMemory(const UserMemory(), const UserMemory()).monthly,
        isEmpty,
      );
    });

    test(
      'months wholly before clearedAt are cleared, the current one kept',
      () {
        final cleared = DateTime(2026, 3, 15);
        final out = mergeMemory(
          UserMemory(clearedAt: cleared),
          UserMemory(
            monthly: [
              stat('2026-01', 1),
              stat('2026-02', 1),
              stat('2026-03', 1),
            ],
          ),
        );
        expect(out.monthly.map((s) => s.month), ['2026-03']);
      },
    );

    test('a month ending exactly at clearedAt is cleared', () {
      final out = mergeMemory(
        UserMemory(clearedAt: DateTime(2026, 3, 1)),
        UserMemory(monthly: [stat('2026-02', 1)]),
      );
      expect(out.monthly, isEmpty);
    });
  });

  group('GrowthProfile.describe', () {
    final now = DateTime(2026, 11, 26);
    final sets = [
      set(DateTime(2026, 11, 20), kg: 80),
      set(DateTime(2026, 11, 25), kg: 82.5),
    ];

    test('output is unchanged without monthly stats', () {
      expect(
        GrowthProfile.describe(sets, now, monthly: const []),
        GrowthProfile.describe(sets, now),
      );
      expect(GrowthProfile.describe(sets, now), isNot(contains('更早')));
    });

    test('adds one short earlier-records clause', () {
      final text = GrowthProfile.describe(
        sets,
        now,
        monthly: [
          MonthlyStat(
            exerciseCode: 'squat',
            exerciseName: '深蹲',
            month: '2026-01',
            sets: 10,
            minKg: 40,
            maxKg: 50,
            problems: const {'含胸': 4},
          ),
          MonthlyStat(
            exerciseCode: 'squat',
            exerciseName: '深蹲',
            month: '2026-04',
            sets: 20,
            minKg: 45,
            maxKg: 60,
            problems: const {'含胸': 1, '膝盖内扣': 2},
          ),
        ],
      );
      expect(
        text,
        contains('更早的记录（2026-01 至 2026-04）共 30 组，重量40到60公斤，出现过含胸 5 组、膝盖内扣 2 组'),
      );
      expect(
        text.startsWith(GrowthProfile.describe(sets, now).split('；').first),
        isTrue,
      );
    });

    test('fixed/improving judgement ignores monthly stats', () {
      final withProblem = [
        set(DateTime(2026, 11, 1), problems: {'含胸'}),
        for (var i = 2; i < 6; i++) set(DateTime(2026, 11, i)),
      ];
      final text = GrowthProfile.describe(
        withProblem,
        now,
        monthly: [
          MonthlyStat(
            exerciseCode: 'squat',
            exerciseName: '深蹲',
            month: '2026-01',
            sets: 5,
            problems: const {'含胸': 5},
          ),
        ],
      );
      expect(text, contains('含胸：1 组出现过'));
      expect(text, contains('已经改好了'));
    });
  });
}
