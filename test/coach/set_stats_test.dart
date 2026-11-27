import 'package:flutter_lina/coach/set_stats.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('fatigue needs six reps', () {
    final s = SetStats()..concentricMs.addAll([1800, 1800, 1800, 3000, 3000]);
    expect(s.fatigue, Fatigue.none);
  });

  test('fatigue none when speed is steady', () {
    final s = SetStats()
      ..concentricMs.addAll([1800, 1850, 1900, 1900, 1950, 2000]);
    expect(s.fatigue, Fatigue.none);
  });

  test('fatigue rising at 25 percent slower', () {
    // 前 3 次均值 1800，最近 3 次均值 2250，慢 25%
    final s = SetStats()
      ..concentricMs.addAll([1800, 1800, 1800, 2250, 2250, 2250]);
    expect(s.fatigue, Fatigue.rising);
  });

  test('fatigue high at 40 percent slower', () {
    final s = SetStats()
      ..concentricMs.addAll([1800, 1800, 1800, 2520, 2520, 2520]);
    expect(s.fatigue, Fatigue.high);
  });

  test('thresholds are configurable', () {
    final s = SetStats(fatigueRising: 0.5, fatigueHigh: 0.9)
      ..concentricMs.addAll([1800, 1800, 1800, 2520, 2520, 2520]);
    expect(s.fatigue, Fatigue.none);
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
