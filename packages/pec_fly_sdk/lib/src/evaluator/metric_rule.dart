// `type: metric_threshold` rule: one library metric, one phase window, one aggregate, one comparison.
// The engine owns evidence gating, left/right pooling, UNKNOWN reasons and de-duplication; a rule
// only names a metric and its dimensionless thresholds, so a new exercise or error needs no new
// engine code when its metric is already in the library.
import 'dart:math' as math;

import '../numeric/scalars.dart';
import 'metrics.dart';

const metricRuleType = 'metric_threshold';

const _phases = {'effort', 'return', 'full_rep'};
const _aggregates = {'max', 'min', 'phase_median', 'duration_over'};
const _operators = {'>=', '<=', '>', '<'};
const _sidesModes = {'any_fail', 'both_required'};
const _knownKeys = {
  'type', 'enabled', 'feedback_enabled', 'metric', 'phase', 'aggregate', 'operator', 'threshold',
  'recovery', 'min_duration_sec', 'baseline', 'sides', 'supported_views', 'confidence_min',
  'evidence', 'view_offset', 'feedback', 'reason', 'status', 'validation_ready', 'note',
};

class MetricRuleError extends ArgumentError {
  MetricRuleError(String rule, String detail) : super('metric_threshold "$rule": $detail');
}

/// Parsed, validated `metric_threshold` rule.
class MetricRule {
  final String name;
  final String metric;
  final MetricSpec spec;
  final String phase;
  final String aggregate;
  final String operator;
  final double threshold;
  final double? recovery;
  final double minDurationSec;
  final bool baselineSetup;
  final String sidesMode;
  final List<String> supportedViews;
  final double confidenceMin;
  final int minSamples;
  final double minCoverage;
  final double maxIntervalSec;
  final Map<String, double> viewOffset;
  final String feedback;
  final bool feedbackEnabled;

  MetricRule._(
    this.name,
    this.metric,
    this.spec,
    this.phase,
    this.aggregate,
    this.operator,
    this.threshold,
    this.recovery,
    this.minDurationSec,
    this.baselineSetup,
    this.sidesMode,
    this.supportedViews,
    this.confidenceMin,
    this.minSamples,
    this.minCoverage,
    this.maxIntervalSec,
    this.viewOffset,
    this.feedback,
    this.feedbackEnabled,
  );

  /// True when this block is a metric_threshold rule (regardless of enabled).
  static bool isMetricRule(Object? block) => block is Map && block['type'] == metricRuleType;

