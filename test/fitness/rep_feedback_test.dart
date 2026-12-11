import 'package:flutter_lina/fitness/rep_feedback.dart';
import 'package:flutter_lina/fitness/wrist_feedback_gate.dart';
import 'package:flutter_test/flutter_test.dart';

const bad = WristFeedbackUpdate(
  left: WristState.normal,
  right: WristState.dorsiflexion,
);
const normal = WristFeedbackUpdate(
  left: WristState.normal,
  right: WristState.normal,
);

Map<String, dynamic> event(
  int id,
  double start,
  double end, {
  String status = 'complete_reversal_confirmed',
  bool feedback = true,
  Map<String, String> corrections = const {},
}) => {
  'rep_id': id,
  'feedback_stage': 'final',
  'status': status,
  'production_error_feedback_enabled': feedback,
  'start': {'timestamp_sec': start},
  'end': {'timestamp_sec': end},
  'completed_rep_corrections': corrections,
};

void main() {
  test('one visible neutral hand cannot clear a fault in the other wrist', () {
    final results = <RepCorrection>[];
    final feedback = RepFeedback(results.add);
    feedback.observeWrist(.4, const WristFeedbackUpdate(left: WristState.normal, right: WristState.unavailable));
    feedback.finish(event(1, 0, 1));
    expect(results.single.wristNormalObserved, isFalse);
    feedback.observeWrist(1.5, normal);
    feedback.finish(event(2, 1, 2));
    expect(results.last.wristNormalObserved, isTrue);
  });

  testWidgets(
    'only complete reps emit, once, with late and same-rep wrist evidence',
    (tester) async {
      final results = <RepCorrection>[];
      final feedback = RepFeedback(results.add);
      feedback.observeWrist(.25, bad);
      feedback.finish(event(1, .5, 1, status: 'phase_in_progress'));
      feedback.finish(event(1, .5, 1, status: 'right_censored'));
      expect(results, isEmpty);
      final first = event(1, .5, 1, feedback: false);
      feedback.finish(first, waitForWrist: true);
      feedback.observeWrist(.8, bad);
      expect(results, isEmpty);
      feedback.observeWrist(1.01, normal);
      expect(results.single.summary, '右腕保持中立');
      expect(results.single.wristSpeech, '右腕保持中立');
      feedback.finish(first);
      feedback.finish(event(2, 1, 2, status: 'complete_settled_return'));
      expect(results, hasLength(2));
      expect(results.last.details, isEmpty);
      feedback.reset();
    },
  );

  testWidgets(
    'pre-start samples and incomplete reps do not leak into the next result',
    (tester) async {
      final results = <RepCorrection>[];
      final feedback = RepFeedback(results.add);
      feedback.observeWrist(.5, bad);
      feedback.finish(event(1, .25, .75, status: 'observation_gap'));
      feedback.finish(event(2, .8, 1.5), waitForWrist: true);
      await tester.pump(const Duration(milliseconds: 301));
      expect(results.single.details, isEmpty);
      feedback.finish(event(3, 1.5, 2), waitForWrist: true);
      feedback.reset();
      await tester.pump(const Duration(milliseconds: 301));
      expect(results, hasLength(1));
    },
  );

  test(
    '15 letters excludes separators and overflow retains confirmed details',
    () {
      final results = <RepCorrection>[];
      final feedback = RepFeedback(results.add);
      feedback.observeWrist(.8, bad);
      feedback.finish(
        event(
            1,
            .5,
            1,
            corrections: {
              'bilateral_sync': '双手同步向前推，不要一侧先推',
              'tempo': '回位慢一点，不要快速收回',
              'shoulder_tilt': '右肩偏高，请调整双肩姿态',
              'push_short': '左侧手臂再伸直',
            },
          )
          ..['rules'] = {
            'shrug_ratio': {'result': 'FAIL', 'message': '原始记录不供 UI 使用'},
          },
      );
      expect(results.single.summary, '右腕保持中立，双手同步，慢回位');
      expect(results.single.details, [
        '右腕保持中立',
        '双手同步向前推，不要一侧先推',
        '回位慢一点，不要快速收回',
        '右肩偏高，请调整双肩姿态',
        '左侧手臂再伸直',
      ]);
      expect(correctionLength('12345，67890。ABCDE！'), 15);
    },
  );

  testWidgets('each correction says which SDK rep it belongs to', (
    tester,
  ) async {
    final results = <RepCorrection>[];
    final feedback = RepFeedback(results.add);
    feedback.finish(event(7, 1, 2, status: 'complete_settled_return'));
    feedback.finish(event(8, 2, 3));
    feedback.flush();
    expect(results.map((r) => r.repId), [7, 8]);
  });
}
