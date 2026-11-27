// Metric library for `metric_threshold` rules. Every metric is a pure function of one frame of
// keypoints and the session-locked body scales, and returns a dimensionless ratio (never pixels or
// absolute angles) so one threshold set can serve the front and left/right oblique cameras:
//   - vertical quantities are divided by the torso's vertical length (camera-yaw invariant when the
//     phone is upright),
//   - horizontal quantities are divided by the shoulder width (both shrink together in yaw),
//   - arm straightness is dimensionless but NOT view-invariant: it is 1 only for a collinear arm and
//     otherwise changes with camera yaw (foreshortening), so thresholds need per-view calibration.
// A metric returns null when its keypoints are not reliably observable; it never returns zero for
// missing data.
import 'geometry.dart';

const _leftShoulder = 5,
    _rightShoulder = 6,
    _leftElbow = 7,
    _rightElbow = 8,
    _leftWrist = 9,
    _rightWrist = 10,
    _leftHip = 11,
    _rightHip = 12;

/// Body scales locked for the set. Null until the estimators have locked.
class MetricScales {
  /// Shoulder width in pixels (session B0).
  final double? shoulderWidth;

  /// Vertical torso length in pixels: |shoulder-center.y - hip-center.y|.
  final double? torsoLength;
  const MetricScales({this.shoulderWidth, this.torsoLength});
}

/// One metric value per side (`left`/`right`), or a single `both` value for bilateral metrics.
class MetricValue {
  final double? left;
  final double? right;
  const MetricValue(this.left, this.right);
  double? side(String name) => name == 'left' ? left : right;
}

typedef MetricFn = MetricValue Function(Keypoints kp, MetricScales scales, double confidenceMin);

/// Keypoint indices a metric depends on, used for the per-metric visibility gate.
class MetricSpec {
  final MetricFn compute;
  final String scale; // 'torso' | 'shoulder_width' | 'none'
  final bool bilateral;
  final List<String> segments;
  const MetricSpec(this.compute, this.scale, this.bilateral, this.segments);
}

bool _ok(Keypoints kp, int i, double confMin) =>
    kp.x[i].isFinite && kp.y[i].isFinite && kp.visible[i].isFinite && kp.visible[i] >= confMin;

/// Vertical torso length in pixels from the two shoulders and two hips; null when unobserved.
double? torsoLengthPx(Keypoints kp, double confMin) {
  if (![_leftShoulder, _rightShoulder, _leftHip, _rightHip].every((i) => _ok(kp, i, confMin))) {
    return null;
  }
  final shoulder = (kp.y[_leftShoulder] + kp.y[_rightShoulder]) / 2;
  final hip = (kp.y[_leftHip] + kp.y[_rightHip]) / 2;
  final length = (shoulder - hip).abs();
  return length.isFinite && length > 0 ? length : null;
}

/// Arm straightness |SW| / (|SE| + |EW|); 1 when the arm is straight in the image. Dimensionless but
/// view-dependent: a bent arm reads higher when the camera compresses its bend direction.
MetricValue _armStraightness(Keypoints kp, MetricScales s, double c) {
  double? side(int sh, int el, int wr) {
    if (![sh, el, wr].every((i) => _ok(kp, i, c))) return null;
    final upper = (kp.point(el) - kp.point(sh)).norm;
    final fore = (kp.point(wr) - kp.point(el)).norm;
    if (upper + fore <= 0) return null;
    return (kp.point(wr) - kp.point(sh)).norm / (upper + fore);
  }

  return MetricValue(
    side(_leftShoulder, _leftElbow, _leftWrist),
    side(_rightShoulder, _rightElbow, _rightWrist),
  );
}

/// (shoulder.y - point.y) / torso length; positive when the point is above the shoulder.
MetricValue _riseOverTorso(Keypoints kp, MetricScales s, double c, int leftIdx, int rightIdx) {
  final torso = s.torsoLength;
  if (torso == null || torso <= 0) return const MetricValue(null, null);
  double? side(int sh, int pt) {
    if (!_ok(kp, sh, c) || !_ok(kp, pt, c)) return null;
    return (kp.y[sh] - kp.y[pt]) / torso;
  }

  return MetricValue(side(_leftShoulder, leftIdx), side(_rightShoulder, rightIdx));
}

MetricValue _wristRise(Keypoints kp, MetricScales s, double c) =>
    _riseOverTorso(kp, s, c, _leftWrist, _rightWrist);

MetricValue _elbowRise(Keypoints kp, MetricScales s, double c) =>
    _riseOverTorso(kp, s, c, _leftElbow, _rightElbow);

/// Wrist-to-wrist distance over shoulder width (both horizontal, shrink together under yaw).
MetricValue _wristGap(Keypoints kp, MetricScales s, double c) {
  final width = s.shoulderWidth;
  if (width == null || width <= 0 || !_ok(kp, _leftWrist, c) || !_ok(kp, _rightWrist, c)) {
    return const MetricValue(null, null);
  }
  final gap = (kp.point(_leftWrist) - kp.point(_rightWrist)).norm / width;
  return MetricValue(gap, gap);
}

/// Image-plane shoulder-to-elbow length over shoulder width, per side. An upper arm pointing along
/// the camera axis (elbow sent back or forward) foreshortens, so the value drops.
MetricValue _upperArmLength(Keypoints kp, MetricScales s, double c) {
  final width = s.shoulderWidth;
  if (width == null || width <= 0) return const MetricValue(null, null);
  double? side(int sh, int el) {
    if (!_ok(kp, sh, c) || !_ok(kp, el, c)) return null;
    return (kp.point(el) - kp.point(sh)).norm / width;
  }

  return MetricValue(side(_leftShoulder, _leftElbow), side(_rightShoulder, _rightElbow));
}

/// Shoulder elevation above the hip over torso length. The relaxed baseline is subtracted by the
/// rule, so the rule sees a change from the set's own neutral posture.
MetricValue _shoulderElevation(Keypoints kp, MetricScales s, double c) {
  final torso = s.torsoLength;
  if (torso == null || torso <= 0) return const MetricValue(null, null);
  double? side(int sh, int hip) {
    if (!_ok(kp, sh, c) || !_ok(kp, hip, c)) return null;
    return (kp.y[hip] - kp.y[sh]) / torso;
  }

  return MetricValue(side(_leftShoulder, _leftHip), side(_rightShoulder, _rightHip));
}

const Map<String, MetricSpec> metricLibrary = {
  'arm_straightness': MetricSpec(_armStraightness, 'none', false, ['shoulder', 'elbow', 'wrist']),
  'wrist_rise_over_torso': MetricSpec(
    _wristRise,
    'torso',
    false,
    ['shoulder', 'wrist'],
  ),
  'elbow_rise_over_torso': MetricSpec(
    _elbowRise,
    'torso',
    false,
    ['shoulder', 'elbow'],
  ),
  'wrist_gap_over_shoulder_width': MetricSpec(_wristGap, 'shoulder_width', true, ['wrist']),
  'upper_arm_over_shoulder_width': MetricSpec(
    _upperArmLength,
    'shoulder_width',
    false,
    ['shoulder', 'elbow'],
  ),
  'shoulder_elevation_over_torso': MetricSpec(
    _shoulderElevation,
    'torso',
    false,
    ['shoulder', 'hip'],
  ),
};
