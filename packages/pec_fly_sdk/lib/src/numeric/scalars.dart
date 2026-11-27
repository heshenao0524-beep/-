// Native-Dart numeric primitives replacing the NumPy-emulation helpers used by the ported evaluator.
// Semantics are matched exactly to the legacy layer (and thus to NumPy) and pinned by numeric/*_test.dart:
//   - median / quantile use linear interpolation on the sorted sample (numpy default 'linear').
//   - round() is banker's rounding (round-half-to-even), matching the legacy _round.
// These operate on typed `double`/`List<double>`; callers pass plain values, not dynamic arrays.
import 'dart:math' as math;

/// 2D vector as (x, y). Avoids `List<double>` allocation churn in the hot per-frame path.
class Vec2 {
  final double x, y;
  const Vec2(this.x, this.y);

  Vec2 operator +(Vec2 o) => Vec2(x + o.x, y + o.y);
  Vec2 operator -(Vec2 o) => Vec2(x - o.x, y - o.y);
  Vec2 operator *(double s) => Vec2(x * s, y * s);
  double dot(Vec2 o) => x * o.x + y * o.y;
  double get norm => math.sqrt(x * x + y * y);
}

/// Clamp [v] into [lo, hi]. Matches NumPy clip / Dart num.clamp.
double clipd(double v, double lo, double hi) => v < lo ? lo : (v > hi ? hi : v);

/// Degrees from radians.
double degrees(double radians) => radians * 180.0 / math.pi;

/// exp(x) - 1, matching NumPy expm1 (the legacy EMA alpha uses -expm1(-dt/tau)).
double expm1(double x) => math.exp(x) - 1;

/// asin with the argument clamped to [-1, 1], as the evaluator always wraps it.
double asinClamped(double v) => math.asin(clipd(v, -1.0, 1.0));

/// acos with the argument clamped to [-1, 1].
double acosClamped(double v) => math.acos(clipd(v, -1.0, 1.0));

/// Round-half-to-even (banker's rounding), matching the legacy _round and Python round().
int roundHalfEven(double v) {
  final floor = v.floor();
  final frac = v - floor;
  if (frac == 0.5) return floor.isEven ? floor : floor + 1;
  return v.round();
}

/// Linear-interpolation quantile of [values] at [q] in [0,1] — NumPy's default method.
/// Returns NaN for an empty input (matching the legacy _quantileScalar).
double quantile(List<double> values, double q) {
  if (values.isEmpty) return double.nan;
  final v = List<double>.of(values)..sort();
  final index = (v.length - 1) * q;
  final lo = index.floor();
  final hi = index.ceil();
  return v[lo] + (v[hi] - v[lo]) * (index - lo);
}

/// Median via the linear quantile at 0.5.
double median(List<double> values) => quantile(values, 0.5);

/// Element-wise median across a list of equal-length vectors (axis=0 median).
List<double> medianAxis0(List<List<double>> rows) {
  if (rows.isEmpty) return const [];
  final n = rows.first.length;
  return List<double>.generate(n, (j) => median([for (final r in rows) r[j]]));
}

/// Arithmetic mean. Returns NaN for empty input (matching the legacy _mean).
double mean(List<double> values) {
  if (values.isEmpty) return double.nan;
  var s = 0.0;
  for (final x in values) {
    s += x;
  }
  return s / values.length;
}

/// Sum.
double sum(List<double> values) {
  var s = 0.0;
  for (final x in values) {
    s += x;
  }
  return s;
}

/// Peak-to-peak (max - min). Throws on empty, like the legacy _ptp over a non-empty window.
double ptp(List<double> values) {
  var lo = values.first, hi = values.first;
  for (final x in values) {
    if (x < lo) lo = x;
    if (x > hi) hi = x;
  }
  return hi - lo;
}

/// Consecutive first differences, length n-1.
List<double> diff(List<double> values) =>
    [for (var i = 1; i < values.length; i++) values[i] - values[i - 1]];

/// Max consecutive gap, or [fallback] when fewer than 2 samples — matches `max(np.diff(...), default=0)`.
double maxDiff(List<double> times, {double fallback = 0}) {
  if (times.length < 2) return fallback;
  var m = times[1] - times[0];
  for (var i = 2; i < times.length; i++) {
    final d = times[i] - times[i - 1];
    if (d > m) m = d;
  }
  return m;
}

/// Fraction of elements satisfying [test] — the `np.mean(boolean_array)` idiom.
double fractionWhere(List<double> values, bool Function(double) test) {
  if (values.isEmpty) return double.nan;
  var c = 0;
  for (final x in values) {
    if (test(x)) c++;
  }
  return c / values.length;
}
