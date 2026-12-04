import 'dart:io';
import 'package:flutter_lina/coach/training_journal.dart';
import 'package:flutter_lina/api/v1/session_v1_api.dart';
import 'package:flutter_lina/coach/session_flow.dart';
import 'package:flutter_lina/coach/session_plan.dart';
import 'package:flutter_lina/coach/session_snapshot_store.dart';
import 'package:flutter_lina/coach/session_sync.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/models/v1/session_snapshot.dart';
import 'package:flutter_test/flutter_test.dart';

/// 内存键值存储：不碰 SharedPreferences。
class FakeKV implements KeyValueStore {
  final map = <String, String>{};

  @override
  Future<String?> read(String key) async => map[key];

  @override
  Future<void> write(String key, String value) async => map[key] = value;

  @override
  Future<void> delete(String key) async => map.remove(key);
}

/// 会话接口替身：记录调用，可注入失败。
class FakeSessionApi implements SessionV1Api {
  @override
  Future<bool> supportsRecordReplay() async => true;
  @override
  Future<Map<String, dynamic>> readRecordReport(String id) async => {};
  String startId = 'srv-1';
  bool failStart = false;
  bool failSnapshot = false;
  bool failEnd = false;
  final snapshots = <SessionSnapshot>[];
  final events = <Map<String, Object?>>[];
  final ended = <Map<String, Object?>>[];
  int startCalls = 0;

  @override
  Future<Map<String, dynamic>> start({Map<String, Object?>? data}) async {
    startCalls++;
    if (failStart) throw StateError('后端未就绪');
    return {'session_id': startId};
  }

  @override
  Future<void> saveSnapshot(SessionSnapshot snapshot) async {
    if (failSnapshot) throw StateError('断网');
    snapshots.add(snapshot);
  }

  @override
  Future<SessionSnapshot?> recover() async => null;

  @override
  Future<void> sendEvent(Map<String, Object?> event) async => events.add(event);

  @override
  Future<Map<String, dynamic>> end({Map<String, Object?>? data}) async {
    if (failEnd) throw StateError('断网');
    ended.add(data ?? {});
    return {};
  }
}

/// 等异步落盘 / 上报跑完。
Future<void> settle() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

const _squat = PlannedExercise(name: '深蹲', code: 'squat', sets: 2);
const _lunge = PlannedExercise(name: '箭步蹲', code: 'lunge', sets: 1);

