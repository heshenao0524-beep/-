import 'dart:async';

import 'package:flutter_lina/memory/memory_models.dart';
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/memory/synced_memory_store.dart';
import 'package:flutter_test/flutter_test.dart';

/// 可控的“服务端”：能设置成不可用、可以让请求卡住。
class FakeRemote implements MemoryStore {
  UserMemory data = const UserMemory();
  bool down = false;
  Completer<void>? gate;
  int loads = 0, saves = 0;

  @override
  Future<UserMemory> load(String userId) async {
    loads++;
    if (gate != null) await gate!.future;
    if (down) throw StateError('404');
    return data;
  }

  @override
  Future<void> save(String userId, UserMemory memory) async {
    saves++;
    if (down) throw StateError('404');
    data = memory;
  }

  @override
  Future<void> clear(String userId) async {
    if (down) throw StateError('404');
    data = const UserMemory();
  }
}

DateTime clockNow = DateTime(2026, 11, 26, 20);
DateTime now() => clockNow;

MemoryNote note(String t, int daysAgo) => MemoryNote(
  text: t,
  at: now().subtract(Duration(days: daysAgo)),
);

Future<void> settle() async {
  for (var i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late LocalMemoryStore local;
  late FakeRemote remote;
  late SyncedMemoryStore store;
  late List<UserMemory> notified;

  setUp(() {
    clockNow = DateTime(2026, 11, 26, 20);
    local = LocalMemoryStore(MemoryKeyValueStore());
    remote = FakeRemote();
    notified = [];
    store = SyncedMemoryStore(
      local: local,
      remote: remote,
      now: now,
      onSynced: (u, m) => notified.add(m),
    );
  });

  test(
    'a write is available locally at once and pushed to the server',
    () async {
      await store.save('u1', UserMemory(preferences: [note('组中少说点', 1)]));
      expect((await local.load('u1')).preferences, hasLength(1));
      await settle();
      expect(remote.data.preferences.single.text, '组中少说点');
      expect(store.hasPendingPush, isFalse);
    },
  );

  test(
    'a read returns the local copy without waiting for the server',
    () async {
      await local.save('u1', UserMemory(preferences: [note('组中少说点', 1)]));
      remote.gate = Completer<void>(); // 服务端卡住
      final m = await store
          .load('u1')
          .timeout(const Duration(milliseconds: 200));
      expect(m.preferences.single.text, '组中少说点');
      remote.gate!.complete();
      await settle();
    },
  );

  test('what the server has is merged into local on a read', () async {
    remote.data = UserMemory(bodyStatus: [note('最近膝盖不舒服', 2)]);
    await store.load('u1'); // 触发后台同步
    await settle();
    expect((await local.load('u1')).bodyStatus.single.text, '最近膝盖不舒服');
    expect(notified, hasLength(1), reason: '本地变了要通知页面刷新');
  });

  test('two devices both keep what the other wrote', () async {
    // 手机 A 写了偏好；手机 B（服务端上）写了近况。
    await store.save('u1', UserMemory(preferences: [note('组中少说点', 1)]));
    await settle();
    remote.data = UserMemory(
      preferences: remote.data.preferences,
      bodyStatus: [note('最近肩膀酸', 0)],
    );
    clockNow = clockNow.add(const Duration(minutes: 5));
    await store.syncNow('u1');
    final merged = await local.load('u1');
    expect(merged.preferences.single.text, '组中少说点');
    expect(merged.bodyStatus.single.text, '最近肩膀酸');
    expect(remote.data.bodyStatus, hasLength(1));
  });

  group('when the server is not there', () {
    setUp(() => remote.down = true);

    test('reads and writes still work locally and nothing throws', () async {
      await store.save('u1', UserMemory(preferences: [note('组中少说点', 1)]));
      await settle();
      expect((await store.load('u1')).preferences, hasLength(1));
      expect(store.remoteUnavailable, isTrue);
      expect(store.hasPendingPush, isTrue, reason: '还有没推上去的改动');
    });

    test('it catches up once the server comes back', () async {
      await store.save('u1', UserMemory(preferences: [note('组中少说点', 1)]));
      await settle();
      expect(remote.data.preferences, isEmpty);
      remote.down = false;
      clockNow = clockNow.add(const Duration(minutes: 5));
      await store.syncNow('u1');
      expect(remote.data.preferences.single.text, '组中少说点');
      expect(store.hasPendingPush, isFalse);
      expect(store.remoteUnavailable, isFalse);
    });

    test('a failed sync does not damage the local copy', () async {
      await local.save('u1', UserMemory(preferences: [note('组中少说点', 1)]));
      await store.syncNow('u1');
      expect((await local.load('u1')).preferences.single.text, '组中少说点');
    });
  });

  group('not hammering the server', () {
    test('reads close together sync only once', () async {
      await store.load('u1');
      await settle();
      final first = remote.loads;
      await store.load('u1');
      await store.load('u1');
      await settle();
      expect(remote.loads, first);
    });

    test('a read after the interval syncs again', () async {
      await store.load('u1');
      await settle();
      final first = remote.loads;
      clockNow = clockNow.add(const Duration(seconds: 31));
      await store.load('u1');
      await settle();
      expect(remote.loads, first + 1);
    });

    test('a write syncs right away even inside the interval', () async {
      await store.load('u1');
      await settle();
      await store.save('u1', UserMemory(preferences: [note('组中少说点', 1)]));
      await settle();
      expect(remote.data.preferences, hasLength(1));
    });

    test('only one sync runs at a time', () async {
      remote.gate = Completer<void>();
      unawaited(store.save('u1', UserMemory(preferences: [note('甲', 1)])));
      await settle();
      unawaited(store.save('u1', UserMemory(preferences: [note('乙', 1)])));
      await settle();
      expect(remote.loads, 1, reason: '前一次还没完，不再发起新的');
      remote.gate!.complete();
      await settle();
    });

    test('an unchanged result is not pushed again', () async {
      await store.save('u1', UserMemory(preferences: [note('组中少说点', 1)]));
      await settle();
      final saves = remote.saves;
      clockNow = clockNow.add(const Duration(minutes: 5));
      await store.syncNow('u1');
      expect(remote.saves, saves, reason: '两边已经一样，不用再写');
    });
  });

  test('deleting an entry here is not undone by the server copy', () async {
    final n = note('组中少说点', 3);
    remote.data = UserMemory(preferences: [n]);
    await local.save('u1', UserMemory(preferences: [n]));
    // 本地删除并留下墓碑。
    await store.save(
      'u1',
      UserMemory(
        tombstones: [
          Tombstone(kind: 'preference', text: '组中少说点', deletedAt: now()),
        ],
      ),
    );
    await settle();
    expect((await local.load('u1')).preferences, isEmpty);
    expect(remote.data.preferences, isEmpty, reason: '服务端那份也被删掉');
  });

  test('clearing everything here also empties what the server had', () async {
    final h = SetHistory(
      date: now().subtract(const Duration(days: 1)),
      exerciseCode: 'pec',
      exerciseName: 'pec',
      setIndex: 1,
      reps: 12,
      targetReps: 12,
    );
    final full = UserMemory(
      preferences: [note('组中少说点', 2)],
      bodyStatus: [note('膝盖不舒服', 2)],
      summaries: [
        SessionSummary(
          text: '练了胸',
          at: now().subtract(const Duration(days: 1)),
          source: MemorySource.training,
        ),
      ],
      history: [h],
    );
    remote.data = full;
    await local.save('u1', full);
    final svc = MemoryService(store: store, userId: 'u1', now: now);
    await svc.clear();
    await settle();
    clockNow = clockNow.add(const Duration(minutes: 5));
    await store.syncNow('u1');
    final after = await local.load('u1');
    expect(after.preferences, isEmpty);
    expect(after.bodyStatus, isEmpty);
    expect(after.summaries, isEmpty, reason: '摘要也要清掉，不能从服务端回来');
    expect(after.history, isEmpty, reason: '历史也要清掉，不能从服务端回来');
    expect(remote.data.history, isEmpty);
  });

  test('turning memory off here wins over an older server "on"', () async {
    remote.data = UserMemory(
      enabled: true,
      enabledAt: now().subtract(const Duration(days: 5)),
    );
    await store.save('u1', UserMemory(enabled: false, enabledAt: now()));
    await settle();
    expect(remote.data.enabled, isFalse);
    expect((await local.load('u1')).enabled, isFalse);
  });

  test('no user id means no syncing at all', () async {
    await store.load('');
    await store.syncNow('');
    expect(remote.loads, 0);
  });

  test('users are kept apart', () async {
    await store.save('a', UserMemory(preferences: [note('甲', 1)]));
    await settle();
    expect((await local.load('b')).preferences, isEmpty);
  });

  group('races', () {
    test(
      'a local write during the network round trip is not overwritten',
      () async {
        remote.data = UserMemory(bodyStatus: [note('最近膝盖不舒服', 2)]);
        remote.gate = Completer<void>();
        final syncing = store.syncNow('u1'); // 卡在 remote.load
        await settle();
        // 同步期间用户写了一条偏好（直接写本地，模拟另一条写入路径）。
        await local.save('u1', UserMemory(preferences: [note('组中少说点', 0)]));
        remote.gate!.complete();
        await syncing;
        await settle();
        final m = await local.load('u1');
        expect(m.preferences.single.text, '组中少说点', reason: '新写入不能被旧快照覆盖');
        expect(m.bodyStatus.single.text, '最近膝盖不舒服');
        expect(remote.data.preferences.single.text, '组中少说点');
      },
    );

    test(
      'a save during a sync stays pending and is pushed in another round',
      () async {
        remote.gate = Completer<void>();
        final syncing = store.syncNow('u1');
        await settle();
        await store.save('u1', UserMemory(preferences: [note('组中少说点', 0)]));
        expect(store.hasPendingPush, isTrue);
        remote.gate!.complete();
        await syncing;
        await settle();
        expect(remote.data.preferences.single.text, '组中少说点');
        expect(store.hasPendingPush, isFalse);
      },
    );

    test('a forced request during a sync is not dropped', () async {
      remote.gate = Completer<void>();
      final first = store.syncNow('u1');
      await settle();
      final loadsBefore = remote.loads;
      final second = store.syncNow('u1');
      remote.gate!.complete();
      await Future.wait([first, second]);
      expect(remote.loads, greaterThan(loadsBefore), reason: '要补一轮');
    });

    test(
      'a local storage error is not reported as remote unavailable',
      () async {
        final bad = _FailingLocal(local);
        final s = SyncedMemoryStore(local: bad, remote: remote, now: now);
        bad.failLoad = true;
        await expectLater(s.syncNow('u1'), throwsStateError);
        expect(s.remoteUnavailable, isFalse);
      },
    );

    test('a failing local save during a background sync is surfaced', () async {
      final bad = _FailingLocal(local);
      final s = SyncedMemoryStore(local: bad, remote: remote, now: now);
      remote.data = UserMemory(bodyStatus: [note('最近膝盖不舒服', 2)]);
      final errors = <Object>[];
      await runZonedGuarded(() async {
        await s.load('u1'); // 本地读成功，后台同步里本地写失败
        bad.failSave = true;
        await settle();
      }, (e, _) => errors.add(e));
      expect(errors, isNotEmpty);
      expect(s.remoteUnavailable, isFalse);
    });
  });
}

class _FailingLocal implements MemoryStore {
  _FailingLocal(this.inner);
  final MemoryStore inner;
  bool failLoad = false, failSave = false;

  @override
  Future<UserMemory> load(String userId) async {
    if (failLoad) throw StateError('local load');
    return inner.load(userId);
  }

  @override
  Future<void> save(String userId, UserMemory memory) async {
    if (failSave) throw StateError('local save');
    await inner.save(userId, memory);
  }

  @override
  Future<void> clear(String userId) => inner.clear(userId);
}
