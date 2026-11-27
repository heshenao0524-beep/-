// Typed native-Dart geometry extracted from the ported evaluator's leaf methods (_elbow_angles,
// _elbow_height_geometry). Pure functions of (keypoints, image size, thresholds) with no evaluator
// state; semantics matched to the legacy layer and pinned by evaluator_geometry_test.dart via a
// differential check against the legacy evaluator over the replay corpus.
import 'dart:math' as math;

import '../numeric/scalars.dart';

/// One detected person's keypoints as parallel x/y/visible arrays (COCO-17), plus person confidence.
class Keypoints {
  final List<double> x;
  final List<double> y;
  final List<double> visible;
  final double personConfidence;
  const Keypoints(this.x, this.y, this.visible, this.personConfidence);

  Vec2 point(int i) => Vec2(x[i], y[i]);

  bool _finiteAt(int i) =>
      x[i].isFinite && y[i].isFinite && visible[i].isFinite;
}

/// Per-side shoulder-normal offset and projected arm length (for the elbow-height rule).
class ElbowHeightGeometry {
  final double offsetPx;
  final double lengthPx;
  const ElbowHeightGeometry(this.offsetPx, this.lengthPx);
}

/// Anatomical shoulder→elbow→wrist included angles in image degrees, per side; null when a side's
/// triplet is not reliably observable. Mirrors legacy `_elbow_angles`.
///
/// [confidenceMin] is the rule's per-point floor (the caller supplies the keypoint_conf_min fallback).
/// [minimumSegmentLengthPx] gates degenerate (too-short) limbs. [triplets] is the configured
/// (side, [shoulder, elbow, wrist]) list; defaults to COCO left [5,7,9] / right [6,8,10].
Map<String, double?> elbowAngles(
  Keypoints? kp,
  int imageHeight,
  int imageWidth, {
  required double personConfMin,
  required double confidenceMin,
  required double minimumSegmentLengthPx,
  List<(String, List<int>)> triplets = const [
    ('left', [5, 7, 9]),
    ('right', [6, 8, 10]),
  ],
}) {
  final angles = <String, double?>{'left': null, 'right': null};
  if (kp == null || kp.personConfidence < personConfMin) return angles;
  for (final (side, indices) in triplets) {
    if (!_tripletObservable(kp, indices, imageHeight, imageWidth, confidenceMin)) {
      continue;
    }
    final a = kp.point(indices[0]);
    final b = kp.point(indices[1]);
    final c = kp.point(indices[2]);
    final upper = a - b;
    final forearm = c - b;
    final lenUpper = upper.norm;
    final lenForearm = forearm.norm;
    if (math.min(lenUpper, lenForearm) >= minimumSegmentLengthPx) {
      angles[side] =
          degrees(acosClamped(upper.dot(forearm) / (lenUpper * lenForearm)));
    }
  }
  return angles;
}

/// Shoulder-normal elbow offset and projected upper-arm length per side, for the elbow-height rule.
/// Mirrors legacy `_elbow_height_geometry`: shoulder vector SR→SL (indices 6→5), unit normal pointing
/// downward in image space, offset = arm · normal where arm is elbow minus the ipsilateral shoulder.
Map<String, ElbowHeightGeometry?> elbowHeightGeometry(
  Keypoints? kp,
  int imageHeight,
  int imageWidth, {
  required double personConfMin,
  required double confidenceMin,
  required double minimumShoulderWidthPx,
  required double minimumArmLengthPx,
}) {
  final out = <String, ElbowHeightGeometry?>{'left': null, 'right': null};
  if (kp == null || kp.personConfidence < personConfMin) return out;
  for (final (side, elbow) in const [('left', 7), ('right', 8)]) {
    final indices = [5, 6, elbow];
    if (!_tripletObservable(kp, indices, imageHeight, imageWidth, confidenceMin)) {
      continue;
    }
    final sL = kp.point(5); // pose[0]
    final sR = kp.point(6); // pose[1]
    final shoulder = sR - sL; // legacy: shoulder = pose[1] - pose[0]
    final width = shoulder.norm;
    final ipsiShoulder = side == 'left' ? sL : sR; // arm = pose[2] - pose[0 if left else 1]
    final arm = kp.point(elbow) - ipsiShoulder;
    final length = arm.norm;
    if (width < minimumShoulderWidthPx || length < minimumArmLengthPx) continue;
    // normal = [-shoulder.y, shoulder.x]/width, flipped so it points down (image y grows downward).
    var nx = -shoulder.y / width;
    var ny = shoulder.x / width;
    if (ny < 0) {
      nx = -nx;
      ny = -ny;
    }
    out[side] = ElbowHeightGeometry(arm.x * nx + arm.y * ny, length);
  }
  return out;
}

/// Four shoulder-relative elbow/wrist vectors projected into locked body axes and normalized by the
/// locked shoulder width (B0), flattened to 8 values. Mirrors legacy `_arm_pose`.
///
/// [arm] is the 6-point arm array in `required`-derived order:
/// [leftShoulder, leftElbow, leftWrist, rightShoulder, rightElbow, rightWrist].
/// [axis] is the locked unit horizontal body axis (ax, ay); [width] is the locked shoulder width B0.
/// Output order matches legacy reshape(-1): for each of (leftElbow, leftWrist, rightElbow, rightWrist)
/// relative to its ipsilateral shoulder, the (along-axis, along-perpendicular) pair.
List<double> armPose(List<Vec2> arm, Vec2 axis, double width) {
  // vectors = arm[[1,2,4,5]] - arm[[0,0,3,3]]
  final vectors = <Vec2>[
    arm[1] - arm[0],
    arm[2] - arm[0],
    arm[4] - arm[3],
    arm[5] - arm[3],
  ];
  // axes columns: col0 = axis = (ax, ay); col1 = perpendicular = (-ay, ax).
  // v @ axes = (v·col0, v·col1) = (v.x*ax + v.y*ay, v.x*(-ay) + v.y*ax).
  final out = <double>[];
  for (final v in vectors) {
    out.add((v.x * axis.x + v.y * axis.y) / width);
    out.add((v.x * -axis.y + v.y * axis.x) / width);
  }
  return out;
}

bool _tripletObservable(
  Keypoints kp,
  List<int> indices,
  int imageHeight,
  int imageWidth,
  double confidenceMin,
) {
  for (final i in indices) {
    if (!kp._finiteAt(i)) return false;
    if (kp.visible[i] < confidenceMin) return false;
    if (kp.x[i] < 0 || kp.y[i] < 0) return false;
    if (kp.x[i] >= imageWidth || kp.y[i] >= imageHeight) return false;
  }
  return true;
}