void main() {
  late Directory dir;
  late TrainingJournal journal;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lumi-record-test-');
    journal = TrainingJournal(root: () async => dir);
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  group('快照序列化', () {
    test('toJson / fromJson 往返一致，字段与契约一一对应', () {
      const snapshot = SessionSnapshot(
        sessionId: 's-1',
        currentActionIndex: 2,
        currentSet: 3,
        currentRep: 8,
        consecutiveErrors: 4,
        actualWeights: {'squat': 40.0, 'lunge': 12.5},
        status: 'guiding',
      );
      final json = snapshot.toJson();
      expect(
        json.keys,
        containsAll([
          'session_id',
          'current_action_index',
          'current_set',
          'current_rep',
          'consecutive_errors',
          'actual_weights',
          'status',
        ]),
      );
      final back = SessionSnapshot.fromJson(json);
      expect(back.sessionId, 's-1');
      expect(back.currentActionIndex, 2);
      expect(back.currentSet, 3);
      expect(back.currentRep, 8);
      expect(back.consecutiveErrors, 4);
      expect(back.actualWeights, {'squat': 40.0, 'lunge': 12.5});
      expect(back.status, 'guiding');
    });

    test('脏数据容错：字符串数字能解析，解析不了的重量丢弃', () {
      final snapshot = SessionSnapshot.fromJson({
        'session_id': 's-2',
        'current_rep': '5',
        'actual_weights': {'squat': '40', 'bad': 'abc'},
      });
      expect(snapshot.currentRep, 5);
      expect(snapshot.actualWeights, {'squat': 40.0});
    });

    test('状态字段用 8 状态名小写', () {
      expect(sessionStatusName(TrainingState.guiding), 'guiding');
      expect(sessionStatusName(TrainingState.resting), 'resting');
      expect(sessionStatusName(TrainingState.completed), 'completed');
      expect(sessionStatusName(TrainingState.forcedPause), 'forcedpause');
    });
  });

  group('本地存储', () {
    test('save / load / clear 按用户隔离', () async {
      final store = SessionSnapshotStore(FakeKV());
      const snapshot = SessionSnapshot(sessionId: 's-1', status: 'guiding');
      await store.save('u1', snapshot);
      expect((await store.load('u1'))?.sessionId, 's-1');
      expect(await store.load('u2'), isNull, reason: '换账号不串');
      await store.clear('u1');
      expect(await store.load('u1'), isNull);
    });

    test('记下保存时间；旧版本没有时间返回 null；clear 一起清', () async {
      final kv = FakeKV();
      final store = SessionSnapshotStore(kv);
      expect(await store.savedAt('u1'), isNull);
      final before = DateTime.now();
      await store.save('u1', const SessionSnapshot(sessionId: 's'));
      final at = await store.savedAt('u1');
      expect(at, isNotNull);
      expect(
        at!.isBefore(before.subtract(const Duration(seconds: 1))),
        isFalse,
      );
      await store.clear('u1');
      expect(await store.savedAt('u1'), isNull);
      expect(kv.map, isEmpty);
    });

    test('未登录不落盘；存储损坏返回 null 不抛', () async {
      final kv = FakeKV();
      final store = SessionSnapshotStore(kv);
      await store.save('', const SessionSnapshot(sessionId: 'x'));
      expect(kv.map, isEmpty);
      kv.map['lina_session_snapshot_v1_u1'] = '{broken';
      expect(await store.load('u1'), isNull);
    });
  });

  group('恢复判断', () {
    test('什么都没做的残留不问：不在第一个动作、第一组、也没数过次数', () {
      expect(
        snapshotHasProgress(const SessionSnapshot(sessionId: 's')),
        isFalse,
      );
      expect(
        snapshotHasProgress(
          const SessionSnapshot(sessionId: 's', currentSet: 1),
        ),
        isFalse,
        reason: '在第 1 组、还没数',
      );
      expect(
        snapshotHasProgress(
          const SessionSnapshot(sessionId: 's', currentActionIndex: 1),
        ),
        isTrue,
      );
      expect(
        snapshotHasProgress(
          const SessionSnapshot(sessionId: 's', currentSet: 2),
        ),
        isTrue,
      );
      expect(
        snapshotHasProgress(
          const SessionSnapshot(sessionId: 's', currentRep: 3),
        ),
        isTrue,
      );
    });

    test('隔了 12 小时的本地快照不问；没有保存时间就不按时间判断', () {
      final now = DateTime(2026, 12, 1, 12);
      const progressed = SessionSnapshot(sessionId: 's', currentRep: 5);
      expect(shouldOfferRecovery(progressed, now: now), isTrue);
      expect(
        shouldOfferRecovery(
          progressed,
          savedAt: now.subtract(const Duration(hours: 2)),
          now: now,
        ),
        isTrue,
      );
      expect(
        shouldOfferRecovery(
          progressed,
          savedAt: now.subtract(const Duration(hours: 13)),
          now: now,
        ),
        isFalse,
      );
      expect(
        shouldOfferRecovery(const SessionSnapshot(sessionId: 's'), now: now),
        isFalse,
      );
    });

    test('有会话 id 且未完成才可恢复', () {
      expect(recoverableSnapshot(null), isFalse);
      expect(
        recoverableSnapshot(const SessionSnapshot(status: 'guiding')),
        isFalse,
        reason: '没有会话 id',
      );
      expect(
        recoverableSnapshot(
          const SessionSnapshot(sessionId: 's', status: 'completed'),
        ),
        isFalse,
      );
      expect(
        recoverableSnapshot(
          const SessionSnapshot(sessionId: 's', status: 'guiding'),
        ),
        isTrue,
      );
    });

    test('本地优先，本地没有才用服务端', () {
      const local = SessionSnapshot(sessionId: 'local', status: 'resting');
      const remote = SessionSnapshot(sessionId: 'remote', status: 'guiding');
      expect(
        pickRecoverySnapshot(local: local, remote: remote)?.sessionId,
        'local',
      );
      expect(pickRecoverySnapshot(remote: remote)?.sessionId, 'remote');
      expect(pickRecoverySnapshot(), isNull);
      const done = SessionSnapshot(sessionId: 'local', status: 'completed');
      expect(
        pickRecoverySnapshot(local: done, remote: remote)?.sessionId,
        'remote',
        reason: '本地已完成不算未完成会话',
      );
    });
  });

  group('SessionSync', () {
    late FakeSessionApi api;

    late SessionSync sync;
    late TrainingStateMachine machine;

    setUp(() {
      api = FakeSessionApi();

      machine = TrainingStateMachine();
      sync = SessionSync(api: api, journal: journal, userId: () => 'u1');
    });

    tearDown(() {
      sync.detach(machine);
    });

    test('start 成功保存映射，本机场次身份不变', () async {
      await sync.begin(machine: machine, exercises: const [_squat, _lunge]);
      await sync.waitUploads();
      expect(sync.snapshot.sessionId, startsWith('local-'));
      expect(sync.snapshot.status, 'preparedemo');
      final saved = journalSnapshot((await journal.list('u1')).single);
      expect(saved.sessionId, sync.snapshot.sessionId);
      expect((await journal.list('u1')).single['remote_session_id'], 'srv-1');
      expect(api.snapshots.last.sessionId, 'srv-1');
    });

    test('后端未就绪：本地生成兜底 id，训练不受影响', () async {
      api.failStart = true;
      await sync.begin(machine: machine, exercises: const [_squat]);
      expect(sync.snapshot.sessionId, startsWith('local-'));
      final saved = journalSnapshot((await journal.list('u1')).single);
      expect(saved.sessionId, sync.snapshot.sessionId);
    });

    test('进度变化合并进快照并上报；重量按动作 code 记', () async {
      await sync.begin(machine: machine, exercises: const [_squat, _lunge]);
      sync.updateProgress(
        state: TrainingState.guiding,
        actionIndex: 0,
        setIndex: 2,
        rep: 5,
        consecutiveErrors: 1,
        weightKg: 40,
      );
      await sync.waitUploads();
      final s = sync.snapshot;
      expect(s.status, 'guiding');
      expect(s.currentSet, 2);
      expect(s.currentRep, 5);
      expect(s.consecutiveErrors, 1);
      expect(s.actualWeights, {'squat': 40.0});
      // 换动作：旧动作重量保留。
      sync.updateProgress(actionIndex: 1, setIndex: 1, rep: 0, weightKg: 12.5);
      await sync.waitUploads();
      expect(sync.snapshot.actualWeights, {'squat': 40.0, 'lunge': 12.5});
      expect(
        journalSnapshot((await journal.list('u1')).single).currentActionIndex,
        1,
      );
    });

    test('上报失败静默，下次变化再报最新一份', () async {
      await sync.begin(machine: machine, exercises: const [_squat]);
      await sync.waitUploads();
      api.snapshots.clear(); // 开场那份已报成功，从进度变化开始算。
      api.failSnapshot = true;
      sync.updateProgress(rep: 3);
      await sync.waitUploads();
      expect(api.snapshots, isEmpty);
      // 本地不受影响。
      expect(journalSnapshot((await journal.list('u1')).single).currentRep, 3);
      api.failSnapshot = false;
      sync.updateProgress(rep: 4);
      await sync.waitUploads();
      expect(api.snapshots.last.currentRep, 4, reason: '补发的是最新进度');
    });

    test('completed：上报 end，不凭空回执标已同步', () async {
      await sync.begin(machine: machine, exercises: const [_squat]);
      await sync.complete();
      expect(api.ended.single['session_id'], 'srv-1');
      expect(api.ended.single['status'], 'completed');
      expect(
        journalSnapshot((await journal.list('u1')).single).status,
        'completed',
      );
      expect((await journal.list('u1')).single['verified'], isNot(true));
      expect(sync.snapshot.status, 'completed');
      // 结束之后不再变化。
      sync.updateProgress(rep: 99);
      expect(sync.snapshot.currentRep, 0);
    });

    test('end 失败保留已结束场次', () async {
      await sync.begin(machine: machine, exercises: const [_squat]);
      api.failEnd = true;
      await sync.complete();
      expect(
        journalSnapshot((await journal.list('u1')).single).status,
        'completed',
      );
      expect((await journal.list('u1')).single['verified'], isNot(true));
    });

    test('关键事件带会话 id 异步上报', () async {
      await sync.begin(machine: machine, exercises: const [_squat]);
      sync.reportEvent('form_error', {'error': '塌腕', 'rep': 3});
      await sync.waitUploads();
      final e = api.events.single;
      expect(e['session_id'], 'srv-1');
      expect(e['type'], 'form_error');
      expect(e['error'], '塌腕');
      expect(e['rep'], 3);
    });

    test('未登录：不发请求、不落盘', () async {
      final anon = SessionSync(api: api, journal: journal, userId: () => '');
      await anon.begin(machine: machine, exercises: const [_squat]);
      anon.updateProgress(rep: 2);
      anon.reportEvent('rep');
      await anon.waitUploads();
      expect(api.startCalls, 0);
      expect(api.snapshots, isEmpty);
      expect(api.events, isEmpty);
      expect(await journal.list('u1'), isEmpty);
      anon.detach(machine);
    });
  });

  group('SessionFlow 接线', () {
    test('状态 / 动作 / 组变化进快照，completed 触发 end + 留待核对', () async {
      final api = FakeSessionApi();
      final machine = TrainingStateMachine();
      final sync = SessionSync(api: api, journal: journal, userId: () => 'u1');
      final flow = SessionFlow(
        machine: machine,
        exercises: const [_squat, _lunge],
        sync: sync,
      );
      await settle();
      expect(SessionSync.forMachine(machine), same(sync));

      flow.demoFinished();
      flow.cameraConfirmed();
      flow.confirmReady();
      flow.countdownFinished();
      await sync.waitUploads();
      expect(sync.snapshot.status, 'guiding');

      flow.finishSet(const SetResult(setIndex: 1, reps: 12, targetReps: 12));
      await sync.waitUploads();
      expect(sync.snapshot.status, 'resting');
      expect(sync.snapshot.currentSet, 1);

      flow.next(); // 第 2 组确认后倒计时：次数归零。
      flow.confirmReady();
      flow.countdownFinished();
      flow.finishSet(const SetResult(setIndex: 2, reps: 12, targetReps: 12));
      flow.next(); // 换动作 → 演示页。
      await sync.waitUploads();
      expect(sync.snapshot.currentActionIndex, 1);
      expect(sync.snapshot.currentSet, 1);
      expect(sync.snapshot.currentRep, 0);

      flow.demoFinished();
      flow.cameraConfirmed();
      flow.confirmReady();
      flow.countdownFinished();
      flow.finishSet(const SetResult(setIndex: 1, reps: 12, targetReps: 12));
      flow.next(); // 最后一组做完 → completed。
      await settle();
      await sync.waitUploads();
      expect(sync.snapshot.status, 'completed');
      expect(api.ended, hasLength(1));
      expect(
        journalSnapshot((await journal.list('u1')).single).status,
        'completed',
      );
      expect((await journal.list('u1')).single['verified'], isNot(true));

      flow.dispose();
      expect(SessionSync.forMachine(machine), isNull);
    });

    test('中途退出不 completed：快照保留供下次恢复', () async {
      final api = FakeSessionApi();
      final machine = TrainingStateMachine();
      final sync = SessionSync(api: api, journal: journal, userId: () => 'u1');
      final flow = SessionFlow(
        machine: machine,
        exercises: const [_squat],
        sync: sync,
      );
      await settle();
      flow.demoFinished();
      flow.cameraConfirmed();
      flow.confirmReady();
      flow.countdownFinished();
      sync.updateProgress(rep: 6);
      await sync.waitUploads();
      flow.dispose(); // 用户中途退出（页面 dispose）。
      await settle();
      final saved = journalSnapshot((await journal.list('u1')).single);
      expect(saved.currentRep, 6);
      expect(saved.status, 'guiding');
      expect(api.ended, isEmpty);
    });
  });
}
