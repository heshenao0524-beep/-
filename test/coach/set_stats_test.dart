import 'package:flutter_lina/coach/set_stats.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  SetStats timed(List<int> ms, {int from = 1}) {
    final s = SetStats();
    for (var i = 0; i < ms.length; i++) {
      s.addConcentric(from + i, ms[i]);
    }
    return s;
  }

  test('pace needs six timed reps, fewer gives nothing to compare', () {
    expect(timed([1800, 1800, 1800, 3000, 3000]).paceSeconds, isNull);
  });

  test('pace is the plain average of the first three and the last three', () {
    final p = timed([1800, 1800, 1800, 2000, 2520, 2520, 2520]).paceSeconds!;
    expect(p.first, closeTo(1.8, 1e-9));
    expect(p.last, closeTo(2.52, 1e-9));
  });

  test('the numbers carry no verdict, however slow it gets', () {
    final s = timed([1000, 1000, 1000, 9000, 9000, 9000]);
    expect(s.paceSeconds!.last, closeTo(9.0, 1e-9));
    expect(s.timedReps.map((e) => e.$2), [1.0, 1.0, 1.0, 9.0, 9.0, 9.0]);
  });

  test('a rep with no time is a gap, not a shift of the others', () {
    // 第 5 次拿不到时长（暂停后接着做）：其余的仍然对着自己的次数。
    final s = SetStats()
      ..addConcentric(1, 1000)
      ..addConcentric(2, 1100)
      ..addConcentric(3, 1200)
      ..addConcentric(4, 1300)
      ..addConcentric(6, 1500)
      ..addConcentric(7, 1600);
    expect(s.timedReps.map((e) => e.$1), [1, 2, 3, 4, 6, 7]);
    expect(s.concentricMsByRep.containsKey(5), isFalse);
  });

  test('timing the same rep twice keeps the latest', () {
    final s = SetStats()
      ..addConcentric(3, 1000)
      ..addConcentric(3, 1400);
    expect(s.timedReps, [(3, 1.4)]);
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

  test('trimming to what he really did drops the later times and errors', () {
    final s = SetStats()
      ..addConcentric(6, 1500)
      ..addConcentric(7, 1600)
      ..addConcentric(8, 1700)
      ..addError('塌腕', 5)
      ..addError('塌腕', 8)
      ..addError('耸肩', 8);
    s.trimAfter(7);
    expect(s.timedReps.map((e) => e.$1), [6, 7]);
    expect(s.errors['塌腕']!.reps, [5]);
    expect(s.errors.containsKey('耸肩'), isFalse, reason: '只剩第 8 次的错误，整条去掉');
  });

  test('a disputed error survives the trim, his denial still counts', () {
    final s = SetStats()
      ..addError('塌腕', 8)
      ..dispute('塌腕');
    s.trimAfter(7);
    expect(s.isDisputed('塌腕'), isTrue);
  });
}
