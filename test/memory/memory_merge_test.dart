import 'package:flutter_lina/memory/memory_merge.dart';
import 'package:flutter_lina/memory/memory_models.dart';
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_test/flutter_test.dart';

final now = DateTime(2026, 11, 26, 20);
DateTime d(int daysAgo) => now.subtract(Duration(days: daysAgo));

MemoryNote note(String t, int daysAgo, [MemorySource? s]) =>
    MemoryNote(text: t, at: d(daysAgo), source: s);

UserMemory merge(UserMemory a, UserMemory b, {MemoryLimits? limits}) =>
    mergeMemory(a, b, limits: limits ?? const MemoryLimits(), now: now);

SetHistory set(String code, int daysAgo, {int n = 1, int reps = 12}) =>
    SetHistory(
      date: d(daysAgo),
      exerciseCode: code,
      exerciseName: code,
      setIndex: n,
      reps: reps,
      targetReps: 12,
    );

void main() {
  group('notes', () {
    test('both sides are kept', () {
      final r = merge(
        UserMemory(preferences: [note('组中少说点', 3)]),
        UserMemory(preferences: [note('多鼓励我', 1)]),
      );
      expect(r.preferences.map((n) => n.text), ['组中少说点', '多鼓励我']);
    });

    test('the same note on both sides appears once, newest time kept', () {
      final r = merge(
        UserMemory(preferences: [note('组中少说点', 5)]),
        UserMemory(preferences: [note('组中少说点', 1)]),
      );
      expect(r.preferences, hasLength(1));
      expect(r.preferences.single.at, d(1));
    });

    test(
      'overlapping wording counts as the same note and the newer wording wins',
      () {
        final r = merge(
          UserMemory(preferences: [note('组中少说点', 5)]),
          UserMemory(preferences: [note('组中少说点吧', 1)]),
        );
        expect(r.preferences.map((n) => n.text), ['组中少说点吧']);
      },
    );

    test('preferences and body status are kept apart', () {
      final r = merge(
        UserMemory(preferences: [note('膝盖', 2)]),
        UserMemory(bodyStatus: [note('膝盖不舒服', 1)]),
      );
      expect(r.preferences, hasLength(1));
      expect(r.bodyStatus, hasLength(1));
    });

    test('the oldest are dropped past the limit', () {
      final r = merge(
        UserMemory(preferences: [note('甲', 4), note('乙', 3)]),
        UserMemory(preferences: [note('丙', 2), note('丁', 1)]),
        limits: const MemoryLimits(maxPreferences: 2),
      );
      expect(r.preferences.map((n) => n.text), ['丙', '丁']);
    });

    test('merging with an empty side changes nothing', () {
      final a = UserMemory(preferences: [note('组中少说点', 1)]);
      expect(merge(a, const UserMemory()).preferences.single.text, '组中少说点');
      expect(merge(const UserMemory(), a).preferences.single.text, '组中少说点');
    });
  });

  group('deletions are not undone by the other side', () {
    test(
      'a note deleted locally stays deleted when the server still has it',
      () {
        final r = merge(
          UserMemory(
            tombstones: [
              Tombstone(kind: 'preference', text: '组中少说点', deletedAt: d(1)),
            ],
          ),
          UserMemory(preferences: [note('组中少说点', 3)]),
        );
        expect(r.preferences, isEmpty);
      },
    );

    test('a note deleted on the server stays deleted locally', () {
      final r = merge(
        UserMemory(preferences: [note('组中少说点', 3)]),
        UserMemory(
          tombstones: [
            Tombstone(kind: 'preference', text: '组中少说点', deletedAt: d(1)),
          ],
        ),
      );
      expect(r.preferences, isEmpty);
    });

    test('saying it again after deleting brings it back', () {
      final r = merge(
        UserMemory(preferences: [note('组中少说点', 0)]), // 删除之后又说了一遍
        UserMemory(
          tombstones: [
            Tombstone(kind: 'preference', text: '组中少说点', deletedAt: d(2)),
          ],
        ),
      );
      expect(r.preferences.single.text, '组中少说点');
    });

    test('a tombstone of one kind does not delete the other kind', () {
      final r = merge(
        UserMemory(bodyStatus: [note('膝盖不舒服', 3)]),
        UserMemory(
          tombstones: [
            Tombstone(kind: 'preference', text: '膝盖不舒服', deletedAt: d(1)),
          ],
        ),
      );
      expect(r.bodyStatus, hasLength(1));
    });

    test('tombstones are combined and old ones are dropped', () {
      final r = merge(
        UserMemory(
          tombstones: [
            Tombstone(kind: 'preference', text: '甲', deletedAt: d(1)),
          ],
        ),
        UserMemory(
          tombstones: [
            Tombstone(kind: 'preference', text: '乙', deletedAt: d(2)),
            Tombstone(kind: 'preference', text: '陈旧', deletedAt: d(200)),
          ],
        ),
      );
      expect(r.tombstones.map((t) => t.text), ['乙', '甲']);
    });
  });

  group('the switch', () {
    test('the more recent change wins, even if it is "off"', () {
      final r = merge(
        UserMemory(enabled: true, enabledAt: d(5)),
        UserMemory(enabled: false, enabledAt: d(1)),
      );
      expect(r.enabled, isFalse);
    });

    test('a recent local "off" is not overridden by an older server "on"', () {
      final r = merge(
        UserMemory(enabled: false, enabledAt: d(1)),
        UserMemory(enabled: true, enabledAt: d(5)),
      );
      expect(r.enabled, isFalse);
    });

    test('a switch that was only changed on one side counts', () {
      final r = merge(
        const UserMemory(),
        UserMemory(enabled: false, enabledAt: d(1)),
      );
      expect(r.enabled, isFalse);
    });

    test('never changed on either side stays on', () {
      expect(merge(const UserMemory(), const UserMemory()).enabled, isTrue);
    });

    test(
      'an old data record without a time never turns memory off by itself',
      () {
        final r = merge(
          const UserMemory(enabled: true),
          const UserMemory(enabled: true),
        );
        expect(r.enabled, isTrue);
      },
    );
  });

  group('history and summaries', () {
    test('are combined without duplicates and in time order', () {
      final a = set('pec', 3);
      final r = merge(
        UserMemory(history: [a, set('pec', 1)]),
        UserMemory(history: [a, set('squat', 2)]),
      );
      expect(r.history, hasLength(3));
      expect(r.history.map((h) => h.date), [d(3), d(2), d(1)]);
    });

    test('summaries are deduplicated', () {
      final s = SessionSummary(
        text: '练了胸',
        at: d(1),
        source: MemorySource.training,
      );
      final r = merge(UserMemory(summaries: [s]), UserMemory(summaries: [s]));
      expect(r.summaries, hasLength(1));
    });

    test('the caps apply after merging', () {
      final r = merge(
        UserMemory(history: [set('a', 5), set('a', 4)]),
        UserMemory(history: [set('a', 3), set('a', 2)]),
        limits: const MemoryLimits(maxHistory: 3),
      );
      expect(r.history, hasLength(3));
      expect(r.history.first.date, d(4));
    });
  });

  group('clearing everything', () {
    test(
      'summaries and history older than the clear time do not come back',
      () {
        final r = merge(
          UserMemory(clearedAt: d(1)),
          UserMemory(
            summaries: [
              SessionSummary(text: '旧', at: d(3), source: MemorySource.chat),
            ],
            history: [set('pec', 3)],
          ),
        );
        expect(r.summaries, isEmpty);
        expect(r.history, isEmpty);
      },
    );

    test('what was done after the clear is kept', () {
      final r = merge(
        UserMemory(clearedAt: d(2), history: [set('pec', 1)]),
        UserMemory(history: [set('pec', 5)]),
      );
      expect(r.history.map((h) => h.date), [d(1)]);
    });

    test('the later clear time wins and is kept', () {
      final r = merge(UserMemory(clearedAt: d(5)), UserMemory(clearedAt: d(2)));
      expect(r.clearedAt, d(2));
    });

    test('nothing is dropped when nobody ever cleared', () {
      final r = merge(UserMemory(history: [set('pec', 9)]), const UserMemory());
      expect(r.history, hasLength(1));
    });

    test('the clear time survives a round trip through json', () {
      final m = UserMemory(clearedAt: DateTime(2026, 11, 25, 10));
      expect(UserMemory.fromJson(m.toJson()).clearedAt, m.clearedAt);
    });
  });

  test('first-time done on either side counts', () {
    expect(
      merge(
        const UserMemory(firstTimeDone: true),
        const UserMemory(),
      ).firstTimeDone,
      isTrue,
    );
    expect(
      merge(const UserMemory(), const UserMemory()).firstTimeDone,
      isFalse,
    );
  });

  test('merging is stable: merging the result again changes nothing', () {
    final a = UserMemory(
      preferences: [note('组中少说点', 3)],
      bodyStatus: [note('膝盖不舒服', 2)],
      history: [set('pec', 1)],
      tombstones: [Tombstone(kind: 'preference', text: '旧', deletedAt: d(1))],
    );
    final b = UserMemory(
      preferences: [note('多鼓励我', 1)],
      summaries: [
        SessionSummary(text: '练了胸', at: d(1), source: MemorySource.chat),
      ],
    );
    final once = merge(a, b);
    final twice = merge(once, b);
    expect(twice.toJson(), once.toJson());
  });

  test('the order of the two sides does not matter', () {
    final a = UserMemory(
      preferences: [note('组中少说点', 3)],
      enabled: false,
      enabledAt: d(1),
    );
    final b = UserMemory(preferences: [note('多鼓励我', 1)]);
    expect(merge(a, b).toJson(), merge(b, a).toJson());
  });

  group('time zones', () {
    test('serialised times are UTC and round-trip to the same instant', () {
      final at = DateTime(2026, 11, 25, 20, 30); // 本地时间
      final m = UserMemory(
        preferences: [MemoryNote(text: '甲', at: at)],
      );
      final json = m.toJson();
      final written = (json['preferences'] as List).single['at'] as String;
      expect(written.endsWith('Z'), isTrue);
      final back = UserMemory.fromJson(json).preferences.single.at;
      expect(back.isAtSameMomentAs(at), isTrue);
      expect(back.isUtc, isFalse, reason: '读回来是本地时间，按用户时区算今天昨天');
    });

    test(
      'the same instant written in UTC and in local time merges as one entry',
      () {
        final local = DateTime(2026, 11, 25, 20, 30);
        final a = UserMemory(
          history: [
            SetHistory(
              date: local,
              exerciseCode: 'pec',
              exerciseName: 'pec',
              setIndex: 1,
              reps: 12,
              targetReps: 12,
            ),
          ],
        );
        final b = UserMemory(
          history: [
            SetHistory(
              date: local.toUtc(),
              exerciseCode: 'pec',
              exerciseName: 'pec',
              setIndex: 1,
              reps: 12,
              targetReps: 12,
            ),
          ],
        );
        expect(mergeMemory(a, b, now: local).history, hasLength(1));
      },
    );
  });

  test('a short tombstone does not erase a long entry', () {
    final a = UserMemory(
      bodyStatus: [note('膝盖不舒服，不能深蹲，也不能跑步', 3)],
      tombstones: [Tombstone(kind: 'body', text: '膝盖', deletedAt: d(1))],
    );
    final m = merge(a, const UserMemory());
    expect(m.bodyStatus, hasLength(1));
  });

  test('a tombstone of close text still removes the entry', () {
    final a = UserMemory(
      preferences: [note('组中少说点', 3)],
      tombstones: [
        Tombstone(kind: 'preference', text: '组中少说点吧', deletedAt: d(1)),
      ],
    );
    expect(merge(a, const UserMemory()).preferences, isEmpty);
  });
}
