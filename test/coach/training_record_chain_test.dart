import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_lina/api/v1/session_v1_api.dart';
import 'package:flutter_lina/coach/session_flow.dart';
import 'package:flutter_lina/coach/session_plan.dart';
import 'package:flutter_lina/coach/session_sync.dart';
import 'package:flutter_lina/coach/training_delivery.dart';
import 'package:flutter_lina/coach/training_journal.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/coach/user_data_source.dart';
import 'package:flutter_lina/coach/user_data_tools.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../support/coach_data_fixture.dart';

/// In-process service contract, independent state, no device cache on reads.
/// Simulates commit followed by loss of the response at each write boundary.
class _Service extends FakeDataClient {
  final sessions = <String, RecordJson>{};
  final events = <String, List<RecordJson>>{};
  final ends = <String, RecordJson>{};
  final writes = <String>[];
  String? lose;
  bool compatible = true, badRead = false, badAck = false;
  Completer<void>? gate;
  void maybeLose(String step) {
    if (lose == step) {
      lose = null;
      throw TimeoutException(step);
    }
  }

  @override
  Future<RecordJson> post(
    String path, {
    Map<String, Object?>? data,
    bool useToken = true,
    Duration? timeout,
  }) async {
    final r = RecordJson.from(data!);
    final id = r['client_session_id'];
    final sid = 's-$id';
    final step = path.split('/').last;
    writes.add(step);
    switch (step) {
      case 'snapshot':
        expect(
          sessions.values.any((s) => s['session_id'] == r['session_id']),
          true,
        );
        return {};
      case 'start':
        await gate?.future;
        final s = sessions.putIfAbsent(
          id,
          () => {
            'session_id': sid,
            'client_session_id': id,
            'record_protocol': 1,
            'started_at': r['started_at'],
          },
        );
        maybeLose(step);
        return {'data': s};
      case 'event':
        expect(r['session_id'], sessions[id]?['session_id']);
        final list = events.putIfAbsent(id, () => []);
        final seq = r['seq'] as int;
        if (seq == list.length + 1) {
          list.add(r);
        } else {
          expect(list[seq - 1], r);
        }
        maybeLose(step);
        return {
          'data': {...r, if (badAck) 'event_id': 'wrong'},
        };
      case 'end':
        expect(r['last_seq'], (events[id] ?? []).length);
        final end = ends.putIfAbsent(id, () => {...r, 'report_id': 'r-$id'});
        maybeLose(step);
        return {'data': end};
      default:
        throw StateError('unexpected write');
    }
  }

  RecordJson report(String id) {
    final sets = [
      for (final e in events[id] ?? <RecordJson>[])
        if (e['type'] == 'set_committed') {...e},
    ];
    for (final s in sets) {
      s['disputed'] = {
        ...(s['disputed'] as List),
        for (final e in events[id]!)
          if (e['type'] == 'error_disputed' &&
              e['action_index'] == s['action_index'] &&
              e['set'] == s['set'] &&
              e['attempt'] == s['attempt'])
            e['error'],
      }.toList();
    }
    return {
      ...ends[id]!,
      'id': 'r-$id',
      'started_at': sessions[id]!['started_at'],
      'total_sets': sets.length,
      'total_reps': sets.fold<int>(0, (v, s) => v + (s['reps'] as int)),
      'actions': [
        for (final s in sets) {'code': s['action_code'], 'reps': s['reps']},
      ],
      'set_facts': sets,
      if (badRead) 'end_reason': 'unrelated',
    };
  }

