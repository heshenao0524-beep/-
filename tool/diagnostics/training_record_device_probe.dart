// Run as main.dart of an isolated Android test application (separate package ID).
// Pass 1 writes to the real private app directory. Force-stop and relaunch for pass 2.
import 'package:flutter/widgets.dart';
import 'package:flutter_lina/coach/session_flow.dart';
import 'package:flutter_lina/coach/session_plan.dart';
import 'package:flutter_lina/coach/session_sync.dart';
import 'package:flutter_lina/coach/training_journal.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/api/v1/session_v1_api.dart';

// Isolated package, only this offline account and a transport that never opens a socket.
class Offline implements SessionV1Api {
  @override
  Future<Map<String, dynamic>> start({Map<String, Object?>? data}) async =>
      throw StateError('offline');
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const uid = 'isolated-fixture';
  try {
    final journal = TrainingJournal.instance;
    final rows = await journal.list(uid);
    if (rows.isEmpty) {
      final flow = SessionFlow(
        machine: TrainingStateMachine(),
        exercises: const [
          PlannedExercise(name: 'QA', code: 'qa', sets: 1, reps: 4),
        ],
        sync: SessionSync(api: Offline(), journal: journal, userId: () => uid),
      );
      flow.demoFinished();
      flow.cameraConfirmed();
      flow.confirmReady();
      flow.countdownFinished();
      flow.finishSet(
        const SetResult(
          setIndex: 1,
          reps: 3,
          targetReps: 4,
          errors: {
            'qa-error': [2],
          },
          disputed: ['qa-error'],
          evaluatedReps: 1,
          stoppedEarly: true,
        ),
      );
      flow.finishEarly();
      await flow.sync.waitUploads();
      flow.dispose();
      debugPrint('LUMI_RECORD_QA seed ${(await journal.list(uid)).length}');
    } else {
      final r = rows.single;
      final report = journalReport(r)!;
      if (report.totalReps != 3 ||
          report.setFacts.single['disputed'].single != 'qa-error' ||
          report.endReason != 'ended_early' ||
          r['ack'] != 0 ||
          r['verified'] == true ||
          (await journal.list('other')).isNotEmpty) {
        throw StateError('mismatch');
      }
      debugPrint(
        'LUMI_RECORD_QA recovered pending 1-set 3-reps dispute account-isolated',
      );
    }
  } catch (e) {
    debugPrint('LUMI_RECORD_QA FAILED ${e.runtimeType}');
  }
  runApp(const SizedBox());
}
