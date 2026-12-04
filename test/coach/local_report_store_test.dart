import 'dart:io';
import 'package:flutter_lina/coach/training_journal.dart';
import 'package:flutter_lina/coach/training_records.dart';
import 'package:flutter_lina/coach/local_report_store.dart';
import 'package:flutter_lina/coach/session_flow.dart';
import 'package:flutter_lina/coach/session_sync.dart';
import 'package:flutter_lina/coach/session_plan.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/models/v1/training_report.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const squat = PlannedExercise(
  name: '徒手深蹲',
  code: 'squat',
  sets: 2,
  restSeconds: 45,
);
const lunge = PlannedExercise(
  name: '箭步蹲',
  code: 'lunge',
  sets: 1,
  restSeconds: 60,
);

SetResult result(
  int set, {
  int reps = 12,
  Map<String, List<int>> errors = const {},
}) => SetResult(setIndex: set, reps: reps, targetReps: 12, errors: errors);

void toGuiding(SessionFlow f) {
  f.demoFinished();
  f.cameraConfirmed();
  f.confirmReady();
  f.countdownFinished();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  storeTests();

  test('a finished session leaves a report on this device', () async {
    final dir = await Directory.systemTemp.createTemp('lumi-facts-');
    addTearDown(() => dir.delete(recursive: true));
    final journal = TrainingJournal(root: () async => dir);
    final flow = SessionFlow(
      machine: TrainingStateMachine(),
      exercises: const [squat, lunge],
      clock: () => Duration.zero,
      sync: SessionSync(
        videoArchiveId: 's123',
        journal: journal,
        userId: () => 'u1',
      ),
    );
    toGuiding(flow);
    flow.finishSet(
      result(
        1,
        errors: {
          '膝盖内扣': [3, 5],
        },
      ),
    );
    flow.next();
    flow.confirmReady();
    flow.countdownFinished();
    flow.finishSet(result(2, reps: 10));
    flow.next();
    toGuiding(flow);
    flow.finishSet(result(1, reps: 8));
    flow.next();
    expect(flow.state, TrainingState.completed);
    // 落盘不阻塞训练收尾，等它写完。
    await flow.sync.waitUploads();
    flow.dispose();

    final reports = await deviceReports('u1', journal: journal);
    expect(reports, hasLength(1));
    final report = reports.single;
    expect(report.date, isNotEmpty);
    expect(report.localVideoArchiveId, 's123');
    expect(report.toJson().containsKey('local_video_archive'), isFalse);
    expect([for (final a in report.actions) a.name], ['徒手深蹲', '箭步蹲']);
    expect([for (final a in report.actions) a.reps], [22, 8]);
    expect([for (final a in report.actions) a.errors], [2, 0]);
    expect(report.totalSets, 3);
    expect(report.totalReps, 30);
    expect(report.errorCount, 2);
  });

  test(
    'an unfinished session retains facts without publishing a final report',
    () async {
      final dir = await Directory.systemTemp.createTemp('lumi-facts-');
      addTearDown(() => dir.delete(recursive: true));
      final journal = TrainingJournal(root: () async => dir);
      final flow = SessionFlow(
        machine: TrainingStateMachine(),
        exercises: const [squat],
        clock: () => Duration.zero,
        sync: SessionSync(
          videoArchiveId: 's123',
          journal: journal,
          userId: () => 'u1',
        ),
      );
      toGuiding(flow);
      flow.finishSet(result(1));
      await flow.sync.waitUploads();
      flow.dispose();
      expect(await deviceReports('u1', journal: journal), isEmpty);
      expect(committedSets((await journal.list('u1')).single), hasLength(1));
    },
  );
}

void storeTests() {
  late MemoryKeyValueStore kv;
  late LocalReportStore store;

  setUp(() {
    kv = MemoryKeyValueStore();
    store = LocalReportStore(() => kv, () => 'u1');
  });

  test('reports are kept newest first and capped', () async {
    for (var i = 0; i < LocalReportStore.maxReports + 5; i++) {
      await store.add(TrainingReport(id: 'r$i'));
    }
    final list = await store.list();
    expect(list, hasLength(LocalReportStore.maxReports));
    expect(list.first.id, 'r${LocalReportStore.maxReports + 4}');
  });

  test('adding the same id again replaces the old one', () async {
    await store.add(const TrainingReport(id: 'r1', totalReps: 1));
    await store.add(const TrainingReport(id: 'r1', totalReps: 2));
    final list = await store.list();
    expect(list.single.totalReps, 2);
  });

  test('users keep separate reports', () async {
    await store.add(const TrainingReport(id: 'r1'));
    expect(await LocalReportStore(() => kv, () => 'u2').list(), isEmpty);
  });

  test('nothing stored or a corrupt copy reads as no reports', () async {
    expect(await store.list(), isEmpty);
    await kv.write('lina_training_reports_v1_u1', '{oops');
    expect(await store.list(), isEmpty);
  });
}
