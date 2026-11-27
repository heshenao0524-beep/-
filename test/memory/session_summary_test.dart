import 'package:flutter_lina/coach/session_plan.dart';
import 'package:flutter_lina/memory/session_summary.dart';
import 'package:flutter_test/flutter_test.dart';

const plan = [
  PlannedExercise(name: '蝴蝶机夹胸', code: 'pec'),
  PlannedExercise(name: '坐姿推胸', code: 'press'),
];

SetResult res(
  int n, {
  int reps = 12,
  Map<String, List<int>> errors = const {},
  bool early = false,
}) => SetResult(
  setIndex: n,
  reps: reps,
  targetReps: 12,
  errors: errors,
  stoppedEarly: early,
);

String? build(
  List<({int exerciseIndex, SetResult result})> sets, {
  bool all = true,
}) => SessionSummaryBuilder.build(plan: plan, sets: sets, finishedAll: all);

void main() {
  test('one exercise: name, sets and the main problem', () {
    final text = build([
      (exerciseIndex: 0, result: res(1)),
      (
        exerciseIndex: 0,
        result: res(
          2,
          errors: {
            '塌腕': [4, 6],
          },
        ),
      ),
      (
        exerciseIndex: 0,
        result: res(
          3,
          errors: {
            '塌腕': [9],
            '耸肩': [2],
          },
        ),
      ),
    ]);
    expect(text, '蝴蝶机夹胸做了3组，塌腕出现最多');
  });

  test('several exercises: how many and the total reps', () {
    final text = build([
      (exerciseIndex: 0, result: res(1)),
      (exerciseIndex: 1, result: res(1)),
    ]);
    expect(text, '练了2个动作，共24次');
  });

  test('a clean session does not invent a problem', () {
    final text = build([(exerciseIndex: 0, result: res(1))]);
    expect(text, '蝴蝶机夹胸做了1组');
    expect(text, isNot(contains('出现最多')));
  });

  test('an unfinished set is mentioned', () {
    expect(
      build([(exerciseIndex: 0, result: res(1, reps: 8, early: true))]),
      '蝴蝶机夹胸做了1组，没有做完',
    );
  });

  test('ending early is mentioned for a multi-exercise session', () {
    final text = build([
      (exerciseIndex: 0, result: res(1)),
      (exerciseIndex: 1, result: res(1)),
    ], all: false);
    expect(text, '练了2个动作，共24次，提前结束');
  });

  test('sets with zero reps are ignored; nothing done gives no summary', () {
    expect(build([(exerciseIndex: 0, result: res(1, reps: 0))]), isNull);
    expect(build([]), isNull);
  });

  test('never longer than the limit', () {
    final text = SessionSummaryBuilder.build(
      plan: const [PlannedExercise(name: '很长很长很长很长很长很长的动作名称甲乙丙丁', code: 'x')],
      sets: [
        (
          exerciseIndex: 0,
          result: res(
            1,
            errors: {
              '一个很长很长很长的问题名称': [1],
            },
          ),
        ),
      ],
      maxChars: 20,
    );
    expect(text!.runes.length, lessThanOrEqualTo(20));
  });

  test('an out-of-range exercise index does not crash', () {
    expect(build([(exerciseIndex: 9, result: res(1))]), '这个动作做了1组');
  });
}
