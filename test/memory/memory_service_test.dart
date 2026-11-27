import 'dart:async';

import 'package:flutter_lina/memory/memory_models.dart';
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late MemoryKeyValueStore kv;
  late DateTime now;

  MemoryService service({String user = 'u1', MemoryLimits? limits}) =>
      MemoryService(
        store: LocalMemoryStore(kv),
        userId: user,
        limits: limits ?? const MemoryLimits(),
        now: () => now,
      );

  SetHistory set(
    String code,
    DateTime date, {
    int n = 1,
    int reps = 12,
    double? kg,
    String? error,
    bool early = false,
  }) => SetHistory(
    date: date,
    exerciseCode: code,
    exerciseName: code,
    setIndex: n,
    reps: reps,
    targetReps: 12,
    weightKg: kg,
    mainError: error,
    errorCount: error == null ? 0 : 1,
    stoppedEarly: early,
  );

  setUp(() {
    kv = MemoryKeyValueStore();
    now = DateTime(2026, 11, 26, 20);
  });

  group('preferences', () {
    test('are remembered across a new service instance', () async {
      await service().addPreference('组中少说点');
      final s = await service().snapshot();
      expect(s.preferences, ['组中少说点']);
    });

    test('the same or overlapping preference is not stored twice', () async {
      final s = service();
      await s.addPreference('组中少说点');
      await s.addPreference('组中少说点');
      await s.addPreference('组中少说点吧'); // 旧规则下“少说点”也算重复，现在要够长才算
      final snap = await s.snapshot();
      expect(snap.preferences, hasLength(1));
    });

    test('a newer wording replaces the older overlapping one', () async {
      final s = service();
      // 新旧规则：较短的占较长的 70% 以上且不少于 4 字才算同一条
      // （原先任何包含关系都算，会把“少说点”和一整句话并成一条）。
      await s.addPreference('组中少说点');
      await s.addPreference('组中少说点吧');
      expect((await s.snapshot()).preferences, ['组中少说点吧']);
    });

    test('the oldest is dropped past the limit', () async {
      final s = service(limits: const MemoryLimits(maxPreferences: 2));
      await s.addPreference('偏好甲');
      await s.addPreference('偏好乙');
      await s.addPreference('偏好丙');
      expect((await s.snapshot()).preferences, ['偏好乙', '偏好丙']);
    });

    test('can be removed when the user changes his mind', () async {
      final s = service();
      await s.addPreference('组中少说点');
      await s.addPreference('多鼓励我');
      await s.removePreferenceContaining('少说');
      expect((await s.snapshot()).preferences, ['多鼓励我']);
    });

    test('blank input and over-long input are handled', () async {
      final s = service();
      await s.addPreference('   ');
      expect((await s.snapshot()).preferences, isEmpty);
      await s.addPreference('字' * 200);
      expect((await s.snapshot()).preferences.single.runes.length, 60);
    });
  });

  group('body status', () {
    test('is returned with how long ago it was said', () async {
      final s = service();
      await s.addBodyStatus('最近膝盖不舒服');
      now = now.add(const Duration(days: 3));
      expect((await s.snapshot()).bodyStatus, ['最近膝盖不舒服（3 天前）']);
    });

    test(
      'an old one is still given, marked with how long ago, so she can judge',
      () async {
        final s = service();
        await s.addBodyStatus('最近膝盖不舒服');
        now = now.add(const Duration(days: 31));
        expect((await s.snapshot()).bodyStatus.single, contains('最近膝盖不舒服'));
        expect((await s.snapshot()).bodyStatus.single, contains('前'));
      },
    );

    test(
      'a fresh mention renews an old one instead of duplicating it',
      () async {
        final s = service();
        await s.addBodyStatus('膝盖不舒服');
        now = now.add(const Duration(days: 20));
        await s.addBodyStatus('膝盖不舒服');
        now = now.add(const Duration(days: 20));
        expect((await s.snapshot()).bodyStatus, ['膝盖不舒服（2 周前）']);
      },
    );

    test('all of them are given to the coach', () async {
      final s = service();
      for (final t in ['腰酸', '肩膀紧', '手腕疼', '膝盖疼']) {
        await s.addBodyStatus(t);
      }
      expect((await s.snapshot()).bodyStatus, hasLength(4));
    });
  });

  group('summaries', () {
    test('all stored summaries go to the coach, oldest first', () async {
      final s = service();
      for (var i = 1; i <= 5; i++) {
        await s.addSummary('第$i次', MemorySource.training);
        now = now.add(const Duration(days: 1));
      }
      final sums = (await s.snapshot()).recentSummaries;
      expect(sums, hasLength(5));
      expect(sums.first, endsWith('第1次'));
      expect(sums.last, endsWith('第5次'));
    });

    test('are labelled with how long ago', () async {
      final s = service();
      await s.addSummary('上次夹胸最后一组塌腕明显', MemorySource.training);
      now = now.add(const Duration(days: 2));
      expect((await s.snapshot()).recentSummaries.single, '2 天前：上次夹胸最后一组塌腕明显');
    });
  });

  group('last time on an exercise', () {
    test('is empty with no history', () async {
      expect(
        (await service().snapshot(exerciseCode: 'pec')).lastTimeNote,
        isNull,
      );
    });

    test('summarises the most recent day for that exercise only', () async {
      final s = service();
      final d1 = DateTime(2026, 11, 20);
      final d2 = DateTime(2026, 11, 24);
      await s.recordSet(set('pec', d1, kg: 15, reps: 12));
      await s.recordSet(set('pec', d2, n: 1, kg: 17.5, reps: 12));
      await s.recordSet(set('pec', d2, n: 2, kg: 17.5, reps: 10, error: '塌腕'));
      await s.recordSet(set('squat', d2, kg: 40));
      final note = (await s.snapshot(exerciseCode: 'pec')).lastTimeNote!;
      expect(note, contains('2 天前'));
      expect(note, contains('重量17.5公斤'));
      expect(note, contains('做了2组，每组12、10次'));
      expect(note, contains('塌腕出现在1组'));
      expect(note, isNot(contains('40')));
      expect(note, isNot(contains('15公斤')), reason: '更早一天的不混进来');
    });

    test('mentions a set that was not finished', () async {
      final s = service();
      await s.recordSet(
        set('pec', DateTime(2026, 11, 25), reps: 8, early: true),
      );
      expect(
        (await s.snapshot(exerciseCode: 'pec')).lastTimeNote,
        contains('有一组没做完'),
      );
    });

    test('does not invent a weight that was never recorded', () async {
      final s = service();
      await s.recordSet(set('pec', DateTime(2026, 11, 25)));
      expect(
        (await s.snapshot(exerciseCode: 'pec')).lastTimeNote,
        isNot(contains('重量')),
      );
    });

    test('the history is capped', () async {
      final s = service(limits: const MemoryLimits(maxHistory: 3));
      for (var i = 0; i < 5; i++) {
        await s.recordSet(set('pec', DateTime(2026, 11, 20 + i), n: i + 1));
      }
      final m = await LocalMemoryStore(kv).load('u1');
      expect(m.history, hasLength(3));
      expect(m.history.first.setIndex, 3);
    });
  });

  group('first time', () {
    test('a brand new user is a first-time user', () async {
      expect((await service().snapshot()).firstTimeUser, isTrue);
    });

    test('not after any history or summary', () async {
      final s = service();
      await s.recordSet(set('pec', DateTime(2026, 11, 25)));
      expect((await s.snapshot()).firstTimeUser, isFalse);
    });

    test('not after the first-time guide was marked done', () async {
      final s = service();
      await s.markFirstTimeDone();
      expect((await s.snapshot()).firstTimeUser, isFalse);
    });
  });

  group('switch', () {
    test('is on by default', () async {
      expect(await service().isEnabled(), isTrue);
      expect((await service().snapshot()).enabled, isTrue);
    });

    test('old stored data without the field is treated as on', () async {
      kv.data['lina_memory_v1_u1'] = '{"preferences":[]}';
      expect(await service().isEnabled(), isTrue);
    });

    test('turning it off stops saving new things', () async {
      final s = service();
      await s.setEnabled(false);
      await s.addPreference('组中少说点');
      await s.addBodyStatus('膝盖疼');
      await s.addSummary('今天练了胸', MemorySource.training);
      await s.recordSet(set('pec', DateTime(2026, 11, 25)));
      await s.setEnabled(true);
      final snap = await s.snapshot(exerciseCode: 'pec');
      expect(snap.preferences, isEmpty);
      expect(snap.bodyStatus, isEmpty);
      expect(snap.recentSummaries, isEmpty);
      expect(snap.lastTimeNote, isNull);
    });

    test('turning it off hides what is already there from the coach', () async {
      final s = service();
      await s.addPreference('组中少说点');
      await s.setEnabled(false);
      final snap = await s.snapshot();
      expect(snap.enabled, isFalse);
      expect(snap.preferences, isEmpty);
    });

    test(
      'a user with memory off is not treated as a first-time user',
      () async {
        final s = service();
        await s.setEnabled(false);
        expect((await s.snapshot()).firstTimeUser, isFalse);
      },
    );

    test('turning it back on brings the old content back', () async {
      final s = service();
      await s.addPreference('组中少说点');
      await s.setEnabled(false);
      await s.setEnabled(true);
      expect((await s.snapshot()).preferences, ['组中少说点']);
    });

    test('the choice survives a restart', () async {
      await service().setEnabled(false);
      expect(await service().isEnabled(), isFalse);
    });

    test('clearing while off keeps it off', () async {
      final s = service();
      await s.addPreference('组中少说点');
      await s.setEnabled(false);
      await s.clear();
      expect(await service().isEnabled(), isFalse);
      await s.setEnabled(true);
      expect((await s.snapshot()).preferences, isEmpty);
    });

    test('clearing while on empties the content and stays on', () async {
      final s = service();
      await s.addPreference('组中少说点');
      await s.clear();
      expect(await service().isEnabled(), isTrue);
      expect((await service().snapshot()).preferences, isEmpty);
    });
  });

  group('entries the user can see and delete', () {
    test('lists preferences and body status, newest first', () async {
      final s = service();
      await s.addPreference('组中少说点');
      now = now.add(const Duration(days: 1));
      await s.addBodyStatus('最近膝盖不舒服');
      final list = await s.entries();
      expect(list.map((e) => e.text), ['最近膝盖不舒服', '组中少说点']);
      expect(list.first.kind, MemoryKind.bodyStatus);
    });

    test('an entry can be deleted without touching the others', () async {
      final s = service();
      await s.addPreference('组中少说点');
      await s.addPreference('多鼓励我');
      final target = (await s.entries()).firstWhere((e) => e.text == '多鼓励我');
      await s.removeEntry(target);
      expect((await s.entries()).map((e) => e.text), ['组中少说点']);
    });

    test(
      'deleting one does not remove a same-text entry of another kind',
      () async {
        final s = service();
        await s.addPreference('膝盖');
        await s.addBodyStatus('膝盖不舒服');
        final pref = (await s.entries()).firstWhere(
          (e) => e.kind == MemoryKind.preference,
        );
        await s.removeEntry(pref);
        expect((await s.entries()).single.kind, MemoryKind.bodyStatus);
      },
    );

    test('summaries and history are not shown as editable entries', () async {
      final s = service();
      await s.addSummary('今天练了胸', MemorySource.training);
      await s.recordSet(set('pec', DateTime(2026, 11, 25)));
      expect(await s.entries(), isEmpty);
    });

    test(
      'expired body status is still listed so the user can remove it',
      () async {
        final s = service();
        await s.addBodyStatus('最近膝盖不舒服');
        now = now.add(const Duration(days: 60));
        expect((await s.entries()).map((e) => e.text), ['最近膝盖不舒服']);
        expect(
          (await s.snapshot()).bodyStatus.single,
          contains('最近膝盖不舒服'),
          reason: '也给教练，带上多久以前，由她判断',
        );
      },
    );
  });

  group('growth profile reaches the coach', () {
    SetHistory h({Map<String, int> errors = const {}, String code = 'pec'}) =>
        SetHistory(
          date: now,
          exerciseCode: code,
          exerciseName: code == 'pec' ? '蝴蝶机夹胸' : '坐姿推胸',
          setIndex: 1,
          reps: 12,
          targetReps: 12,
          errors: errors,
        );

    Future<MemoryService> fiveExercises() async {
      final s = service();
      for (var i = 0; i < 5; i++) {
        await s.recordSet(set('ex$i', now.subtract(Duration(days: 5 - i))));
      }
      return s;
    }

    test('growth keeps only the most recent exercises', () async {
      final s = await fiveExercises();
      final snap = await s.snapshot();
      expect(snap.growth, hasLength(3));
      expect(snap.growth[0], startsWith('ex4'));
      expect(snap.growth[1], startsWith('ex3'));
      expect(snap.growth[2], startsWith('ex2'));
    });

    test('current exercise is not repeated in growth', () async {
      final s = service();
      await s.recordSet(h(code: 'pec', errors: {'塌腕': 2}));
      await s.recordSet(h(code: 'press'));
      final snap = await s.snapshot(exerciseCode: 'pec');
      expect(snap.growth, hasLength(1));
      expect(snap.growth.single, startsWith('坐姿推胸'));
      expect(snap.thisExerciseGrowth, contains('塌腕'));
    });

    test('current exercise is excluded before taking the recent N', () async {
      final s = await fiveExercises();
      final snap = await s.snapshot(exerciseCode: 'ex4');
      expect(snap.growth, hasLength(3));
      expect(snap.growth[0], startsWith('ex3'));
      expect(snap.growth.any((g) => g.startsWith('ex4')), isFalse);
      expect(snap.thisExerciseGrowth, startsWith('ex4'));
    });

    test('fewer exercises than the limit are all kept', () async {
      final s = service();
      await s.recordSet(h(code: 'pec'));
      await s.recordSet(h(code: 'press'));
      expect((await s.snapshot()).growth, hasLength(2));
    });

    test('with memory off, nothing', () async {
      final s = service();
      await s.recordSet(h());
      await s.setEnabled(false);
      expect((await s.snapshot(exerciseCode: 'pec')).growth, isEmpty);
    });
  });

  group('storage', () {
    test('users are isolated from each other', () async {
      await service(user: 'a').addPreference('组中少说点');
      expect((await service(user: 'b').snapshot()).preferences, isEmpty);
    });

    test('no user id means nothing is stored', () async {
      await service(user: '').addPreference('组中少说点');
      expect(kv.data, isEmpty);
    });

    test('corrupted storage is treated as empty instead of crashing', () async {
      kv.data['lina_memory_v1_u1'] = '{not json';
      final snap = await service().snapshot();
      expect(snap.preferences, isEmpty);
      expect(snap.firstTimeUser, isTrue);
    });

    test(
      'bad entries inside valid storage are skipped, good ones kept',
      () async {
        kv.data['lina_memory_v1_u1'] =
            '{"preferences":[{"text":"好的","at":"2026-11-25T10:00:00"},{"text":"","at":"x"},5]}';
        expect((await service().snapshot()).preferences, ['好的']);
      },
    );

    test('clear forgets everything', () async {
      final s = service();
      await s.addPreference('组中少说点');
      await s.clear();
      expect((await service().snapshot()).preferences, isEmpty);
    });
  });

  group('serialized writes', () {
    test('concurrent writes do not lose each other', () async {
      final s = service();
      await Future.wait([
        s.addPreference('偏好甲'),
        s.addPreference('偏好乙'),
        s.addBodyStatus('膝盖不舒服'),
        s.addSummary('练了深蹲', MemorySource.training),
        s.recordSet(set('squat', now)),
      ]);
      final m = await LocalMemoryStore(kv).load('u1');
      expect(m.preferences.map((n) => n.text), ['偏好甲', '偏好乙']);
      expect(m.bodyStatus, hasLength(1));
      expect(m.summaries, hasLength(1));
      expect(m.history, hasLength(1));
    });

    test('concurrent cold loads share a single read', () async {
      final store = _SlowStore(LocalMemoryStore(kv));
      final s = MemoryService(store: store, userId: 'u1', now: () => now);
      await Future.wait([s.isEnabled(), s.entries(), s.snapshot()]);
      expect(store.loads, 1);
    });

    test('invalidate does not drop a write that is still in flight', () async {
      final store = _SlowStore(LocalMemoryStore(kv));
      final s = MemoryService(store: store, userId: 'u1', now: () => now);
      await s.addPreference('偏好甲');
      store.saveGate = Completer<void>();
      final pending = s.addPreference('偏好乙'); // 写入卡在存储里
      await Future<void>.delayed(Duration.zero);
      s.invalidate();
      store.saveGate!.complete();
      await pending;
      expect((await s.snapshot()).preferences, [
        '偏好甲',
        '偏好乙',
      ], reason: '失效后重新读取必须看得到刚完成的写入');
    });

    test('a failed save does not leave a cache newer than the store', () async {
      final store = _SlowStore(LocalMemoryStore(kv));
      final s = MemoryService(store: store, userId: 'u1', now: () => now);
      store.failSave = true;
      await expectLater(s.addPreference('偏好甲'), throwsStateError);
      store.failSave = false;
      expect((await s.snapshot()).preferences, isEmpty);
      await s.addPreference('偏好乙'); // 队列没有被失败卡死
      expect((await s.snapshot()).preferences, ['偏好乙']);
    });
  });

  group('similar text', () {
    test('a short text does not match a long one', () {
      expect(memoryTextSimilar('膝盖', '膝盖不舒服，不能深蹲'), isFalse);
      expect(memoryTextSimilar('少说点', '组中少说点，多鼓励我'), isFalse);
    });

    test('equal after normalizing, or close in length and contained', () {
      expect(memoryTextSimilar(' Ab  Cd ', 'ab cd'), isTrue);
      expect(memoryTextSimilar('组中少说点', '组中少说点吧'), isTrue);
    });

    test('removePreferenceContaining ignores a too-short keyword', () async {
      final s = service();
      await s.addPreference('组中少说点');
      await s.addPreference('多鼓励我');
      await s.removePreferenceContaining('');
      await s.removePreferenceContaining('说');
      expect((await s.snapshot()).preferences, hasLength(2));
    });
  });
}

/// 可控的存储：统计读次数，能卡住或让写入失败。
class _SlowStore implements MemoryStore {
  _SlowStore(this.inner);
  final MemoryStore inner;
  int loads = 0;
  Completer<void>? saveGate;
  bool failSave = false;

  @override
  Future<UserMemory> load(String userId) async {
    loads++;
    await Future<void>.delayed(Duration.zero);
    return inner.load(userId);
  }

  @override
  Future<void> save(String userId, UserMemory memory) async {
    if (saveGate != null) await saveGate!.future;
    if (failSave) throw StateError('disk full');
    await inner.save(userId, memory);
  }

  @override
  Future<void> clear(String userId) => inner.clear(userId);
}