  factory MetricRule.parse(String name, Map<dynamic, dynamic> m) {
    Never bad(String detail) => throw MetricRuleError(name, detail);
    final unknown = m.keys.where((k) => !_knownKeys.contains(k)).toList();
    if (unknown.isNotEmpty) bad('unknown field(s) $unknown');
    if (m['enabled'] is! bool) bad('enabled must be a boolean');

    final metric = m['metric'];
    final spec = metric is String ? metricLibrary[metric] : null;
    if (spec == null) bad('metric "$metric" is not in the metric library');
    final phase = m['phase'];
    if (phase is! String || !_phases.contains(phase)) bad('phase must be one of $_phases');
    final aggregate = m['aggregate'];
    if (aggregate is! String || !_aggregates.contains(aggregate)) {
      bad('aggregate must be one of $_aggregates');
    }
    final operator = m['operator'];
    if (operator is! String || !_operators.contains(operator)) {
      bad('operator must be one of $_operators');
    }
    double finite(Object? v, String key) {
      if (v is! num || !v.isFinite) bad('$key must be a finite number');
      return v.toDouble();
    }

    final threshold = finite(m['threshold'], 'threshold');
    final sides = m['sides'] ?? 'any_fail';
    if (sides is! String || !_sidesModes.contains(sides)) {
      bad('sides must be one of $_sidesModes');
    }
    final views = m['supported_views'];
    if (views is! List ||
        views.isEmpty ||
        views.any((v) => v is! String || v.isEmpty) ||
        views.toSet().length != views.length) {
      bad('supported_views must be a non-empty list of distinct view names');
    }

    double? recovery;
    var minDuration = 0.0;
    var baselineSetup = false;
    if (aggregate == 'duration_over') {
      recovery = finite(m['recovery'], 'recovery');
      minDuration = finite(m['min_duration_sec'], 'min_duration_sec');
      if (minDuration <= 0) bad('min_duration_sec must be positive');
      // The operator states when the rule PASSES. For ">=" a failure is the value dropping below
      // the threshold, so the latch releases only once it climbs back above `recovery` (> threshold).
      // For "<=" a failure is the value rising above the threshold, so release is below it.
      final passesWhenHigh = operator == '>=' || operator == '>';
      if (passesWhenHigh ? recovery <= threshold : recovery >= threshold) {
        bad('recovery must lie on the passing side of threshold (hysteresis)');
      }
      final baseline = m['baseline'];
      if (baseline != null && baseline != 'setup_median') bad('baseline must be setup_median');
      baselineSetup = baseline == 'setup_median';
    } else if (m.containsKey('recovery') ||
        m.containsKey('min_duration_sec') ||
        m.containsKey('baseline')) {
      bad('recovery/min_duration_sec/baseline apply only to aggregate duration_over');
    }

    final evidence = (m['evidence'] as Map?) ?? const {};
    final samples = finite(evidence['min_samples'] ?? 5, 'evidence.min_samples');
    final coverage = finite(evidence['min_coverage'] ?? 0.8, 'evidence.min_coverage');
    final interval = finite(evidence['max_interval_sec'] ?? 0.1, 'evidence.max_interval_sec');
    if (samples < 1 || coverage <= 0 || coverage > 1 || interval <= 0) {
      bad('evidence needs min_samples>=1, 0<min_coverage<=1, max_interval_sec>0');
    }
    final confidence = finite(m['confidence_min'] ?? 0.5, 'confidence_min');
    if (confidence < 0 || confidence > 1) bad('confidence_min must be within [0,1]');

    final offsets = <String, double>{};
    final rawOffsets = m['view_offset'];
    if (rawOffsets != null) {
      if (rawOffsets is! Map) bad('view_offset must be an object');
      for (final e in rawOffsets.entries) {
        if (!views.contains(e.key)) bad('view_offset key "${e.key}" is not a supported view');
        offsets[e.key as String] = finite(e.value, 'view_offset.${e.key}');
      }
    }

    final feedback = m['feedback'];
    if (feedback != null && feedback is! String) bad('feedback must be a string');
    final feedbackEnabled = m['feedback_enabled'] ?? false;
    if (feedbackEnabled is! bool) bad('feedback_enabled must be a boolean');

    return MetricRule._(
      name,
      metric as String,
      spec,
      phase,
      aggregate,
      operator,
      threshold,
      recovery,
      minDuration,
      baselineSetup,
      sides,
      List.unmodifiable(views.cast<String>()),
      confidence,
      samples.toInt(),
      coverage,
      interval,
      Map.unmodifiable(offsets),
      (feedback as String?) ?? '',
      feedbackEnabled,
    );
  }

  /// Threshold in effect for [view] (the shared threshold plus an optional per-view correction).
  double thresholdFor(String view) => threshold + (viewOffset[view] ?? 0.0);

  /// True when [value] is on the passing side of the comparison.
  bool passes(double value, double limit) => switch (operator) {
    '>=' => value >= limit,
    '<=' => value <= limit,
    '>' => value > limit,
    _ => value < limit,
  };
}

/// One timestamped per-side observation retained for a rule.
class MetricSample {
  final double t;
  final double? left;
  final double? right;
  final String phase;
  const MetricSample(this.t, this.left, this.right, this.phase);
  double? side(String s) => s == 'left' ? left : right;
}

String _message(MetricRule rule, String side) {
  if (rule.feedback.isEmpty) return '';
  final label = side == 'left' ? '左侧' : (side == 'right' ? '右侧' : '');
  return rule.feedback.replaceAll('{side}', label);
}

