// Pin the native-Dart numeric primitives to the exact NumPy semantics the ported evaluator relies on.
// A local reference (deliberately recomputing the same linear-interpolation / banker's-rounding rules
// a second way) cross-checks the production primitives over many randomized inputs, so a semantic drift
// is caught here before it can change a replay field.
import 'dart:math' as math;

import 'package:pec_fly_sdk/src/numeric/scalars.dart';
import 'package:test/test.dart';

// Independent reference quantile (same numpy 'linear' rule, written separately from scalars.dart).
double refQuantile(List<double> xs, double q) {
  final v = List<double>.of(xs)..sort();
  final idx = (v.length - 1) * q;
  final lo = idx.floor(), hi = idx.ceil();
  return v[lo] + (v[hi] - v[lo]) * (idx - lo);
}

void main() {
  test('quantile matches a known hand table', () {
    expect(quantile([1, 2, 3, 4], 0.5), closeTo(2.5, 1e-15));
    expect(quantile([1, 2, 3, 4], 0.05), closeTo(1.15, 1e-15));
    expect(quantile([1, 2, 3, 4], 0.95), closeTo(3.85, 1e-15));
    expect(quantile([10], 0.5), 10);
    expect(quantile(const [], 0.5).isNaN, isTrue);
  });

  test('median equals quantile(0.5) and handles even/odd', () {
    expect(median([3, 1, 2]), 2);
    expect(median([4, 1, 3, 2]), closeTo(2.5, 1e-15));
  });

  test('quantile equals the independent reference over randomized inputs', () {
    final rng = math.Random(20261029);
    for (var t = 0; t < 5000; t++) {
      final n = 1 + rng.nextInt(40);
      final xs = List<double>.generate(n, (_) => rng.nextDouble() * 200 - 100);
      for (final q in [0.0, 0.05, 0.25, 0.5, 0.75, 0.95, 1.0]) {
        expect(quantile(xs, q), closeTo(refQuantile(xs, q), 1e-12), reason: 'n=$n q=$q');
      }
    }
  });

  test('round-half-to-even (banker rounding)', () {
    expect(roundHalfEven(0.5), 0);
    expect(roundHalfEven(1.5), 2);
    expect(roundHalfEven(2.5), 2);
    expect(roundHalfEven(3.5), 4);
    expect(roundHalfEven(-0.5), 0);
    expect(roundHalfEven(-1.5), -2);
    expect(roundHalfEven(2.4), 2);
    expect(roundHalfEven(2.6), 3);
  });

  test('clip / degrees / asin-acos clamping', () {
    expect(clipd(5, 0, 1), 1);
    expect(clipd(-5, 0, 1), 0);
    expect(clipd(0.5, 0, 1), 0.5);
    expect(degrees(math.pi), closeTo(180, 1e-12));
    expect(asinClamped(2.0), closeTo(math.pi / 2, 1e-12)); // clamped to 1
    expect(acosClamped(-2.0), closeTo(math.pi, 1e-12)); // clamped to -1
  });

  test('ptp / diff / maxDiff / mean / sum', () {
    expect(ptp([3, 7, 1, 9, 2]), 8);
    expect(diff([1, 4, 9]), [3, 5]);
    expect(maxDiff([0.0, 0.1, 0.35]), closeTo(0.25, 1e-12));
    expect(maxDiff([1.0]), 0);
    expect(mean([2, 4, 6]), 4);
    expect(sum([2, 4, 6]), 12);
    expect(mean(const []).isNaN, isTrue);
  });

  test('medianAxis0 medians each column', () {
    expect(
      medianAxis0([
        [1, 10],
        [3, 20],
        [2, 30],
      ]),
      [2, 20],
    );
  });

  test('fractionWhere matches np.mean(boolean)', () {
    expect(fractionWhere([1, 2, 3, 4], (v) => v > 2), closeTo(0.5, 1e-15));
    expect(fractionWhere([5, 5, 5], (v) => v >= 5), 1.0);
    expect(fractionWhere(const [], (v) => true).isNaN, isTrue);
  });

  test('Vec2 arithmetic, dot and norm', () {
    const a = Vec2(3, 4);
    const b = Vec2(1, 2);
    expect((a - b).x, 2);
    expect((a - b).y, 2);
    expect(a.dot(b), 11);
    expect(a.norm, closeTo(5, 1e-15));
  });
}
