// Typed native-Dart port of the evaluator's session-scale lock (_estimate_scale). Locks body scale
// (shoulder width B0) and roll axis from a stable window of shoulder observations, never from motion
// extrema; after locking, rejects large geometry changes. Semantics matched to the legacy layer and
// pinned differentially against the baseline golden's normalization.{shoulder_width_px,horizontal_axis}.
import 'dart:math' as math;

import '../numeric/scalars.dart';

/// Outcome of feeding one frame to the scale estimator: whether the frame is a usable (scale-valid)
/// motion sample, and the status reason when not.
class ScaleResult {
  final bool valid;
  final String reason;
  const ScaleResult(this.valid, this.reason);
}

/// Thresholds from the rules `normalization` block.
class ScaleConfig {
  final double minShoulderWidthPx;
  final double windowSec;
  final double minimumSpanSec;
  final int minimumSamples;
  final double maxRelativeMadSigma;
  final double maxRelativeP95P05;
  final double maxLockedScaleRatioChange;
  final double maxLockedAxisDeltaDeg;
  const ScaleConfig({
    required this.minShoulderWidthPx,
    required this.windowSec,
    required this.minimumSpanSec,
    required this.minimumSamples,
    required this.maxRelativeMadSigma,
    required this.maxRelativeP95P05,
    required this.maxLockedScaleRatioChange,
    required this.maxLockedAxisDeltaDeg,
  });
}

class _Sample {
  final double t;
  final double width;
  final Vec2 direction;
  const _Sample(this.t, this.width, this.direction);
}

/// Locks and guards the session shoulder-width scale and horizontal axis.
///
/// Mirrors legacy `_estimate_scale`: it never estimates endpoints from motion, only from a stable
/// pre-exercise shoulder window. Once locked, [width] and [axis] are frozen for the set.
class ScaleEstimator {
  final ScaleConfig config;

  /// Locked shoulder width B0 (null until locked). The reference axis is seeded by the caller.
  double? width;
  Vec2 axis;
  String status = 'ESTIMATING';
  final List<_Sample> _window = [];

  ScaleEstimator(this.config, {required Vec2 referenceAxis}) : axis = referenceAxis;

  int get sampleCount => _window.length;

  /// Shoulder-width samples currently in the estimation window (for the warmup stability check the
  /// auto-reference capture performs while scale is still being estimated).
  List<double> windowWidths() => [for (final s in _window) s.width];

  /// Feed one frame's left/right shoulder points at [timestamp]. [leftShoulder]/[rightShoulder] are
  /// the filtered-or-raw shoulder coordinates the caller selects (legacy passes the primary-required
  /// raw xy at the `left_shoulder`/`right_shoulder` indices).
  ScaleResult update(Vec2 leftShoulder, Vec2 rightShoulder, double timestamp) {
    final shoulder = leftShoulder - rightShoulder;
    final w = shoulder.norm;
    if (w < config.minShoulderWidthPx) {
      return const ScaleResult(false, 'shoulders_too_small');
    }
    var direction = Vec2(shoulder.x / w, shoulder.y / w);
    if (direction.x < 0) direction = Vec2(-direction.x, -direction.y);

    final locked = width;
    if (locked != null) {
      final ratioChange = (w / locked - 1).abs();
      final angle = degrees(acosClamped(direction.dot(axis)));
      if (ratioChange > config.maxLockedScaleRatioChange ||
          angle > config.maxLockedAxisDeltaDeg) {
        return const ScaleResult(false, 'session_geometry_changed');
      }
      return const ScaleResult(true, '');
    }

    _window.add(_Sample(timestamp, w, direction));
    // Match the baseline: evict only while the window is still OVER the minimum sample count AND the
    // oldest sample is beyond window_sec. The `len > minimumSamples` guard means a just-full window
    // (exactly minimumSamples) is never trimmed, so it can lock on the frame it first reaches the count.
    while (_window.length > config.minimumSamples &&
        timestamp - _window.first.t > config.windowSec) {
      _window.removeAt(0);
    }
    if (_window.length < config.minimumSamples ||
        timestamp - _window.first.t < config.minimumSpanSec) {
      status = 'ESTIMATING';
      return const ScaleResult(false, 'estimating_body_scale');
    }
    final widths = [for (final s in _window) s.width];
    final reference = median(widths);
    final relativeMad =
        1.4826 * median([for (final x in widths) (x - reference).abs()]) / reference;
    final relativeRange =
        (quantile(widths, 0.95) - quantile(widths, 0.05)) / reference;
    if (relativeMad > config.maxRelativeMadSigma ||
        relativeRange > config.maxRelativeP95P05) {
      status = 'UNSTABLE';
      return const ScaleResult(false, 'body_scale_unstable');
    }
    final mx = median([for (final s in _window) s.direction.x]);
    final my = median([for (final s in _window) s.direction.y]);
    final axisNorm = math.sqrt(mx * mx + my * my);
    if (axisNorm <= 0) {
      return const ScaleResult(false, 'body_axis_unavailable');
    }
    width = reference;
    axis = Vec2(mx / axisNorm, my / axisNorm);
    status = 'LOCKED';
    return const ScaleResult(true, '');
  }
}
