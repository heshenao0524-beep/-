import 'package:flutter_lina/coach/set_stats.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('pace needs six timed reps, fewer gives nothing to compare', () {
    final s = SetStats()..concentricMs.addAll([1800, 1800, 1800, 3000, 3000]);
    expect(s.paceSeconds, isNull);
  });

  test('pace is the plain average of the first three and the last three', () {
    final s = SetStats()
      ..concentricMs.addAll([1800, 1800, 1800, 2000, 2520, 2520, 2520]);
    final p = s.paceSeconds!;
    expect(p.first, closeTo(1.8, 1e-9));
    expect(p.last, closeTo(2.52, 1e-9));
  });

  test('the numbers carry no verdict, however slow it gets', () {
    final s = SetStats()
      ..concentricMs.addAll([1000, 1000, 1000, 9000, 9000, 9000]);
    expect(s.paceSeconds!.last, closeTo(9.0, 1e-9));
    expect(s.concentricSeconds, [1.0, 1.0, 1.0, 9.0, 9.0, 9.0]);
  });

  test('errors accumulate per type without duplicate reps', () {
    final s = SetStats()
      ..addError('塌腕', 4, side: 'right')
      ..addError('塌腕', 6)
      ..addError('塌腕', 6)
      ..addError('耸肩', 6);
    expect(s.errors['塌腕']!.reps, [4, 6]);
    expect(s.errors['塌腕']!.side, 'right');
    expect(s.repsWithErrors, 2);
  });

  test('dispute marks the error type', () {
    final s = SetStats()
      ..addError('塌腕', 4)
      ..dispute('塌腕');
    expect(s.isDisputed('塌腕'), isTrue);
    expect(s.isDisputed('耸肩'), isFalse);
  });
}
