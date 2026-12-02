import 'package:flutter_lina/coach/orchestrator.dart';
import 'package:flutter_lina/coach/replay.dart';
import 'package:flutter_lina/coach/replay_runner.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_test/flutter_test.dart';

import 'orchestrator_test.dart' show FakeBridge;

void main() {
  late FakeBridge bridge;
  late TrainingStateMachine machine;
  late Orchestrator orchestrator;
  late ReplayRunner runner;

  setUp(() {
    bridge = FakeBridge();
    machine = TrainingStateMachine(initial: TrainingState.prepareReadyCheck);
    orchestrator = Orchestrator(bridge: bridge, machine: machine)
      ..targetReps = 3;
    runner = ReplayRunner(orchestrator: orchestrator, machine: machine);
  });

  test('parse rejects unknown steps and states', () {
    expect(() => parseReplay('[{"t":0,"foo":1}]'), throwsFormatException);
    expect(
      () => parseReplay('[{"t":0,"state":"nope"}]'),
      throwsFormatException,
    );
    expect(() => parseReplay('{}'), throwsFormatException);
  });

  test('steps are sorted by time', () {
    final steps = parseReplay('[{"t":50,"peak":2},{"t":10,"peak":1}]');
    expect(steps.map((s) => s.atMs), [10, 50]);
  });

  test('a full set counts every rep and ends with a wrap-up', () async {
    final steps = parseReplay('''
[
  {"t": 0, "state": "prepareCountdown"},
  {"t": 3000, "state": "guiding"},
  {"t": 4000, "peak": 1},
  {"t": 6000, "peak": 2},
  {"t": 8000, "peak": 3},
  {"t": 9000, "endSet": true}
]''');
    await runner.run(steps);
    final counts = bridge.sent.where((s) => s.text.contains('到顶点')).toList();
    expect(counts, hasLength(3));
    for (var i = 0; i < 3; i++) {
      expect(counts[i].text, contains('第${i + 1}/3次'));
    }
    expect(bridge.sent.last.text, contains('一句收尾'));
    // 收尾只发观察，guiding → resting 的迁移由页面在语音播完后执行。
    expect(machine.state, TrainingState.guiding);
  });

  test('errors outside guiding never reach the coach', () async {
    final steps = parseReplay('''
[
  {"t": 0, "error": "塌腕", "rep": 1},
  {"t": 100, "state": "prepareCountdown"},
  {"t": 200, "error": "塌腕", "rep": 1},
  {"t": 300, "state": "guiding"},
  {"t": 400, "peak": 1},
  {"t": 500, "endSet": true},
  {"t": 600, "state": "resting"},
  {"t": 700, "error": "耸肩", "rep": 1},
  {"t": 800, "error": "耸肩", "rep": 2}
]''');
    final report = await runner.run(steps);
    expect(report.droppedFormErrors, 4);
    for (final s in bridge.sent) {
      expect(s.text, isNot(contains('塌腕')));
      expect(s.text, isNot(contains('耸肩')));
    }
  });

  test('a new set resets the per-set stats', () async {
    final steps = parseReplay('''
[
  {"t": 0, "state": "prepareCountdown"},
  {"t": 10, "state": "guiding"},
  {"t": 20, "error": "塌腕", "rep": 1},
  {"t": 30, "peak": 1},
  {"t": 40, "endSet": true},
  {"t": 50, "state": "resting"},
  {"t": 55, "state": "prepareReadyCheck"},
  {"t": 60, "state": "prepareCountdown"},
  {"t": 70, "state": "guiding"},
  {"t": 80, "peak": 1}
]''');
    await runner.run(steps);
    expect(bridge.sent.last.text, isNot(contains('塌腕')));
    expect(orchestrator.repCount, 1);
  });

  test('user speech is passed to the handler and recorded', () async {
    final heard = <String>[];
    runner = ReplayRunner(
      orchestrator: orchestrator,
      machine: machine,
      onUserSays: heard.add,
    );
    final report = await runner.run(parseReplay('[{"t":5,"says":"做不动了"}]'));
    expect(heard, ['做不动了']);
    expect(report.userSaid, ['做不动了']);
  });

  test('realtime mode waits for the gaps between steps', () async {
    final waits = <Duration>[];
    runner = ReplayRunner(
      orchestrator: orchestrator,
      machine: machine,
      sleep: (d) async => waits.add(d),
    );
    await runner.run(parseReplay('[{"t":100,"peak":1},{"t":350,"peak":2}]'));
    expect(waits, [
      const Duration(milliseconds: 100),
      const Duration(milliseconds: 250),
    ]);
  });
}
