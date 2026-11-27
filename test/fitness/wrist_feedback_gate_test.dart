import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_lina/fitness/wrist_feedback_gate.dart';

const bad = <double>[0.05, 0.9, 0.05];
const good = <double>[0.9, 0.05, 0.05];
const unclear = <double>[0.05, 0.05, 0.9];

void main() {
  test('two 0.75 samples 300 ms apart confirm both wrists together', () {
    const threshold = <double>[0.15, 0.75, 0.10];
    final gate = WristFeedbackGate();
    WristFeedbackUpdate at(int ms) => gate.observe(
      captureNs: ms * 1000000,
      left: threshold,
      right: threshold,
    );
    expect(at(0).alert, isNull);
    final result = at(300);
    expect(result.left, WristState.dorsiflexion);
    expect(result.right, WristState.dorsiflexion);
    expect(result.alert?.left, isTrue);
    expect(result.alert?.right, isTrue);
    expect(result.alert?.message, '双手手腕保持中立');
    expect(at(500).alert, isNull);
    expect(at(700).alert, isNull);
  });

  test('two qualifying samples less than 300 ms apart do not confirm', () {
    final gate = WristFeedbackGate();
    WristFeedbackUpdate at(int ms) =>
        gate.observe(captureNs: ms * 1000000, left: bad, right: null);
    expect(at(0).alert, isNull);
    expect(at(299).left, WristState.unclear);
  });

  test('scores below 0.75 never count toward confirmation', () {
    const belowThreshold = <double>[0.15, 0.749, 0.101];
    final gate = WristFeedbackGate();
    gate.observe(captureNs: 0, left: belowThreshold, right: null);
    final result = gate.observe(captureNs: 300000000, left: bad, right: null);
    expect(result.left, WristState.unclear);
    expect(result.alert, isNull);
  });

  test(
    'separate sides confirm independently and a 301 ms gap restarts evidence',
    () {
      final gate = WristFeedbackGate();
      WristFeedbackUpdate at(int ms, List<double>? right) =>
          gate.observe(captureNs: ms * 1000000, left: bad, right: right);
      at(0, null);
      at(200, bad);
      final left = at(400, bad);
      expect(left.alert?.message, '左手手腕保持中立');
      final right = at(600, bad);
      expect(right.alert?.message, '右手手腕保持中立');
      gate.reset();
      at(0, null);
      at(200, null);
      expect(at(501, null).alert, isNull);
      at(701, null);
      expect(at(901, null).alert?.left, isTrue);
    },
  );

  test(
    'occlusion invalidates confirmation without rearming the same episode',
    () {
      final gate = WristFeedbackGate();
      WristFeedbackUpdate at(int ms, List<double>? left) =>
          gate.observe(captureNs: ms * 1000000, left: left, right: null);
      at(0, bad);
      at(200, bad);
      expect(at(400, bad).alert, isNotNull);
      expect(at(600, unclear).left, WristState.unclear);
      at(800, bad);
      at(1000, bad);
      expect(at(1200, bad).alert, isNull);
      expect(gate.invalidate().left, WristState.unavailable);
      at(1400, bad);
      at(1600, bad);
      expect(at(1800, bad).alert, isNull);
      at(2000, good);
      at(2200, good);
      at(2400, good);
      at(2600, good);
      at(2800, bad);
      at(3000, bad);
      expect(at(3200, bad).alert?.left, isTrue);
    },
  );

  test(
    'missing, weak, malformed, normal and unclear observations break evidence',
    () {
      for (final breakScores in <List<double>?>[
        null,
        good,
        unclear,
        [0.2, 0.7, 0.1],
        [double.nan, 0.9, 0.1],
        [0.0, 1.1, 0.0],
        [0.1, 0.9],
      ]) {
        final gate = WristFeedbackGate();
        gate.observe(captureNs: 0, left: bad, right: null);
        gate.observe(captureNs: 200000000, left: breakScores, right: null);
        gate.observe(captureNs: 400000000, left: bad, right: null);
        expect(
          gate.observe(captureNs: 600000000, left: bad, right: null).alert,
          isNull,
        );
      }
    },
  );

  test(
    'duplicates and out of order captures do not add evidence or recover',
    () {
      final gate = WristFeedbackGate();
      gate.observe(captureNs: 0, left: bad, right: null);
      gate.observe(captureNs: 200000000, left: bad, right: null);
      gate.observe(captureNs: 200000000, left: bad, right: null);
      gate.observe(captureNs: 100000000, left: good, right: null);
      expect(
        gate.observe(captureNs: 400000000, left: bad, right: null).alert,
        isNotNull,
      );
    },
  );

  test(
    'interrupted normal evidence cannot rearm and reset starts a new session',
    () {
      final gate = WristFeedbackGate();
      WristFeedbackUpdate at(int ms, List<double>? left) =>
          gate.observe(captureNs: ms * 1000000, left: left, right: null);
      at(0, bad);
      at(200, bad);
      at(400, bad);
      at(600, good);
      at(800, good);
      at(1000, null);
      at(1200, good);
      at(1400, bad);
      at(1600, bad);
      expect(at(1800, bad).alert, isNull);
      gate.reset();
      at(0, bad);
      at(200, bad);
      expect(at(400, bad).alert, isNotNull);
    },
  );
}