  @override
  Future<RecordJson> get(
    String path, {
    Map<String, Object?>? queryParameters,
    bool useToken = true,
    Duration? timeout,
  }) async {
    if (path.endsWith('/capabilities')) {
      return {
        'data': {'record_protocol': compatible ? 1 : 0},
      };
    }
    if (path.endsWith('/reports')) {
      return {
        'rows': [for (final id in ends.keys) report(id)],
      };
    }
    return {'data': report(path.split('/').last.substring(2))};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late TrainingJournal journal;
  late _Service service;
  late String owner;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lumi-integration-');
    journal = TrainingJournal(root: () async => dir);
    service = _Service();
    owner = 'fixture-A';
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  SessionFlow flow(
    List<PlannedExercise> plan, {
    RecordJson? restore,
    TrainingState initial = TrainingState.prepareDemo,
  }) => SessionFlow(
    machine: TrainingStateMachine(initial: initial),
    exercises: plan,
    sync: SessionSync(
      api: SessionV1Api(service),
      journal: journal,
      userId: () => owner,
      restored: restore,
    ),
  );
  void guide(SessionFlow f) {
    f.demoFinished();
    f.cameraConfirmed();
    f.confirmReady();
    f.countdownFinished();
  }

  Future<void> retry(String id) async {
    await journal.edit('fixture-A', id, (r) => r['retry_at'] = 0);
    await TrainingDelivery(
      journal,
      SessionV1Api(service),
      () => owner,
    ).drain('fixture-A', id);
  }

  final ids =
      (jsonDecode(
                File('assets/fitness/actions/index.json').readAsStringSync(),
              )['actions']
              as List)
          .cast<String>();
  for (final code in [...ids, 'count_only_fixture']) {
    test('set facts, readback and a fresh coach tool: $code', () async {
      final f = flow([
        PlannedExercise(name: code, code: code, sets: 1, reps: 4),
      ]);
      guide(f);
      final countOnly = code == 'count_only_fixture';
      f.finishSet(
        SetResult(
          setIndex: 1,
          reps: 4,
          targetReps: 4,
          evaluatedReps: countOnly ? 0 : 2,
          errors: countOnly
              ? {}
              : {
                  '提示A': [2],
                  '提示B': [2],
                },
          disputed: countOnly ? [] : ['提示A'],
        ),
      );
      f.next();
      await f.sync.waitUploads();
      final id = f.sync.snapshot.sessionId;
      f.dispose();
      final stored = await journal.read(owner, id);
      expect(stored['verified'], true);
      expect(stored['ack'], 1);
      final independent = service.report(id);
      expect(independent['total_reps'], 4);
      expect(independent['session_id'], stored['remote_session_id']);
      expect(journalReport(stored)!.errorCount, countOnly ? 0 : 1);
      final tools = CoachDataTools(
        currentOwner: () => owner,
        source: CoachDataSource(
          api: service,
          journal: TrainingJournal(root: () async => dir),
        ),
      );
      final detail = await tools.handle('query_training_records', {
        'topic': 'reports',
        'report_id': id,
      });
      final row = (detail['items'] as List).single;
      expect(row['source'], 'server_verified');
      expect(row['client_session_id'], id);
      expect(row['end_reason'], 'completed');
      final set = (row['set_facts'] as List).single;
      expect(set['reps'], 4);
      expect(set['disputed'], countOnly ? [] : ['提示A']);
      expect(set['evaluated_reps'], countOnly ? 0 : 2);
    });
  }
  const p = PlannedExercise(name: 'A', code: 'a', sets: 1, reps: 3);
  for (final lose in ['start', 'event', 'end']) {
    test(
      'restart after $lose response lost; safe ordered replay, no duplicate',
      () async {
        service.lose = lose;
        final f = flow([p]);
        guide(f);
        f.finishSet(const SetResult(setIndex: 1, reps: 3, targetReps: 3));
        f.next();
        await f.sync.waitUploads();
        final id = f.sync.snapshot.sessionId;
        f.dispose();
        var r = await journal.read(owner, id);
        expect(r['verified'], isNot(true));
        expect(journalReport(r)!.totalReps, 3);
        journal = TrainingJournal(root: () async => dir);
        owner = 'fixture-B';
        final n = service.writes.length;
        await retry(id);
        expect(service.writes.length, n);
        expect(await journal.list(owner), isEmpty);
        owner = 'fixture-A';
        if (lose == 'start') {
          service.compatible = false;
          await retry(id);
          expect(service.writes.length, n);
          service.compatible = true;
        }
        await retry(id);
        r = await journal.read(owner, id);
        expect(r['verified'], true);
        expect(service.sessions.length, 1);
        expect(service.ends.length, 1);
        expect(service.events[id]!.length, 1);
      },
    );
  }
  test(
    'no event before start maps; wrong ack blocks end; mismatched report never verifies',
    () async {
      final gate = Completer<void>();
      service.gate = gate;
      service.badAck = true;
      final f = flow([p]);
      guide(f);
      f.finishSet(const SetResult(setIndex: 1, reps: 3, targetReps: 3));
      f.next();
      while (!service.writes.contains('start')) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(service.events, isEmpty);
      expect(service.ends, isEmpty);
      gate.complete();
      await f.sync.waitUploads();
      final id = f.sync.snapshot.sessionId;
      expect(service.ends, isEmpty);
      expect((await journal.read(owner, id))['ack'], 0);
      service.badAck = false;
      service.badRead = true;
      await retry(id);
      expect((await journal.read(owner, id))['verified'], isNot(true));
      service.badRead = false;
      await retry(id);
      expect((await journal.read(owner, id))['verified'], true);
      expect(service.writes.where((s) => s == 'end').length, 1);
      f.dispose();
    },
  );
  test(
    'resume original repeated exercise, set and attempt; paused partial, same-day second session is independent',
    () async {
      final first = flow([p, p]);
      guide(first);
      first.finishSet(const SetResult(setIndex: 1, reps: 3, targetReps: 3));
      first.next();
      guide(first);
      first.forcePause(atRep: 2);
      first.restartSet();
      first.confirmReady();
      first.countdownFinished();
      first.forcePause(atRep: 1);
      await first.sync.waitUploads();
      final id = first.sync.snapshot.sessionId;
      first.dispose();
      final old = await journal.read(owner, id);
      expect(old['attempt'], 2);
      final original = (old['plan'] as List)
          .map((r) => PlannedExercise.fromRecord(r))
          .toList();
      final resumed = flow(
        original,
        restore: old,
        initial: TrainingState.forcedPause,
      );
      expect(resumed.committed, hasLength(1));
      expect(resumed.exerciseIndex, 1);
      expect(resumed.resumeFromRep, 1);
      resumed.finishSet(
        const SetResult(
          setIndex: 1,
          reps: 1,
          targetReps: 3,
          stoppedEarly: true,
        ),
      );
      resumed.finishEarly();
      await resumed.sync.waitUploads();
      resumed.dispose();
      final r = await journal.read(owner, id);
      expect(r['verified'], true);
      final report = journalReport(r)!;
      expect(report.totalReps, 4);
      expect(report.actions.length, 2);
      expect(report.endReason, 'ended_early');
      expect(report.setFacts.last['attempt'], 2);
      final second = flow([p]);
      guide(second);
      second.finishSet(
        const SetResult(
          setIndex: 1,
          reps: 2,
          targetReps: 3,
          stoppedEarly: true,
        ),
      );
      second.finishEarly();
      await second.sync.waitUploads();
      second.dispose();
      expect(service.sessions.length, 2);
      final tools = CoachDataTools(
        currentOwner: () => owner,
        source: CoachDataSource(api: service, journal: journal),
      );
      final list =
          (await tools.handle('query_training_records', {
                'topic': 'reports',
                'exercise': 'a',
              }))['items']
              as List;
      expect(list.map((e) => e['reps']), [2, 4]);
    },
  );
  test(
    'view-only exit is not an achieved workout; skip and restart facts are not counted as sets',
    () async {
      final demo = flow([p]);
      demo.finishEarly();
      await demo.sync.waitUploads();
      demo.dispose();
      expect(journalReport((await journal.list(owner)).single), isNull);
      final f = flow([p, p]);
      guide(f);
      f.sync.updateProgress(rep: 1);
      f.skipAction();
      guide(f);
      f.finishSet(const SetResult(setIndex: 1, reps: 3, targetReps: 3));
      f.next();
      await f.sync.waitUploads();
      f.dispose();
      final r = await journal.read(owner, f.sync.snapshot.sessionId);
      expect(r['verified'], true);
      expect(journalReport(r)!.endReason, 'skipped');
      expect(journalReport(r)!.totalReps, 3);
      expect(journalEvents(r).first['type'], 'action_skipped');
    },
  );
  test(
    'local disk failure is visible, writes retry in order and no network goes first',
    () async {
      bool unavailable = true;
      journal = TrainingJournal(
        root: () async {
          if (unavailable) throw const FileSystemException('fixture');
          return dir;
        },
      );
      final f = flow([p]);
      guide(f);
      f.finishSet(const SetResult(setIndex: 1, reps: 3, targetReps: 3));
      f.next();
      await f.sync.waitUploads();
      expect(f.sync.saveState.value, '本机保存失败');
      expect(service.writes, isEmpty);
      unavailable = false;
      f.sync.retryLocal();
      await f.sync.waitUploads();
      expect(f.sync.saveState.value, '已同步');
      expect(service.events.values.single.single['reps'], 3);
      f.dispose();
    },
  );
  test(
    'fresh device tool looks up real report id from owned list, retains late dispute',
    () async {
      final f = flow([p]);
      guide(f);
      f.finishSet(
        const SetResult(
          setIndex: 1,
          reps: 3,
          targetReps: 3,
          evaluatedReps: 1,
          errors: {
            '提示': [2],
          },
        ),
      );
      f.sync.reportEvent('error_disputed', {'error': '提示'});
      f.next();
      await f.sync.waitUploads();
      f.dispose();
      final remoteOnly = TrainingJournal(
        root: () async => Directory('${dir.path}/new-device'),
      );
      final tools = CoachDataTools(
        currentOwner: () => owner,
        source: CoachDataSource(api: service, journal: remoteOnly),
      );
      final res = await tools.handle('query_training_records', {
        'topic': 'reports',
        'report_id': f.sync.snapshot.sessionId,
      });
      final r = (res['items'] as List).single;
      expect(r['source'], 'server_report');
      expect((r['set_facts'] as List).single['disputed'], ['提示']);
      expect(r['reps'], 3);
    },
  );
}