/// Evaluate [rule] over [samples] (already restricted to one repetition, ascending time).
/// [effortPhase]/[returnPhase] are the action's phase labels; [view] is the confirmed camera view;
/// [setupBaseline] is the per-side neutral value for baseline-subtracted metrics.
Map<String, Object?> evaluateMetricRule(
  MetricRule rule,
  List<MetricSample> samples, {
  required String view,
  required String effortPhase,
  required String returnPhase,
  Map<String, double?> setupBaseline = const {},
  bool complete = true,
}) {
  Map<String, Object?> unknown(String reason) => {
    'result': 'UNKNOWN',
    'reason': reason,
    'metric': rule.metric,
    'value': null,
    'threshold': rule.thresholdFor(view),
    'message': '',
  };
  if (!rule.supportedViews.contains(view)) return unknown('unsupported_or_unconfirmed_view');

  final wanted = switch (rule.phase) {
    'effort' => effortPhase,
    'return' => returnPhase,
    _ => null,
  };
  final window = [
    for (final s in samples)
      if (wanted == null || s.phase == wanted) s,
  ];
  if (window.isEmpty) return unknown('phase_not_observed');
  if (!complete && rule.aggregate != 'duration_over') return unknown('phase_in_progress');

  final limit = rule.thresholdFor(view);
  final perSide = <String, Map<String, Object?>>{};
  for (final side in const ['left', 'right']) {
    final base = rule.baselineSetup ? setupBaseline[side] : 0.0;
    if (base == null) {
      perSide[side] = {'result': 'UNKNOWN', 'reason': 'baseline_not_ready'};
      continue;
    }
    final seen = [
      for (final s in window)
        if (s.side(side) != null) (s.t, s.side(side)! - base),
    ];
    if (seen.length < rule.minSamples) {
      perSide[side] = {'result': 'UNKNOWN', 'reason': 'insufficient_visibility'};
      continue;
    }
    if (seen.length / window.length < rule.minCoverage) {
      perSide[side] = {'result': 'UNKNOWN', 'reason': 'insufficient_observation_coverage'};
      continue;
    }
    final values = [for (final e in seen) e.$2];
    if (rule.aggregate == 'duration_over') {
      final r = _durationOver(rule, seen, limit);
      // A confirmed breach stays FAIL mid-rep; "no breach yet" is not a PASS until the rep completes.
      perSide[side] = !complete && r['result'] == 'PASS'
          ? {'result': 'UNKNOWN', 'reason': 'phase_in_progress'}
          : r;
      continue;
    }
    if (_maxGap(seen) > rule.maxIntervalSec + 1e-9) {
      perSide[side] = {'result': 'UNKNOWN', 'reason': 'insufficient_sample_continuity'};
      continue;
    }
    final value = switch (rule.aggregate) {
      'max' => values.reduce(math.max),
      'min' => values.reduce(math.min),
      _ => median(values),
    };
    perSide[side] = {
      'result': rule.passes(value, limit) ? 'PASS' : 'FAIL',
      'value': value,
    };
  }

  final results = [for (final s in perSide.values) s['result']];
  final failed = [
    for (final e in perSide.entries)
      if (e.value['result'] == 'FAIL') e.key,
  ];
  String result;
  if (failed.isNotEmpty && (rule.sidesMode == 'any_fail' || failed.length == 2)) {
    result = 'FAIL';
  } else if (results.every((r) => r == 'PASS')) {
    result = 'PASS';
  } else {
    result = 'UNKNOWN';
  }

  final reportSide = failed.length == 1 ? failed.first : null;
  final values = [
    for (final s in perSide.values)
      if (s['value'] is num) (s['value'] as num).toDouble(),
  ];
  return {
    'result': result,
    'reason': result == 'UNKNOWN'
        ? (perSide.values.firstWhere(
              (s) => s['result'] == 'UNKNOWN',
              orElse: () => const {'reason': 'insufficient_visibility'},
            )['reason'])
        : '',
    'metric': rule.metric,
    'value': values.isEmpty
        ? null
        : (failed.isNotEmpty
              ? _worst(rule, [for (final s in failed) (perSide[s]!['value'] as num).toDouble()])
              : _worst(rule, values)),
    'threshold': limit,
    'direction': reportSide,
    'sides': perSide,
    'message': result == 'FAIL' ? _message(rule, reportSide ?? '') : '',
  };
}

/// Largest time gap between consecutive observed samples.
double _maxGap(List<(double, double)> seen) {
  var gap = 0.0;
  for (var i = 1; i < seen.length; i++) {
    gap = math.max(gap, seen[i].$1 - seen[i - 1].$1);
  }
  return gap;
}

/// The value furthest on the failing side of the comparison, so the report shows the worst case.
double _worst(MetricRule rule, List<double> values) {
  final highIsGood = rule.operator == '>=' || rule.operator == '>';
  return highIsGood ? values.reduce(math.min) : values.reduce(math.max);
}

/// Hysteresis state machine: the condition must hold past [limit] continuously for min_duration_sec
/// before it counts, and stays latched until the value returns past the recovery level.
Map<String, Object?> _durationOver(MetricRule rule, List<(double, double)> seen, double limit) {
  final high = rule.operator == '>=' || rule.operator == '>';
  // For a rule written as "pass when value <= limit", failure means the value rose above it.
  final failsWhenAbove = !high;
  bool breach(double v) => !rule.passes(v, limit);
  bool recovered(double v) => failsWhenAbove ? v <= rule.recovery! : v >= rule.recovery!;
  double? since;
  var latched = false;
  var longest = 0.0;
  for (var i = 0; i < seen.length; i++) {
    final (t, v) = seen[i];
    final gap = i > 0 ? t - seen[i - 1].$1 : 0.0;
    if (gap > rule.maxIntervalSec + 1e-9) {
      since = null;
      latched = false;
    }
    if (breach(v)) {
      since ??= t;
      final held = t - since;
      if (held > longest) longest = held;
      if (held >= rule.minDurationSec - 1e-9) latched = true;
    } else if (recovered(v)) {
      since = null;
      latched = false;
    }
  }
  return {
    'result': longest >= rule.minDurationSec - 1e-9 ? 'FAIL' : 'PASS',
    'value': longest,
    'latched': latched,
  };
}
