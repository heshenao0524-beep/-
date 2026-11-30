// Strict-typed native-Dart port of the pec-fly evaluator. Ported from the clean Python blueprint with
// the delivery-Dart baseline as the numeric oracle (replay parity to 1e-8). Replaces the Map<String,
// dynamic> + NumPy-emulation legacy port. Reuses the verified primitives in numeric/ and geometry.
//
// Pec fly and seated chest press share observation, reversal segmentation and shoulder rules.
import 'dart:collection';
import 'dart:math' as math;

import '../numeric/scalars.dart';
import 'config.dart';
import 'error_severity.dart';
import 'geometry.dart';
import 'metric_rule.dart';
import 'metrics.dart';
import 'models.dart';
import 'scale_estimator.dart';
import 'shoulder_shrug.dart';

/// Bounded FIFO retaining the last [capacity] items (deque with maxlen).
class Ring<T> {
  final int capacity;
  final ListQueue<T> _q = ListQueue<T>();
  Ring(this.capacity);
  void add(T v) {
    _q.addLast(v);
    if (_q.length > capacity) _q.removeFirst();
  }

  void clear() => _q.clear();
  int get length => _q.length;
  bool get isEmpty => _q.isEmpty;
  bool get isNotEmpty => _q.isNotEmpty;
  T get first => _q.first;
  T get last => _q.last;
  List<T> toList() => _q.toList(growable: false);
  Iterable<T> get items => _q;
  Iterable<T> get reversed sync* {
    for (var i = _q.length - 1; i >= 0; i--) {
      yield _q.elementAt(i);
    }
  }
}

/// The pec-fly evaluator. One instance per locked trainee per set.
class TypedPecFlyEvaluator {
  final PecFlyConfig cfg;
  /// Confirmed camera view; 'unknown' stays unconfirmed so view-gated rules report UNKNOWN.
  final String observationView;
  final int trackId;

  // --- scale / normalization ---
  late ScaleEstimator scale;

  // --- bounded history of processed frames (maxlen 4096, matching baseline) ---
  final Ring<HistoryRow> history = Ring<HistoryRow>(4096);

  // --- arm-pose reference capture state ---
  late Ring<List<Vec2>> armRaw; // raw 6-point arm samples (maxlen raw_median_frames)
  late Ring<List<Vec2>> armSamples; // filtered-input samples (maxlen median_window_frames)
  List<Vec2>? armFiltered; // EMA-filtered 6-point arm pose
  double? armTime;
  OpenCandidate? openCandidate;
  OpenReference? openReference;

  // --- auto reference window ---
  final List<(double, List<double>, List<Vec2>)> autoReferenceWindow = [];
  List<double>? autoReferenceOrigin; // frozen initial pose (8 values)
  late String autoReferenceStatus;

  // --- primary-keypoint filter (shoulders+wrists) ---
  late Ring<List<Vec2>> samples; // maxlen median_window_frames
  List<Vec2>? filtered; // EMA-filtered primary points (len == required.length)
  double? lastTime;
  double? lastValid;
  int seen = 0;
  int good = 0;
  int repId = 0;
  int completedReps = 0;

  // --- segmentation state ---
  String phase = 'SEEK';
  String get effortPhase => cfg.phaseLabels[0];
  String get returnPhase => cfg.phaseLabels[1];
  HistoryRow? low;
  HistoryRow? high;
  HistoryRow? extreme;
  Endpoint? start;
  Endpoint? opened;
  Endpoint? closed;
  double? pending;
  HistoryRow? _wristReturn;
  // A small relative change in image-plane straightness, not a prescribed elbow angle.
  static const _firstPushStraightnessGain = .02;
  final List<HistoryRow?> _firstWristHome = [null, null];
  int? _countingSide;
  List<Vec2>? _lastWristPush;

  // --- rep summaries ---
  RepEvent? lastRep;
  RepEvent? currentRep;

  // --- generic metric_threshold rules ---
  // Torso length is locked once from a stable pre-exercise window (never from motion extrema) and
  // frozen for the set. Per-frame values live on HistoryRow.metricValues.
  final List<(double, double)> _torsoWindow = [];
  double? torsoLength;
  final Map<String, List<(double, double?, double?)>> _metricSetup = {};

  // --- rule-specific carried state ---
  Map<String, Object?>? elbowCheck; // flexion live
  final Map<String, double> elbowHeightScales = {};
  final List<Map<int, List<double>>> flexionReferences = [];
  final Set<(int, int)> flexionReferenceIds = {};
  Map<int, List<double>> flexionCurves = {};

  // The reusable rule owns geometry; this adapter owns causal pec-fly progress.
  ShoulderShrug? shrug;
  Map<String, Object?>? shrugCheck;
  int? _shrugStartFrame;
  double? _shrugOpenGap;
  double? _shrugCloseGap;
  Map<String, Object?>? _shrugFailure;
  ShrugAccumulator? _shrugAccumulator;
  (int, double?, double)? _shrugContext;
  double? _shrugUntil;

  // --- shoulder-tilt state ---
  late Ring<List<Vec2>> shoulderPoints; // maxlen 5
  late Ring<List<Vec2>> shoulderHips; // maxlen 5
  final List<(double, double)> shoulderSetupSamples = [];
  double? shoulderLastSample;
  double? shoulderLastHip;
  double? shoulderLastPoint;
  ShoulderReference? shoulderReference;
  bool shoulderSetupBlocked = false;
  bool shoulderSetupPrompted = false;
  (int, int)? shoulderSummaryKey;
  Map<String, Object?>? shoulderSummaryCache;
  Map<String, Object?>? shoulderCheck;
  Map<String, Object?>? shoulderPhase; // live closing-phase scoring state (start_frame/gap_*/failure/check)

  TypedPecFlyEvaluator(this.cfg, {this.trackId = 1, String view = 'unknown'})
      : observationView = view {
    armRaw = Ring<List<Vec2>>(cfg.armRawMedianFrames);
    armSamples = Ring<List<Vec2>>(cfg.medianWindowFrames);
    samples = Ring<List<Vec2>>(cfg.medianWindowFrames);
    shoulderPoints = Ring<List<Vec2>>(5);
    shoulderHips = Ring<List<Vec2>>(5);
    autoReferenceStatus = cfg.autoReferenceEnabled ? 'WAITING_FOR_STABLE_OPEN' : 'DISABLED';
    scale = ScaleEstimator(cfg.scaleConfig, referenceAxis: cfg.referenceAxis);
    if (cfg.shrugConfig != null) {
      shrug = ShoulderShrug(cfg.shrugConfig!);
    }
    _reset(resetScale: cfg.autoScale);
  }

  // Convenience accessors mirroring the baseline's locked scale.
  double? get width => scale.width;
  Vec2 get axis => scale.axis;
  String get scaleStatus => scale.status;
  int get scaleSampleCount => scale.sampleCount;

  /// Reset a discontinuous observation segment without switching the target ID.
  void _reset({bool resetScale = false}) {
    samples.clear();
    history.clear();
    filtered = null;
    lastValid = null;
    phase = 'SEEK';
    currentRep = null;
    lastRep = null; // delivery _reset clears last_rep unconditionally, not only on scale reset
    flexionReferences.clear();
    flexionReferenceIds.clear();
    flexionCurves = {};
    elbowCheck = null;
    low = high = extreme = null;
    start = opened = closed = null;
    _wristReturn = null;
    _firstWristHome.fillRange(0, 2, null);
    _countingSide = null;
    _lastWristPush = null;
    pending = null;
    _torsoWindow.clear();
    torsoLength = null;
    _metricSetup.clear();
    armRaw.clear();
    armSamples.clear();
    armFiltered = null;
    armTime = null;
    openCandidate = null;
    autoReferenceWindow.clear();
    autoReferenceOrigin = null;
    _resetShoulderTilt();
    shrug?.reset();
    shrugCheck = null;
    _shrugStartFrame = null;
    _shrugOpenGap = _shrugCloseGap = null;
    _shrugFailure = null;
    _shrugAccumulator = null;
    _shrugContext = null;
    _shrugUntil = null;
    if (resetScale) {
      elbowHeightScales.clear();
      if (lastTime != null) {
        autoReferenceStatus =
            cfg.realtimeEnabled ? 'WAITING_FOR_STABLE_OPEN' : 'INVALIDATED_RESTART_SET';
      }
      openReference = null;
      scale = ScaleEstimator(cfg.scaleConfig, referenceAxis: cfg.referenceAxis);
      scale.status = 'ESTIMATING';
    }
  }

  void _resetShoulderTilt() {
    shoulderPoints.clear();
    shoulderHips.clear();
    shoulderSetupSamples.clear();
    shoulderLastSample = null;
    shoulderLastHip = null;
    shoulderLastPoint = null;
    shoulderReference = null;
    shoulderSetupBlocked = false;
    shoulderSetupPrompted = false;
    shoulderSummaryKey = null;
    shoulderSummaryCache = null;
    shoulderCheck = null;
    shoulderPhase = null;
  }

  double get radius => cfg.radius;

  // ===========================================================================================
  // Per-frame arm-pose reference tracking + the main update() pipeline.
  // Ported from Python update/_update_arm_pose/_arm_pose; delivery-Dart is the numeric oracle.
  // Arm poses are 6-point List<Vec2> [LS, LE, LW, RS, RE, RW] (keypoint indices 5,7,9,6,8,10).
  // ===========================================================================================

  static const List<int> _armIndices = [5, 7, 9, 6, 8, 10];

  /// Project a 6-point arm pose into locked body axes, normalized by width → flat 8 values.
  List<double> _armPose(List<Vec2> arm) => armPose(arm, scale.axis, scale.width!);

  Keypoints _keypoints(Map<dynamic, dynamic> person) {
    final k = person['keypoints'] as Map<dynamic, dynamic>;
    return Keypoints(
      (k['x'] as List).map((e) => (e as num).toDouble()).toList(),
      (k['y'] as List).map((e) => (e as num).toDouble()).toList(),
      (k['visible'] as List).map((e) => (e as num).toDouble()).toList(),
      (person['confidence'] as num).toDouble(),
    );
  }

  List<Vec2> _armPoints(Keypoints kp) => [for (final i in _armIndices) kp.point(i)];

  /// Component-wise (axis=0) median over a list of equal-length point rows.
  List<Vec2> _medianPoints(List<List<Vec2>> rows) {
    final n = rows.first.length;
    return [
      for (var i = 0; i < n; i++)
        Vec2(median([for (final r in rows) r[i].x]), median([for (final r in rows) r[i].y])),
    ];
  }

  /// Ports _update_arm_pose: keep opening evidence independent of the close-distance rule.
  void _updateArmPose(Keypoints kp, int frameIndex, double timestamp, int h, int w) {
    openCandidate = null;
    final quality = cfg.calibration['quality'] as Map<dynamic, dynamic>;
    final personConfMin = (quality['person_conf_min'] as num).toDouble();
    final kpConfMin = (quality['keypoint_conf_min'] as num).toDouble();
    final border = math.min(h, w) * cfg.imageBorderFraction;
    final arm = _armPoints(kp);
    final conf = [for (final i in _armIndices) kp.visible[i]];

    var valid = kp.personConfidence >= personConfMin;
    if (valid) {
      for (var i = 0; i < 6; i++) {
        final p = arm[i];
        if (!(p.x.isFinite && p.y.isFinite && conf[i].isFinite) ||
            conf[i] < kpConfMin ||
            p.x < border ||
            p.y < border ||
            p.x >= w - border ||
            p.y >= h - border) {
          valid = false;
          break;
        }
      }
    }
    if (!valid) {
      armRaw.clear();
      armSamples.clear();
      armFiltered = null;
      armTime = null;
      return;
    }
    armRaw.add(arm);
    armSamples.add(arm);
    final med = _medianPoints(armSamples.toList());
    if (armFiltered == null) {
      armFiltered = med;
    } else {
      final alpha = -expm1(-(timestamp - armTime!) / cfg.emaTauSec);
      armFiltered = [
        for (var i = 0; i < 6; i++) armFiltered![i] + (med[i] - armFiltered![i]) * alpha,
      ];
    }
    armTime = timestamp;
    openCandidate = OpenCandidate(
      rawPose: _medianPoints(armRaw.toList()),
      frameIndex: frameIndex,
      timestampSec: timestamp,
      samples: armRaw.length,
      currentPose: arm,
    );
  }

  /// Consume one timestamped frame and the detected people, returning the row and any events.
  (HistoryRow, List<RepEvent>) update(
    int frameIndex,
    double timestampSec,
    List<Map<dynamic, dynamic>> people,
    List<int> imageShape,
  ) {
    if (!timestampSec.isFinite || (lastTime != null && timestampSec <= lastTime!)) {
      throw ArgumentError('Acquisition/decoder timestamps must be finite and strictly increasing.');
    }
    lastTime = timestampSec;
    final events = <RepEvent>[];
    if (lastValid != null && timestampSec - lastValid! > cfg.maxGapSec) {
      final event = finish(status: 'observation_gap');
      if (event != null) events.add(event);
    }
    seen += 1;

    final h = imageShape[0];
    final w = imageShape[1];
    final row = HistoryRow(
      frameIndex: frameIndex,
      timestampSec: timestampSec,
      trackId: trackId,
      valid: false,
      reason: 'target_not_tracked',
    );

    Map<dynamic, dynamic>? targetMap;
    for (final person in people) {
      if (person['track_id'] == trackId) {
        targetMap = person;
        break;
      }
    }
    final target = targetMap == null ? null : _keypoints(targetMap);

    // 记录本帧主关键点平均置信度（visible 即模型置信度），供有效重复的置信度闸门使用。
    // 目标缺失时保持 null；计次侧对无数据的重复不做抑制，避免凭空判定。
    if (target != null) {
      final finite = [
        for (final i in cfg.indices)
          if (target.visible[i].isFinite) target.visible[i],
      ];
      row.meanKeypointConfidence =
          finite.isEmpty ? null : finite.reduce((a, b) => a + b) / finite.length;
    }

    openCandidate = null;
    if (cfg.needsOpenReference) {
      if (target != null) {
        _updateArmPose(target, frameIndex, timestampSec, h, w);
      } else {
        armRaw.clear();
        armSamples.clear();
        armFiltered = null;
        armTime = null;
      }
    }
    row.armReferenceSample = openCandidate?.currentPose;

    final coordinates = cfg.calibration['coordinates'] as Map<dynamic, dynamic>;
    if (!cfg.autoScale &&
        (h != (coordinates['height'] as num).toInt() || w != (coordinates['width'] as num).toInt())) {
      row.reason = 'insufficient_view_resolution_mismatch';
    } else if (target != null) {
      final quality = cfg.calibration['quality'] as Map<dynamic, dynamic>;
      final personConfMin = (quality['person_conf_min'] as num).toDouble();
      final kpConfMin = (quality['keypoint_conf_min'] as num).toDouble();
      final prim = [for (final i in cfg.indices) target.point(i)];
      final primConf = [for (final i in cfg.indices) target.visible[i]];
      var valid = target.personConfidence >= personConfMin;
      if (valid) {
        for (var i = 0; i < prim.length; i++) {
          final p = prim[i];
          if (!(p.x.isFinite && p.y.isFinite && primConf[i].isFinite) ||
              primConf[i] < kpConfMin ||
              p.x < 0 ||
              p.y < 0 ||
              p.x >= w ||
              p.y >= h) {
            valid = false;
            break;
          }
        }
      }
      row.reason = valid ? '' : 'low_quality_primary_keypoints';

      if (valid && cfg.autoScale) {
        final li = cfg.required.indexOf('left_shoulder');
        final ri = cfg.required.indexOf('right_shoulder');
        final res = scale.update(prim[li], prim[ri], timestampSec);
        valid = res.valid;
        row.reason = res.reason;
        if (!valid && scale.width == null) {
          lastValid = timestampSec; // stable-size warmup is observed, never scored
        }
      }

      if (valid) {
        samples.add(prim);
        final med = _medianPoints(samples.toList());
        if (filtered == null) {
          filtered = med;
        } else {
          final alpha = -expm1(-(timestampSec - lastValid!) / cfg.emaTauSec);
          filtered = [
            for (var i = 0; i < med.length; i++) filtered![i] + (med[i] - filtered![i]) * alpha,
          ];
        }
        lastValid = timestampSec;

        final lw = cfg.required.indexOf('left_wrist');
        final rw = cfg.required.indexOf('right_wrist');
        final ls = cfg.required.indexOf('left_shoulder');
        final rs = cfg.required.indexOf('right_shoulder');
        final axis = scale.axis;
        final width = scale.width!;
        if (cfg.projection != null) {
          final projection = cfg.projection!;
          final up = Vec2(axis.y, -axis.x);
          double signal(List<Vec2> points, int side) {
            final (point, origin, direction, _, _) = projection.sides[side];
            final delta = points[point] - points[origin];
            return (delta.dot(axis) * direction.x + delta.dot(up) * direction.y) / width;
          }

          final left = signal(filtered!, 0), right = signal(filtered!, 1);
          row.dRaw = (signal(prim, 0) + signal(prim, 1)) / 2;
          row.dFiltered = (left + right) / 2;
          row.qLeft = projection.progress(0, left);
          row.qRight = projection.progress(1, right);
          row.q = (row.qLeft! + row.qRight!) / 2;
          if (projection.countingWristTravelMin != null) {
            row.countingWrists = [
              for (final (shoulder, elbow, wrist) in [(ls, 7, lw), (rs, 8, rw)])
                _countingWrist(target, elbow, prim[shoulder], prim[wrist],
                    filtered![wrist] - filtered![shoulder], kpConfMin, w, h),
            ];
          }
          row.valid = true;
        } else if (cfg.usesEffortCycle) {
          final left = (filtered![lw] - filtered![ls]).norm / width;
          final right = (filtered![rw] - filtered![rs]).norm / width;
          row.dRaw = ((prim[lw] - prim[ls]).norm + (prim[rw] - prim[rs]).norm) / (2 * width);
          row.dFiltered = (left + right) * 0.5;
          double sideProgress(String side, double value) {
            final refs = (cfg.calibration['side_progress'] as Map)[side] as Map;
            final lo = (refs['distance_retracted_ref'] as num).toDouble();
            final hi = (refs['distance_extended_ref'] as num).toDouble();
            return (value - lo) / (hi - lo);
          }

          row.qLeft = sideProgress('left', left);
          row.qRight = sideProgress('right', right);
          row.q = (row.qLeft! + row.qRight!) * 0.5;
          row.valid = true;
        } else {
          final rawD = ((prim[lw] - prim[rw]).dot(axis)).abs() / width;
          final distance = ((filtered![lw] - filtered![rw]).dot(axis)).abs() / width;
          final progress = (cfg.openRef - distance) / cfg.span;
          row.valid = true;
          row.dRaw = rawD;
          row.dFiltered = distance;
          row.q = progress;

          if (cfg.needsOpenReference && openCandidate != null) {
            row.openingPose = _armPose(armFiltered!);
          }

          final center = (filtered![ls] + filtered![rs]) * 0.5;
          final sideProgress = cfg.calibration['side_progress'] as Map<dynamic, dynamic>;
          for (final side in const ['left', 'right']) {
            final wi = cfg.required.indexOf('${side}_wrist');
            final radiusPx = ((filtered![wi] - center).dot(axis)).abs() / width;
            final refSide = sideProgress[side] as Map<dynamic, dynamic>;
            final rOpen = (refSide['r_open_ref'] as num).toDouble();
            final rClose = (refSide['r_close_ref'] as num).toDouble();
            final qv = (rOpen - radiusPx) / (rOpen - rClose);
            if (side == 'left') {
              row.qLeft = qv;
            } else {
              row.qRight = qv;
            }
          }
        }
        good += 1;
      }
    }
    if (!row.valid && scale.width != null) {
      openCandidate = null;
    }
    row.seen = seen;
    row.good = good;

    final referenceBefore = openReference;
    _autoCaptureOpenReference(row);
    row.openReferenceCaptured = referenceBefore == null && openReference != null;

    final compensation = cfg.ruleEnabled('elbow_flexion_compensation');
    final elbowRule = compensation
        ? cfg.ruleFor('elbow_flexion_compensation')
        : cfg.ruleFor('elbow_angle_min');
    final elbowEnabled = (elbowRule['enabled'] as bool?) ?? false;
    if (elbowEnabled) {
      final quality = cfg.calibration['quality'] as Map<dynamic, dynamic>;
      Map<String, double?> angles = const {'left': null, 'right': null};
      if (row.valid) {
        angles = elbowAngles(
          target,
          h,
          w,
          personConfMin: (quality['person_conf_min'] as num).toDouble(),
          confidenceMin:
              ((elbowRule['confidence_min'] as num?) ?? (quality['keypoint_conf_min'] as num))
                  .toDouble(),
          minimumSegmentLengthPx: (elbowRule['minimum_segment_length_px'] as num).toDouble(),
        );
      }
      row.leftElbowAngleDeg = angles['left'];
      row.rightElbowAngleDeg = angles['right'];
      if (compensation) {
        double? referenceGap;
        if (openReference != null && scale.width != null) {
          final pose = openReference!.rawPose;
          referenceGap = ((pose[2] - pose[5]).dot(scale.axis)).abs() / scale.width!;
        }
        row.elbowFlexionProgress =
            (row.dFiltered != null && referenceGap != null && referenceGap > 0)
            ? 1 - row.dFiltered! / referenceGap
            : null;
      }
    }

    if (cfg.ruleEnabled('shoulder_tilt')) {
      shoulderCheck = _shoulderTilt(target, timestampSec, h, w);
      shoulderCheck!['active'] =
          phase == effortPhase ||
          (cfg.ruleFor('shoulder_tilt')['evaluation_mode'] == 'full_rep' && phase == returnPhase);
      row.shoulderTilt = Map<String, Object?>.from(shoulderCheck!);
    }

    if (cfg.ruleEnabled('elbow_height_open')) {
      row.elbowHeightGeometry = _elbowHeightGeometryRow(target, h, w);
    }

    if (cfg.metricRules.isNotEmpty) {
      row.metricValues = _observeMetrics(target, timestampSec, row.valid);
    }

    final openRule = cfg.ruleFor('open_range');
    if (openRule['metric'] == 'shoulder_elbow_open_angle_deg') {
      row.openingAnglesDeg = _openingAnglesFor(target, h, w);
    }

    if (shrug != null) {
      row.shoulderShrug = shrug!.observe(
        target,
        timestampSec,
        up: Vec2(axis.y, -axis.x),
        scale: width,
        frameValid: row.valid,
        captureAllowed: phase == 'SEEK' && openCandidate != null,
        view: observationView,
        imageHeight: h,
        imageWidth: w,
      );
    }
    history.add(row);
    if (row.valid) {
      final minimum = cfg.projection?.countingWristTravelMin;
      final event = minimum == null ? _segment(row) : _segmentWristTravel(row, minimum);
      if (event != null) events.add(event);
    } else {
      pending = null;
    }

    row.phase = row.valid ? phase : 'UNKNOWN';
    if (cfg.realtimeEnabled) {
      _updateOpeningFeedback(row);
    }
    _updateShoulderFeedback(row);
    if (shrug != null) {
      shrugCheck = start == null ? shrug!.evaluate([], complete: false)
          : _shrugSummary(start!, closed, row.timestampSec, complete: false);
      shrugCheck!['rep_id'] = repId + 1;
    }
    if (compensation) {
      elbowCheck = _flexionLive(row);
    }
    return (row, events);
  }

  /// Lock the vertical torso length from a stable pre-exercise window, then evaluate every enabled
  /// metric_threshold rule for this frame. Returns rule name -> {left,right}; empty values mean the
  /// frame is not reliably observable for that rule.
  Map<String, Map<String, double?>> _observeMetrics(Keypoints? target, double t, bool frameValid) {
    final out = <String, Map<String, double?>>{};
    if (target == null || !frameValid) {
      _torsoWindow.clear();
      return out;
    }
    final confMin = ((cfg.calibration['quality'] as Map)['keypoint_conf_min'] as num).toDouble();
    if (torsoLength == null) {
      final px = torsoLengthPx(target, confMin);
      if (px == null) {
        _torsoWindow.clear();
      } else {
        _torsoWindow.add((t, px));
        _torsoWindow.removeWhere((e) => t - e.$1 > 1.0 + 1e-9);
        final span = t - _torsoWindow.first.$1;
        final values = [for (final e in _torsoWindow) e.$2];
        if (span >= 0.6 && values.length >= 12) {
          final mid = median(values);
          final spread = quantile(values, .95) - quantile(values, .05);
          if (mid > 0 && spread / mid <= 0.15) torsoLength = mid;
        }
      }
    }
    final scales = MetricScales(shoulderWidth: width, torsoLength: torsoLength);
    for (final rule in cfg.metricRules) {
      final v = rule.spec.compute(target, scales, rule.confidenceMin);
      out[rule.name] = {'left': v.left, 'right': v.right};
      // Samples outside any repetition (SEEK) form the relaxed setup baseline.
      if (phase == 'SEEK') {
        final setup = _metricSetup.putIfAbsent(rule.name, () => []);
        setup.add((t, v.left, v.right));
        setup.removeWhere((e) => t - e.$1 > 1.0 + 1e-9);
      }
    }
    return out;
  }

  /// Per-rule neutral baseline: median of the last second of pre-rep samples, per side.
  Map<String, double?> _setupBaseline(String rule) {
    final setup = _metricSetup[rule] ?? const [];
    double? side(int i) {
      final vs = [
        for (final e in setup)
          if ((i == 0 ? e.$2 : e.$3) != null) (i == 0 ? e.$2 : e.$3)!,
      ];
      return vs.length >= 5 ? median(vs) : null;
    }

    return {'left': side(0), 'right': side(1)};
  }

  Map<String, double?> _openingAnglesFor(Keypoints? target, int h, int w) =>
      _anglesFor(target, h, w, cfg.ruleFor('open_range'));

  Map<String, double?> _anglesFor(Keypoints? target, int h, int w, Map<dynamic, dynamic> rule) {
    final quality = cfg.calibration['quality'] as Map<dynamic, dynamic>;
    final triplets = <(String, List<int>)>[
      for (final t in (rule['keypoint_triplets'] as List))
        ((t as List)[0] as String, (t[1] as List).map((e) => (e as num).toInt()).toList()),
    ];
    return elbowAngles(
      target,
      h,
      w,
      personConfMin: (quality['person_conf_min'] as num).toDouble(),
      confidenceMin: (rule['confidence_min'] as num).toDouble(),
      minimumSegmentLengthPx: (rule['minimum_segment_length_px'] as num).toDouble(),
      triplets: triplets,
    );
  }

  Map<String, ElbowHeightGeometry?> _elbowHeightGeometryRow(Keypoints? target, int h, int w) {
    final rule = cfg.ruleFor('elbow_height_open');
    final quality = cfg.calibration['quality'] as Map<dynamic, dynamic>;
    return elbowHeightGeometry(
      target,
      h,
      w,
      personConfMin: (quality['person_conf_min'] as num).toDouble(),
      confidenceMin: (rule['confidence_min'] as num).toDouble(),
      minimumShoulderWidthPx: (rule['minimum_shoulder_width_px'] as num).toDouble(),
      minimumArmLengthPx: (rule['minimum_arm_length_px'] as num).toDouble(),
    );
  }

  /// open_range angle-metric summary: per-triplet median over the ±window, any reliable angle below
  /// threshold fails, both reliable and >= threshold passes, else UNKNOWN; never averages sides.
  /// Ported from the already-typed delivery-Dart openingAngleSummary.
  Map<String, Object?> openingAngleSummary(
    Endpoint? opened,
    String status,
    double coverage, {
    bool preview = false,
  }) {
    const ruleName = 'open_range';
    final rule = cfg.ruleFor(ruleName);
    final gatePolicy = cfg.rules['gate_policy'] as Map<dynamic, dynamic>;
    final check = <String, Object?>{
      'result': 'UNKNOWN',
      'reason': 'opening_endpoint_not_confirmed',
      'metric': rule['metric'],
      'unit': 'deg',
      'value': null,
      'angles_deg': <double?>[null, null],
      'threshold': rule['threshold'],
      'upper_deg': rule['upper_deg'],
      'validation_ready': false,
      'message': '',
    };
    if (!(rule['supported_views'] as List).contains(observationView)) {
      return {...check, 'reason': 'unsupported_or_unconfirmed_view'};
    }
    if (preview || opened == null || !opened.observed) return check;
    if (!const ['complete_reversal_confirmed', 'complete_settled_return'].contains(status)) {
      return {...check, 'reason': 'incomplete_motion_cycle'};
    }
    if (coverage < (gatePolicy['observation_coverage_min'] as num)) {
      return {...check, 'reason': 'insufficient_observation_coverage'};
    }
    if (cfg.rangeReady[ruleName] != true) {
      return {...check, 'reason': 'opening_angle_scoring_disabled'};
    }
    final rows = history.toList();
    final center = opened.timestampSec;
    final r = (rule['window_half_width_sec'] as num).toDouble();
    if (rows.isEmpty ||
        rows.first.timestampSec > center - r + 1e-9 ||
        rows.last.timestampSec < center + r - 1e-9) {
      return {...check, 'reason': 'incomplete_opening_angle_window'};
    }
    final window = rows.where((row) => (row.timestampSec - center).abs() <= r + 1e-9).toList();
    final angles = <double?>[];
    final samples = <int>[];
    Map<String, double?>? anglesFor(HistoryRow row) => row.openingAnglesDeg;
    for (final side in const ['left', 'right']) {
      final good = window.where((row) => anglesFor(row)?[side] is num).toList();
      samples.add(good.length);
      final enough =
          good.length >= (rule['minimum_valid_samples'] as num) &&
          good.length >= window.length * (rule['minimum_window_coverage'] as num) &&
          good.last.timestampSec - good.first.timestampSec >=
              (rule['minimum_observed_span_sec'] as num) - 1e-9 &&
          List.generate(
            good.length - 1,
            (i) => good[i + 1].timestampSec - good[i].timestampSec,
          ).every((dt) => dt <= (rule['maximum_sample_interval_sec'] as num) + 1e-9);
      angles.add(enough ? median([for (final row in good) anglesFor(row)![side]!]) : null);
    }
    final valid = angles.whereType<double>().toList();
    final failed = valid.any((a) => a < (rule['threshold'] as num) - 1e-9);
    final result = failed ? 'FAIL' : (angles.contains(null) ? 'UNKNOWN' : 'PASS');
    return {
      ...check,
      'result': result,
      'reason': result == 'UNKNOWN' ? 'insufficient_opening_angle_observation' : '',
      'value': valid.isEmpty ? null : valid.reduce(math.min),
      'angles_deg': angles,
      'valid_samples': samples,
      'evidence_time_sec': center,
      'message': failed ? rule['feedback'] : '',
    };
  }

  // ===========================================================================================
  // Automatic opening-reference capture. Ported from capture_open_reference /
  // _auto_capture_open_reference; delivery-Dart is the numeric oracle. pec-fly only.
  // ===========================================================================================

  /// Flat-8 shoulder-relative pose for the 6-point arm using the supplied axis/width (warmup may
  /// recompute them from the shoulders when scale isn't locked). Layout matches geometry.armPose:
  /// per vector (LE,LW,RE,RW) a (along-axis, perpendicular) pair.
  List<double> _projectArm(List<Vec2> xy, Vec2 axis, double width) {
    final perp = Vec2(-axis.y, axis.x);
    final out = <double>[];
    for (final (eIdx, sIdx) in const [(1, 0), (2, 0), (4, 3), (5, 3)]) {
      final v = xy[eIdx] - xy[sIdx];
      out.add(v.dot(axis) / width);
      out.add(v.dot(perp) / width);
    }
    return out;
  }

  double _col0(List<double> pose, int i) => pose[2 * i];
  double _col1Abs(List<double> pose, int i) => pose[2 * i + 1].abs();

  Map<String, Object?> captureOpenReference({String source = 'explicit_capture', int? frameIndex}) {
    if (openReference != null) {
      return {'captured': false, 'reason': 'fixed_reference_already_captured'};
    }
    if (openCandidate == null) {
      return {'captured': false, 'reason': 'shoulders_elbows_wrists_not_observable'};
    }
    if (observationView != 'front') {
      return {'captured': false, 'reason': 'unsupported_or_unconfirmed_view'};
    }

    var candidateRaw = openCandidate!.rawPose;
    var candidateFrame = openCandidate!.frameIndex;
    var candidateTs = openCandidate!.timestampSec;
    var candidateSamples = openCandidate!.samples;
    List<Vec2>? candidateCurrent = openCandidate!.currentPose;

    if (frameIndex != null) {
      HistoryRow? anchor;
      for (final r in history.items) {
        if (r.frameIndex == frameIndex) {
          anchor = r;
          break;
        }
      }
      if (anchor == null || history.last.timestampSec < anchor.timestampSec + radius) {
        return {'captured': false, 'reason': 'reviewed_reference_context_not_observed'};
      }
      final window = [
        for (final r in history.items)
          if ((r.timestampSec - anchor.timestampSec).abs() <= radius) r,
      ];
      final poses = [
        for (final r in window)
          if (r.armReferenceSample != null) r.armReferenceSample!,
      ];
      final minimum = frameIndex == 0 ? 2 : 3;
      if (poses.length < minimum || poses.length != window.length) {
        return {'captured': false, 'reason': 'reviewed_reference_pose_not_observable'};
      }
      candidateRaw = _medianPoints(poses);
      candidateFrame = frameIndex;
      candidateTs = anchor.timestampSec;
      candidateSamples = poses.length;
      candidateCurrent = null;
    } else {
      if (candidateSamples < 3) {
        return {'captured': false, 'reason': 'insufficient_reference_samples'};
      }
    }

    final recovered = source.startsWith('automatic_observed_open');
    if (recovered) {
      if (scale.width == null) {
        return {'captured': false, 'reason': 'body_scale_required_for_recovery'};
      }
      final pose = _armPose(candidateRaw);
      final orientation = (candidateRaw[0] - candidateRaw[3]).dot(scale.axis) >= 0 ? 1 : -1;
      final o = orientation.toDouble();
      final outward = [
        _col0(pose, 0) * o,
        _col0(pose, 1) * o,
        _col0(pose, 2) * -o,
        _col0(pose, 3) * -o,
      ];
      final config = cfg.autoReferenceConfig;
      final wristMin = (config['minimum_wrist_outward_B0'] as num).toDouble();
      final elbowMin = (config['minimum_elbow_outward_B0'] as num).toDouble();
      final vertMax = (config['maximum_vertical_offset_B0'] as num).toDouble();
      final vertical = [
        for (var i = 0; i < 4; i++) _col1Abs(pose, i),
      ].reduce((a, b) => a > b ? a : b);
      if (!(math.min(outward[1], outward[3]) >= wristMin &&
          math.min(outward[0], outward[2]) >= elbowMin &&
          vertical <= vertMax)) {
        return {'captured': false, 'reason': 'recovered_open_geometry_not_observable'};
      }
    }

    openReference = OpenReference(
      rawPose: candidateRaw,
      frameIndex: candidateFrame,
      timestampSec: candidateTs,
      samples: candidateSamples,
      currentPose: candidateCurrent,
      view: observationView,
      source: source,
      scope: recovered ? 'observed_open_only' : 'initial_target',
      capturePhase: phase,
    );
    autoReferenceStatus = recovered ? 'CAPTURED_OBSERVED_OPEN' : 'CAPTURED';
    autoReferenceWindow.clear();
    lastRep = null;
    return {
      'captured': true,
      'frame_index': candidateFrame,
      'timestamp_sec': candidateTs,
      'samples': candidateSamples,
      'source': source,
    };
  }

  void _autoCaptureOpenReference(HistoryRow row) {
    final allowRecovery = (cfg.autoReferenceConfig['recover_observed_open'] as bool?) ?? false;
    if (!cfg.autoReferenceEnabled ||
        !cfg.needsOpenReference ||
        openReference != null ||
        (!allowRecovery &&
            (autoReferenceStatus == 'MISSED_INITIAL_OPEN' ||
                autoReferenceStatus == 'INVALIDATED_RESTART_SET'))) {
      return;
    }
    final config = cfg.autoReferenceConfig;
    final warming = row.reason == 'estimating_body_scale';
    if ((!row.valid && !warming) || openCandidate == null || observationView != 'front') {
      autoReferenceWindow.clear();
      return;
    }
    if (warming) {
      final widths = scale.windowWidths();
      final medianWidth = median(widths);
      final mad = 1.4826 * median([for (final x in widths) (x - medianWidth).abs()]) / medianWidth;
      final range = (quantile(widths, 0.95) - quantile(widths, 0.05)) / medianWidth;
      if (mad > cfg.scaleConfig.maxRelativeMadSigma ||
          range > cfg.scaleConfig.maxRelativeP95P05) {
        autoReferenceWindow.clear();
        return;
      }
    }

    final xy = openCandidate!.rawPose;
    Vec2 axis;
    double width;
    if (scale.width == null) {
      final shoulder = xy[0] - xy[3];
      width = shoulder.norm;
      final sign = shoulder.x >= 0 ? 1.0 : -1.0;
      axis = Vec2(shoulder.x / width * sign, shoulder.y / width * sign);
    } else {
      axis = scale.axis;
      width = scale.width!;
    }
    final pose = _projectArm(xy, axis, width);
    final orientation = (xy[0] - xy[3]).dot(axis) >= 0 ? 1 : -1;
    final o = orientation.toDouble();
    final outward = [
      _col0(pose, 0) * o,
      _col0(pose, 1) * o,
      _col0(pose, 2) * -o,
      _col0(pose, 3) * -o,
    ];

    autoReferenceOrigin ??= List<double>.of(pose);

    final recovering =
        allowRecovery &&
        (phase != 'SEEK' ||
            autoReferenceStatus == 'MISSED_INITIAL_OPEN' ||
            autoReferenceStatus == 'INVALIDATED_RESTART_SET' ||
            autoReferenceStatus == 'WAITING_FOR_OBSERVED_OPEN');

    if (autoReferenceOrigin != null && !recovering) {
      final origin = autoReferenceOrigin!;
      var sumSq = 0.0;
      for (var i = 0; i < pose.length; i++) {
        final d = pose[i] - origin[i];
        sumSq += d * d;
      }
      final movement = math.sqrt(sumSq / pose.length);
      if (movement > (config['maximum_start_motion_B0'] as num).toDouble()) {
        autoReferenceWindow.clear();
        if (cfg.realtimeEnabled && phase == 'SEEK' && openReference == null) {
          autoReferenceOrigin = List<double>.of(pose);
          autoReferenceStatus = 'WAITING_FOR_STABLE_OPEN';
          return;
        }
        autoReferenceStatus = allowRecovery ? 'WAITING_FOR_OBSERVED_OPEN' : 'MISSED_INITIAL_OPEN';
        return;
      }
    }

    if (recovering &&
        !((phase == 'SEEK' && start == null && closed == null) ||
            (phase == returnPhase &&
                closed != null &&
                extreme != null &&
                (closed!.q! - extreme!.q!) >= cfg.reversalQ))) {
      autoReferenceWindow.clear();
      autoReferenceStatus = 'WAITING_FOR_OBSERVED_OPEN';
      return;
    }

    final wristMin = (config['minimum_wrist_outward_B0'] as num).toDouble();
    final elbowMin = (config['minimum_elbow_outward_B0'] as num).toDouble();
    final vertMax = (config['maximum_vertical_offset_B0'] as num).toDouble();
    final vertical = [
      for (var i = 0; i < 4; i++) _col1Abs(pose, i),
    ].reduce((a, b) => a > b ? a : b);
    final extended =
        math.min(outward[1], outward[3]) >= wristMin &&
        math.min(outward[0], outward[2]) >= elbowMin &&
        vertical <= vertMax;
    if (!extended) {
      autoReferenceWindow.clear();
      return;
    }

    if (!recovering && (phase == effortPhase || (closed != null && closed!.confirmedReversal))) {
      autoReferenceWindow.clear();
      autoReferenceStatus = 'MISSED_INITIAL_OPEN';
      return;
    }

    final window = autoReferenceWindow;
    if (window.isNotEmpty &&
        row.timestampSec - window.last.$1 >
            (config['maximum_sample_interval_sec'] as num).toDouble() + 1e-9) {
      window.clear();
    }
    window.add((row.timestampSec, pose, xy));
    final minSamples = (config['minimum_samples'] as num).toInt();
    final stableDur = (config['stable_duration_sec'] as num).toDouble();
    while (window.length > minSamples && row.timestampSec - window[1].$1 >= stableDur) {
      window.removeAt(0);
    }
    if (window.length < minSamples || window.last.$1 - window.first.$1 < stableDur) {
      return;
    }
    final posesFlat = [for (final v in window) v.$2];
    final medianPose = <double>[
      for (var j = 0; j < posesFlat.first.length; j++) median([for (final p in posesFlat) p[j]]),
    ];
    var maxRms = 0.0;
    for (final p in posesFlat) {
      var sq = 0.0;
      for (var j = 0; j < p.length; j++) {
        final d = p[j] - medianPose[j];
        sq += d * d;
      }
      final rms = math.sqrt(sq / p.length);
      if (rms > maxRms) maxRms = rms;
    }
    if (maxRms > (config['maximum_pose_rms_B0'] as num).toDouble()) return;
    final xys = [for (final v in window) v.$3];
    openCandidate!.rawPose = _medianPoints(xys);
    openCandidate!.samples = window.length;
    final source = recovering ? 'automatic_observed_open_stable' : 'automatic_stable_open';
    captureOpenReference(source: source);
  }

  // ===========================================================================================
  // Elbow-flexion-compensation rule (phase-aligned personal 2D elbow-angle change).
  // flexionCurves: Map<int bin, [leftMedian, rightMedian]>. flexionReferences: per-rep curves.
  // ===========================================================================================

  String _flexionMessage(List<String> kinds) {
    final mapping = (cfg.ruleFor('elbow_height_open')['left_right_mapping'] as String?) ?? 'unknown';
    final messages = <String>[];
    for (final kind in kinds) {
      if (kind == 'bilateral') {
        messages.add('左臂保持微屈，不要弯肘去推、右臂保持微屈，不要弯肘去推');
      } else {
        final side = mapping == 'coco'
            ? kind
            : (mapping == 'swapped' ? const {'left': 'right', 'right': 'left'}[kind] : null);
        final label = const {'left': '左臂', 'right': '右臂'}[side] ?? '单侧手臂（左右未确认）';
        messages.add('$label保持微屈，不要弯肘去推');
      }
    }
    return messages.join('、');
  }

  List<List<int>> _flexionReferenceIdsSorted() {
    final ids = flexionReferenceIds.map((e) => [e.$1, e.$2]).toList();
    ids.sort((a, b) {
      final c = a[0].compareTo(b[0]);
      return c != 0 ? c : a[1].compareTo(b[1]);
    });
    return ids;
  }

  Map<String, List<double>> _curveForOutput() => {
    for (final e in flexionCurves.entries) e.key.toString(): e.value,
  };

  Map<String, Object?> _flexionWindow(List<HistoryRow> window) {
    final rule = cfg.ruleFor('elbow_flexion_compensation');
    final check = <String, Object?>{
      'result': 'UNKNOWN',
      'message': '',
      'kinds': <String>[],
      'baseline_reps': flexionReferences.length,
      'baseline_ready': flexionCurves.isNotEmpty,
      'reason': 'baseline_not_ready',
      'valid_samples': 0,
    };
    if (!(rule['supported_views'] as List).contains(observationView)) {
      return {...check, 'reason': 'unsupported_or_unconfirmed_view'};
    }
    if (flexionCurves.isEmpty) return check;

    final pr = (rule['progress_range'] as List).map((e) => (e as num).toDouble()).toList();
    final binStep = (rule['progress_bin_step'] as num).toDouble();
    final good = <(double, List<double>, List<double>)>[];
    for (final row in window) {
      final p = row.elbowFlexionProgress;
      final left = row.leftElbowAngleDeg;
      final right = row.rightElbowAngleDeg;
      if (p == null || !(pr[0] <= p && p <= pr[1]) || left == null || right == null) continue;
      final base = flexionCurves[roundHalfEven(p / binStep)];
      if (base != null) good.add((row.timestampSec, [left, right], base));
    }
    final coverage = window.isNotEmpty ? good.length / window.length : 0.0;
    check['valid_samples'] = good.length;
    check['coverage'] = coverage;
    if (good.length < (rule['minimum_valid_samples'] as num) ||
        coverage < (rule['minimum_window_coverage'] as num) ||
        (good.isEmpty
            ? true
            : good.last.$1 - good.first.$1 < (rule['minimum_observed_span_sec'] as num) - 1e-9) ||
        maxDiff([for (final x in good) x.$1], fallback: 0) >
            (rule['maximum_sample_interval_sec'] as num) + 1e-9) {
      return {...check, 'reason': 'insufficient_paired_phase_observation'};
    }

    final change = (rule['flexion_change_deg'] as num).toDouble();
    final tolerance = (rule['other_side_tolerance_deg'] as num).toDouble();
    final gap = (rule['side_angle_difference_deg'] as num).toDouble();
    final deltas = [
      for (final g in good) [g.$2[0] - g.$3[0], g.$2[1] - g.$3[1]],
    ];
    final anglesRows = [for (final g in good) g.$2];
    final maskLeft = <bool>[],
        maskRight = <bool>[],
        maskBilateral = <bool>[],
        stableBoth = <bool>[];
    for (var i = 0; i < good.length; i++) {
      final dL = deltas[i][0], dR = deltas[i][1];
      final aL = anglesRows[i][0], aR = anglesRows[i][1];
      final flexedL = dL <= -change + 1e-9, flexedR = dR <= -change + 1e-9;
      final stableL = dL.abs() <= tolerance + 1e-9, stableR = dR.abs() <= tolerance + 1e-9;
      final separated = (aL - aR).abs() > gap + 1e-9;
      maskLeft.add(flexedL && stableR && separated);
      maskRight.add(flexedR && stableL && separated);
      maskBilateral.add(flexedL && flexedR);
      stableBoth.add(stableL && stableR);
    }
    final medDelta = medianAxis0(deltas);
    final medAngles = medianAxis0(anglesRows);
    final medGap = median([for (final r in anglesRows) (r[0] - r[1]).abs()]);
    final medianSupport = <String, bool>{
      'left': medDelta[0] <= -change + 1e-9 && medDelta[1].abs() <= tolerance + 1e-9 && medGap > gap + 1e-9,
      'right': medDelta[1] <= -change + 1e-9 && medDelta[0].abs() <= tolerance + 1e-9 && medGap > gap + 1e-9,
      'bilateral': medDelta[0] <= -change + 1e-9 && medDelta[1] <= -change + 1e-9,
    };
    final minFrac = (rule['minimum_consistent_fraction'] as num).toDouble();
    double meanBool(List<bool> m) => m.isEmpty ? 0.0 : m.where((v) => v).length / m.length;
    final kinds = <String>[];
    for (final entry in <String, List<bool>>{
      'left': maskLeft,
      'right': maskRight,
      'bilateral': maskBilateral,
    }.entries) {
      if (medianSupport[entry.key]! && meanBool(entry.value) > minFrac) kinds.add(entry.key);
    }
    final normal = (medDelta[0].abs() <= tolerance + 1e-9 && medDelta[1].abs() <= tolerance + 1e-9) &&
        meanBool(stableBoth) > minFrac;
    return {
      ...check,
      'result': kinds.isNotEmpty ? 'FAIL' : (normal ? 'PASS' : 'UNKNOWN'),
      'kinds': kinds,
      'reason': (kinds.isNotEmpty || normal) ? '' : 'borderline_or_inconsistent_compensation',
      'message': _flexionMessage(kinds),
      'angles_deg': {'left': medAngles[0], 'right': medAngles[1]},
      'delta_deg': {'left': medDelta[0], 'right': medDelta[1]},
      'side_angle_difference_deg': medGap,
      'window_start_sec': window.first.timestampSec,
      'window_end_sec': window.last.timestampSec,
    };
  }

  Map<String, Object?> _flexionLive(HistoryRow row) {
    final rule = cfg.ruleFor('elbow_flexion_compensation');
    final pr = (rule['progress_range'] as List).map((e) => (e as num).toDouble()).toList();
    final window = <HistoryRow>[];
    if (row.phase == effortPhase) {
      final hist = history.toList();
      for (var i = hist.length - 1; i >= 0; i--) {
        final sample = hist[i];
        if (row.timestampSec - sample.timestampSec > (rule['window_sec'] as num) + 1e-9) break;
        final p = sample.elbowFlexionProgress;
        if (!sample.valid || p == null || !(pr[0] <= p && p <= pr[1])) break;
        if (window.isNotEmpty &&
            window.last.timestampSec - sample.timestampSec >
                (rule['maximum_sample_interval_sec'] as num) + 1e-9) {
          break;
        }
        window.add(sample);
      }
    }
    return _flexionWindow(window.reversed.toList());
  }

  // ===========================================================================================
  // shoulder_tilt rule (signed shoulder-to-torso left/right tilt; two-tier closing-phase voting).
  // Ported from _shoulder_side/_shoulder_tilt/_shoulder_vote/_shoulder_phase/_shoulder_summary/
  // _update_shoulder_feedback; delivery-Dart oracle. HistoryRow.shoulderTilt keys are UN-PREFIXED.
  // ===========================================================================================

  String? _shoulderSide(String? modelDirection) {
    final mapping = (cfg.ruleFor('elbow_height_open')['left_right_mapping'] as String?) ?? 'unknown';
    if (mapping == 'coco') return modelDirection;
    if (mapping == 'swapped') {
      return modelDirection == null ? null : (modelDirection == 'left' ? 'right' : 'left');
    }
    return null;
  }

  bool _visible(Keypoints kp, List<int> ids, double confMin, int h, int w) {
    for (final i in ids) {
      if (!(kp.x[i].isFinite && kp.y[i].isFinite && kp.visible[i].isFinite)) return false;
      if (kp.visible[i] < confMin) return false;
      if (kp.x[i] < 0 || kp.y[i] < 0) return false;
      if (kp.x[i] >= w || kp.y[i] >= h) return false;
    }
    return true;
  }

  Map<String, Object?> _shoulderTilt(Keypoints? target, double timestamp, int h, int w) {
    final rule = cfg.ruleFor('shoulder_tilt');
    final confMin = (rule['confidence_min'] as num).toDouble();
    final check = <String, Object?>{
      'result': 'UNKNOWN',
      'reason': 'shoulders_not_observable',
      'raw_angle_deg': null,
      'angle_deg': null,
      'observed': false,
      'active': false,
      'model_direction': null,
      'direction': null,
      'confirmed_direction': null,
      'delta_h_px': null,
      'shoulder_width_px': null,
      'message': '',
      'left_right_verified': false,
      'direction_source': 'configured_model_side_mapping',
      'fallback_angle_deg': null,
      'fallback_observed': false,
      'setup_prompt_once': false,
      'setup_angle_deg': null,
      'progress': null,
    };
    final maxInterval = (rule['maximum_sample_interval_sec'] as num).toDouble();
    final maxMissing = (rule['maximum_missing_span_sec'] as num).toDouble();
    if (shoulderLastSample != null && timestamp - shoulderLastSample! > maxInterval + 1e-9) {
      shoulderPoints.clear();
      shoulderHips.clear();
      shoulderSetupSamples.clear();
    }
    shoulderLastSample = timestamp;
    if (shoulderLastPoint != null && timestamp - shoulderLastPoint! > maxMissing + 1e-9) {
      shoulderPoints.clear();
    }
    if (shoulderLastHip != null && timestamp - shoulderLastHip! > maxMissing + 1e-9) {
      shoulderHips.clear();
    }
    if (!(rule['supported_views'] as List).contains(observationView)) {
      shoulderPoints.clear();
      shoulderHips.clear();
      return {...check, 'reason': 'unsupported_or_unconfirmed_view'};
    }
    final personConfMin = (cfg.calibration['quality'] as Map)['person_conf_min'] as num;
    if (target == null || target.personConfidence < personConfMin) {
      shoulderSetupSamples.clear();
      return check;
    }
    if (!_visible(target, const [5, 6], confMin, h, w)) {
      shoulderSetupSamples.clear();
      return check;
    }
    shoulderLastPoint = timestamp;
    shoulderPoints.add([target.point(5), target.point(6)]);
    final rawS = target.point(5) - target.point(6);
    final hipsVisible = _visible(target, const [11, 12], confMin, h, w);
    final minShoulderW = (rule['minimum_shoulder_width_px'] as num).toDouble();
    final minTorsoL = (rule['minimum_torso_length_px'] as num).toDouble();
    if (hipsVisible) {
      shoulderLastHip = timestamp;
      shoulderHips.add([target.point(11), target.point(12)]);
      final rawT = (target.point(5) + target.point(6) - target.point(11) - target.point(12)) * 0.5;
      if (math.min(rawS.norm, rawT.norm) >= math.min(minShoulderW, minTorsoL)) {
        check['raw_angle_deg'] =
            degrees(asinClamped(rawS.dot(rawT) / (rawS.norm * rawT.norm)));
      }
    } else {
      shoulderSetupSamples.clear();
    }
    final medianFrames = (rule['coordinate_median_frames'] as num).toInt();
    if (shoulderPoints.length < medianFrames) {
      return {...check, 'reason': 'insufficient_coordinate_smoothing'};
    }
    final shoulderMed = _medianPoints(shoulderPoints.toList()); // [SL, SR] medians
    final s = shoulderMed[0] - shoulderMed[1];
    final center = (shoulderMed[0] + shoulderMed[1]) * 0.5;
    final width = s.norm;
    check['shoulder_width_px'] = width;
    if (width < minShoulderW) return {...check, 'reason': 'shoulder_projection_too_small'};
    if (hipsVisible && shoulderHips.length >= medianFrames) {
      final hipMed = _medianPoints(shoulderHips.toList()); // [HL, HR]
      final hipCenter = (hipMed[0] + hipMed[1]) * 0.5;
      final torso = center - hipCenter;
      final length = torso.norm;
      if (length >= minTorsoL) {
        final up = Vec2(torso.x / length, torso.y / length);
        final delta = s.dot(up);
        final angle = degrees(asinClamped(delta / width));
        check['result'] = 'PENDING';
        check['reason'] = 'awaiting_repetition_summary';
        check['observed'] = true;
        check['angle_deg'] = angle;
        check['delta_h_px'] = delta;
        if (phase == 'SEEK') {
          shoulderSetupSamples.add((timestamp, angle));
          final setupWindow = (rule['setup_window_sec'] as num).toDouble();
          while (shoulderSetupSamples.first.$1 < timestamp - setupWindow - 1e-9) {
            shoulderSetupSamples.removeAt(0);
          }
          final minSamples = (rule['minimum_valid_samples'] as num);
          final minSpan = (rule['setup_min_span_sec'] as num).toDouble();
          if (shoulderSetupSamples.length >= minSamples &&
              timestamp - shoulderSetupSamples.first.$1 >= minSpan - 1e-9) {
            final initial = median([for (final e in shoulderSetupSamples) e.$2]);
            shoulderSetupBlocked = initial.abs() > (rule['setup_angle_deg'] as num);
            check['setup_angle_deg'] = initial;
            shoulderReference = ShoulderReference(
              up,
              center,
              width,
              _visible(target, const [0], confMin, h, w) ? target.point(0) : null,
            );
            if (shoulderSetupBlocked) {
              final direction = _shoulderSide(initial > 0 ? 'left' : 'right');
              final label = const {'left': '左肩相对偏高', 'right': '右肩相对偏高'}[direction] ?? '双肩不等高';
              check['result'] = 'SETUP';
              check['reason'] = 'initial_posture_asymmetry';
              check['message'] = '$label，请先坐正后再开始';
              check['setup_prompt_once'] = !shoulderSetupPrompted;
              shoulderSetupPrompted = true;
            }
          }
        }
      }
    }
    if (check['observed'] != true) {
      check['reason'] = 'hips_not_observable_or_smoothing_incomplete';
      final ref = shoulderReference;
      if (ref != null &&
          ref.nose != null &&
          _visible(target, const [0], confMin, h, w) &&
          shoulderLastHip != null &&
          timestamp - shoulderLastHip! >= (rule['hip_missing_grace_sec'] as num)) {
        final lateral = Vec2(ref.up.y, -ref.up.x);
        final shift = math.max(
              ((center - ref.center).dot(lateral)).abs(),
              ((target.point(0) - ref.nose!).dot(lateral)).abs(),
            ) /
            ref.width;
        if (shift <= (rule['fallback_lateral_shift_B0'] as num)) {
          check['fallback_observed'] = true;
          check['fallback_angle_deg'] = degrees(asinClamped(s.dot(ref.up) / width));
        }
      }
    }
    return check;
  }

  Map<String, Object?> _flexionSummary(Endpoint start, Endpoint closed) {
    final rule = cfg.ruleFor('elbow_flexion_compensation');
    Map<String, Object?> unknown() => {
          'result': 'UNKNOWN',
          'message': '',
          'kinds': <String>[],
          'baseline_reps': flexionReferences.length,
          'baseline_ready': flexionCurves.isNotEmpty,
          'baseline_curve': _curveForOutput(),
          'baseline_reference_ids': _flexionReferenceIdsSorted(),
        };
    if (!(rule['supported_views'] as List).contains(observationView)) {
      return {...unknown(), 'reason': 'unsupported_or_unconfirmed_view'};
    }
    if (!closed.confirmedReversal) {
      return {...unknown(), 'reason': 'unconfirmed_closing_phase'};
    }
    final pr = (rule['progress_range'] as List).map((e) => (e as num).toDouble()).toList();
    final binStep = (rule['progress_bin_step'] as num).toDouble();
    final rows = [
      for (final r in history.items)
        if (start.timestampSec <= r.timestampSec && r.timestampSec <= closed.timestampSec) r,
    ];
    final eligible = [
      for (final r in rows)
        if (r.elbowFlexionProgress != null &&
            pr[0] <= r.elbowFlexionProgress! &&
            r.elbowFlexionProgress! <= pr[1])
          r,
    ];
    final key = (start.frameIndex, closed.frameIndex);
    if (flexionReferenceIds.contains(key)) {
      return {...unknown(), 'reason': 'baseline_learning_rep'};
    }
    if (flexionReferences.length < (rule['baseline_repetitions'] as num)) {
      final good = [
        for (final r in eligible)
          if (r.valid && r.leftElbowAngleDeg != null && r.rightElbowAngleDeg != null) r,
      ];
      final bins = {for (final r in good) roundHalfEven(r.elbowFlexionProgress! / binStep)};
      if (good.length < (rule['minimum_valid_samples'] as num) ||
          bins.length < (rule['minimum_progress_bins'] as num) ||
          good.length / math.max(1, eligible.length) < (rule['minimum_window_coverage'] as num) ||
          (good.isEmpty
              ? true
              : good.last.timestampSec - good.first.timestampSec <
                  (rule['minimum_observed_span_sec'] as num))) {
        return {...unknown(), 'reason': 'insufficient_baseline_phase_observation'};
      }
      final curve = <int, List<double>>{};
      for (final b in bins) {
        final lefts = <double>[];
        final rights = <double>[];
        for (final r in good) {
          if (roundHalfEven(r.elbowFlexionProgress! / binStep) == b) {
            lefts.add(r.leftElbowAngleDeg!);
            rights.add(r.rightElbowAngleDeg!);
          }
        }
        curve[b] = [median(lefts), median(rights)];
      }
      flexionReferences.add(curve);
      flexionReferenceIds.add(key);
      if (flexionReferences.length == (rule['baseline_repetitions'] as num)) {
        Set<int> common = flexionReferences.first.keys.toSet();
        for (final c in flexionReferences.skip(1)) {
          common = common.intersection(c.keys.toSet());
        }
        if (common.length >= (rule['minimum_progress_bins'] as num)) {
          final merged = <int, List<double>>{};
          for (final b in common) {
            merged[b] = [
              median([for (final c in flexionReferences) c[b]![0]]),
              median([for (final c in flexionReferences) c[b]![1]]),
            ];
          }
          flexionCurves = merged;
        }
      }
      return {
        ...unknown(),
        'baseline_reps': flexionReferences.length,
        'baseline_ready': flexionCurves.isNotEmpty,
        'reason': 'baseline_learning_rep',
        'baseline_assumption':
            'initial reps are usable reference examples, not automatically certified correct',
        'baseline_curve': _curveForOutput(),
        'baseline_reference_ids': _flexionReferenceIdsSorted(),
      };
    }
    final checks = <Map<String, Object?>>[];
    final segment = <HistoryRow>[];
    for (final row in rows) {
      final p = row.elbowFlexionProgress;
      final elig = row.valid && p != null && pr[0] <= p && p <= pr[1];
      if (!elig ||
          (segment.isNotEmpty &&
              row.timestampSec - segment.last.timestampSec >
                  (rule['maximum_sample_interval_sec'] as num) + 1e-9)) {
        segment.clear();
      }
      if (!elig) continue;
      segment.add(row);
      while (segment.isNotEmpty &&
          row.timestampSec - segment.first.timestampSec > (rule['window_sec'] as num) + 1e-9) {
        segment.removeAt(0);
      }
      if (segment.length >= (rule['minimum_valid_samples'] as num) &&
          segment.last.timestampSec - segment.first.timestampSec >=
              (rule['minimum_observed_span_sec'] as num) - 1e-9) {
        checks.add(_flexionWindow(List<HistoryRow>.of(segment)));
      }
    }
    final failed = [
      for (final c in checks)
        if (c['result'] == 'FAIL') c,
    ];
    final kinds = <String>[];
    for (final c in failed) {
      for (final k in (c['kinds'] as List).cast<String>()) {
        if (!kinds.contains(k)) kinds.add(k);
      }
    }
    final anyUnknown = checks.isEmpty || checks.any((c) => c['result'] == 'UNKNOWN');
    return {
      ...unknown(),
      'result': failed.isNotEmpty
          ? 'FAIL'
          : (checks.isNotEmpty && checks.every((c) => c['result'] == 'PASS') ? 'PASS' : 'UNKNOWN'),
      'reason': failed.isNotEmpty ? '' : (anyUnknown ? 'insufficient_or_uncertain_phase_evidence' : ''),
      'kinds': kinds,
      'message': _flexionMessage(kinds),
      'tested_windows': checks.length,
      'failures': failed,
      'baseline_curve': _curveForOutput(),
      'baseline_reference_ids': _flexionReferenceIdsSorted(),
    };
  }

  Map<String, Object?> _elbowHeightPhase(
    Endpoint? start,
    Endpoint? end,
    String phase,
    Map<String, Object?> progress,
  ) {
    final rule = cfg.ruleFor('elbow_height_open');
    final double? first = start?.timestampSec;
    final double? last = end?.timestampSec;
    final check = <String, Object?>{
      'result': 'UNKNOWN',
      'sides': <String, Object?>{},
      'phase_start_sec': first,
      'phase_end_sec': last,
      'evaluation_start_sec': null,
      'evaluation_end_sec': null,
      'window_sec': rule['evaluation_window_sec'],
      'progress': progress,
      'reason': '',
    };
    var reason = '';
    final gapSpan = progress['gap_span'] as double?;
    if (!(rule['supported_views'] as List).contains(observationView)) {
      reason = 'unsupported_or_unconfirmed_view';
    } else if (start == null ||
        end == null ||
        last! <= first! ||
        !(end.confirmedReversal || end.confirmation == 'settled_return')) {
      reason = 'unconfirmed_or_missing_phase_endpoint';
    } else if (history.isEmpty ||
        history.first.timestampSec > first + 1e-9 ||
        history.last.timestampSec < last - 1e-9) {
      reason = 'phase_history_unavailable';
    } else if (gapSpan == null || gapSpan < (rule['minimum_gap_span'] as num)) {
      reason = 'insufficient_rep_gap_span';
    }
    final rows = <HistoryRow>[
      for (final row in history.items)
        if (first != null &&
            last != null &&
            first - 1e-9 <= row.timestampSec &&
            row.timestampSec <= last + 1e-9)
          row,
    ];
    // The effort phase uses the closing_* config/outputs, the return phase the
    // opening_* ones. Field names and the mode tag stay closing_motion/
    // opening_motion for output back-compat (pec-fly byte-identical); the
    // *role* (effort vs return) is what selects them, not a literal phase name.
    final isEffort = phase == _effortKey;
    final mode = isEffort ? 'closing_motion' : 'opening_motion';
    final selected = <String, List<Map<String, Object?>>>{mode: []};
    final windows = <Map<String, Object?>>[];
    if (reason.isEmpty) {
      final segment = <HistoryRow>[];
      final rRange = (isEffort ? rule['closing_r_range'] : rule['opening_r_range']) as List;
      final rLow = (rRange[0] as num).toDouble();
      final rHigh = (rRange[1] as num).toDouble();
      final gapMin = progress['gap_min'] as double;
      final span = gapSpan!;
      for (final row in rows) {
        final t = row.timestampSec;
        final gap = row.dFiltered;
        double? r;
        if (row.valid && gap != null && gap.isFinite) {
          r = clipd((gap - gapMin) / span, 0, 1);
        }
        final eligible = r != null && rLow <= r && r <= rHigh;
        if (!eligible ||
            (segment.isNotEmpty &&
                t - segment.last.timestampSec >
                    (rule['maximum_sample_interval_sec'] as num) + 1e-9)) {
          segment.clear();
        }
        if (!eligible) continue;
        selected[mode]!.add({'frame_index': row.frameIndex, 'timestamp_sec': t, 'r': r});
        segment.add(row);
        while (segment.isNotEmpty &&
            segment.first.timestampSec < t - (rule['evaluation_window_sec'] as num) - 1e-9) {
          segment.removeAt(0);
        }
        if (segment.length < (rule['minimum_evaluation_samples'] as num) ||
            t - segment.first.timestampSec < (rule['minimum_evaluation_span_sec'] as num) - 1e-9) {
          continue;
        }
        windows.add(_elbowHeightWindow(List<HistoryRow>.of(segment)));
      }
    }
    final sidesOut = check['sides'] as Map<String, Object?>;
    final used = <Map<String, Object?>>[];
    for (final side in const ['left', 'right']) {
      used.addAll(windows);
      final evidence = [for (final w in windows) (w['sides'] as Map)[side] as Map<String, Object?>];
      final failed = [
        for (final e in evidence)
          if (e['result'] == 'FAIL') e,
      ];
      final directions = [
        for (final dir in const ['high', 'low'])
          if (failed.any((e) => e['direction'] == dir)) dir,
      ];
      final representatives = <Map<String, Object?>>[];
      for (final dir in directions) {
        final candidates = [
          for (final w in windows)
            if (((w['sides'] as Map)[side] as Map)['result'] == 'FAIL' &&
                ((w['sides'] as Map)[side] as Map)['direction'] == dir)
              (w, (w['sides'] as Map)[side] as Map<String, Object?>),
        ];
        (Map<String, Object?>, Map<String, Object?>) best = candidates.first;
        var bestKey = _dirKey(candidates.first.$2, dir);
        for (final c in candidates.skip(1)) {
          final k = _dirKey(c.$2, dir);
          if (k > bestKey) {
            bestKey = k;
            best = c;
          }
        }
        representatives.add({
          ...best.$2,
          'window_start_sec': best.$1['window_start_sec'],
          'window_end_sec': best.$1['window_end_sec'],
        });
      }
      final pool = failed.isNotEmpty
          ? failed
          : [
              for (final e in evidence)
                if (e['d'] != null) e,
            ];
      Map<String, Object?> representative = evidence.isNotEmpty
          ? evidence.last
          : <String, Object?>{};
      if (pool.isNotEmpty) {
        representative = pool.first;
        var bestKey = _absKey(pool.first);
        for (final e in pool.skip(1)) {
          final k = _absKey(e);
          if (k > bestKey) {
            bestKey = k;
            representative = e;
          }
        }
      }
      final result = failed.isNotEmpty
          ? 'FAIL'
          : (evidence.isNotEmpty && evidence.every((e) => e['result'] == 'PASS') ? 'PASS' : 'UNKNOWN');
      sidesOut[side] = {
        ...representative,
        'result': result,
        'd': representative['d'],
        'directions': directions,
        'failures': representatives,
        'tested_windows': evidence.length,
        'selection_mode': mode,
        'reason': reason.isNotEmpty
            ? reason
            : (result == 'UNKNOWN'
                ? ((representative['reason'] as String?)?.isNotEmpty == true
                    ? representative['reason']
                    : 'insufficient_or_uncertain_selected_frames')
                : ''),
      };
    }
    final times = [for (final row in rows) row.timestampSec];
    final double? sampleFps = times.length >= 2 ? 1 / median(diff(times)) : null;
    final results = [for (final s in (check['sides'] as Map).values) (s as Map)['result']];
    check['result'] =
        results.contains('FAIL') ? 'FAIL' : (results.every((r) => r == 'PASS') ? 'PASS' : 'UNKNOWN');
    check['reason'] = reason;
    check['selected_frames'] = selected;
    check['estimated_sample_fps'] = sampleFps;
    check['below_recommended_20fps'] = sampleFps != null && sampleFps < 20;
    check['evaluation_start_sec'] =
        used.isEmpty ? null : used.map((w) => w['window_start_sec'] as double).reduce(math.min);
    check['evaluation_end_sec'] =
        used.isEmpty ? null : used.map((w) => w['window_end_sec'] as double).reduce(math.max);
    return check;
  }

  // Lowercased effort/return phase labels, used as internal keys for the
  // elbow-height phase pairs (pec-fly: closing/opening; chest press:
  // pushing/returning). The first label is the effort phase, the second the
  // return phase — the elbow-height geometry is identical either way.
  String get _effortKey => effortPhase.toLowerCase();
  String get _returnKey => returnPhase.toLowerCase();

  Map<String, Object?> _elbowHeightSummary(Endpoint start, Endpoint closed) {
    final rule = cfg.ruleFor('elbow_height_open');
    final pairs = <String, (Endpoint?, Endpoint?)>{
      _effortKey: (start, closed),
      _returnKey: (closed, opened),
    };
    final cycleStarts = [
      for (final p in pairs.values)
        if (p.$1 != null) p.$1!.timestampSec,
    ];
    final cycleEnds = [
      for (final p in pairs.values)
        if (p.$2 != null) p.$2!.timestampSec,
    ];
    final double? cycleStart = cycleStarts.isEmpty ? null : cycleStarts.reduce(math.min);
    double? cycleEnd = cycleEnds.isEmpty ? null : cycleEnds.reduce(math.max);
    if (cfg.realtimeEnabled) cycleEnd = closed.timestampSec;
    final gaps = <double>[
      for (final row in history.items)
        if (cycleStart != null &&
            cycleEnd != null &&
            cycleStart <= row.timestampSec &&
            row.timestampSec <= cycleEnd &&
            row.valid &&
            row.dFiltered != null &&
            row.dFiltered!.isFinite)
          row.dFiltered!,
    ];
    final progress = <String, Object?>{
      'source': 'completed_closing_phase_filtered_wrist_gap_over_session_shoulder_width',
      'gap_min': gaps.isEmpty ? null : gaps.reduce(math.min),
      'gap_max': gaps.isEmpty ? null : gaps.reduce(math.max),
      'gap_span': gaps.isEmpty ? null : gaps.reduce(math.max) - gaps.reduce(math.min),
    };
    final phases = <String, Map<String, Object?>>{};
    for (final name in (rule['phases'] as List)) {
      final n = (name as String).toLowerCase();
      final pair = pairs[n]!;
      phases[n] = _elbowHeightPhase(pair.$1, pair.$2, n, progress);
    }
    final sides = <String, Object?>{};
    final messages = <String>[];
    final mapping = rule['left_right_mapping'] as String;
    for (final side in const ['left', 'right']) {
      final evidence = [
        for (final p in phases.values) (p['sides'] as Map)[side] as Map<String, Object?>,
      ];
      final failed = [
        for (final e in evidence)
          if (e['result'] == 'FAIL') e,
      ];
      final pool = failed.isNotEmpty
          ? failed
          : [
              for (final e in evidence)
                if (e['d'] != null) e,
            ];
      Map<String, Object?> representative = <String, Object?>{};
      if (pool.isNotEmpty) {
        representative = pool.first;
        var bestKey = ((pool.first['d'] as num).toDouble()).abs();
        for (final e in pool.skip(1)) {
          final k = ((e['d'] as num).toDouble()).abs();
          if (k > bestKey) {
            bestKey = k;
            representative = e;
          }
        }
      }
      final result = failed.isNotEmpty
          ? 'FAIL'
          : (evidence.every((e) => e['result'] == 'PASS') ? 'PASS' : 'UNKNOWN');
      final dirs = [
        for (final dir in const ['high', 'low'])
          if (evidence.any((e) => (e['directions'] as List).contains(dir))) dir,
      ];
      sides[side] = {
        ...representative,
        'result': result,
        'd': representative['d'],
        'directions': dirs,
      };
      final anatomical = mapping == 'coco' ? side : (mapping == 'swapped' ? _swap(side) : null);
      final label = _elbowLabel(anatomical);
      phases.forEach((name, phase) {
        final isEffort = name == _effortKey;
        for (final dir in ((phase['sides'] as Map)[side] as Map)['directions'] as List) {
          messages.add(_elbowMessage(rule, isEffort, label, dir as String));
        }
      });
    }
    final results = [for (final s in sides.values) (s as Map)['result']];
    return {
      'result': results.contains('FAIL')
          ? 'FAIL'
          : (results.every((r) => r == 'PASS') ? 'PASS' : 'UNKNOWN'),
      'sides': sides,
      'phases': phases,
      'message': messages.join('、'),
      'evaluation_scope': rule['evaluation_scope'],
      'validation_ready': false,
    };
  }

  /// Strip the 'shoulder_tilt_' prefix the legacy row keys used; HistoryRow.shoulderTilt is un-prefixed.
  Object? _st(HistoryRow row, String prefixedField) {
    final key = prefixedField.startsWith('shoulder_tilt_')
        ? prefixedField.substring('shoulder_tilt_'.length)
        : prefixedField;
    return row.shoulderTilt?[key];
  }

  /// Vote on a list of (row, progress) closing samples. `field`/`observedField` are the legacy
  /// prefixed names; values are read from HistoryRow.shoulderTilt (un-prefixed). Two-tier: a fast
  /// pass runs first (trailing window) and short-circuits on FAIL.
  Map<String, Object?> _shoulderVote(
    List<HistoryRow> rows,
    String field,
    String observedField, {
    double? minimumSpan,
    bool fast = false,
  }) {
    final rule = cfg.ruleFor('shoulder_tilt');
    final fastRule = rule['fast_trigger'] as Map?;
    final evaluateFast = !fast && minimumSpan == null && fastRule != null;
    if (evaluateFast) {
      final quick = _shoulderVote(rows, field, observedField, fast: true);
      if (quick['result'] == 'FAIL') return quick;
    }
    var voteRows = rows;
    if (fast) {
      minimumSpan = (fastRule!['duration_sec'] as num).toDouble();
      if (voteRows.isNotEmpty) {
        final end = voteRows.last.timestampSec;
        final win = (fastRule['window_sec'] as num).toDouble();
        voteRows = [
          for (final r in voteRows)
            if (end - r.timestampSec <= win + 1e-9) r,
        ];
      }
    }
    minimumSpan ??= (rule['trigger_duration_sec'] as num).toDouble();
    final good = [
      for (final r in voteRows)
        if ((_st(r, observedField) == true) &&
            _st(r, field) is num &&
            (_st(r, field) as num).isFinite)
          r,
    ];
    final vote = <String, Object?>{
      'result': 'UNKNOWN',
      'model_direction': null,
      'median_angle_deg': null,
      'valid_samples': good.length,
      'coverage': voteRows.isNotEmpty ? good.length / voteRows.length : 0.0,
      'reason': 'insufficient_shoulder_phase_observation',
      'required_span_sec': minimumSpan,
      'longest_span_sec': <String, double>{'left': 0.0, 'right': 0.0},
      'threshold_fraction': <String, double>{'left': 0.0, 'right': 0.0},
      'hysteresis_direction_at_end': null,
    };
    if (good.isEmpty) return vote;
    final values = [for (final r in good) (_st(r, field) as num).toDouble()];
    final threshold =
        (fast ? (fastRule!['angle_deg'] as num) : (rule['trigger_angle_deg'] as num)).toDouble();
    final recovery = (rule['recovery_angle_deg'] as num).toDouble();
    vote['median_angle_deg'] = median(values);
    vote['max_absolute_angle_deg'] = values.map((v) => v.abs()).reduce(math.max);
    final fractions = <String, double>{
      'left': fractionWhere(values, (v) => v >= threshold - 1e-9),
      'right': fractionWhere(values, (v) => v <= -threshold + 1e-9),
    };
    final spans = <String, double>{'left': 0.0, 'right': 0.0};
    String? direction, held;
    double? first, previous;
    for (final r in good) {
      final t = r.timestampSec;
      final angle = (_st(r, field) as num).toDouble();
      if (previous != null && t - previous > (rule['maximum_missing_span_sec'] as num) + 1e-9) {
        direction = first = held = null;
      }
      if (direction != null && angle * (direction == 'left' ? 1 : -1) < 0) {
        direction = first = held = null;
      }
      final side =
          angle >= threshold - 1e-9 ? 'left' : (angle <= -threshold + 1e-9 ? 'right' : null);
      if (side != null) {
        held = side;
        if (direction != side) {
          direction = side;
          first = t;
        }
      } else if (angle.abs() <= recovery + 1e-9) {
        held = null;
      }
      if (direction != null && angle * (direction == 'left' ? 1 : -1) > 0) {
        spans[direction] = math.max(spans[direction]!, t - first!);
      }
      previous = t;
    }
    vote['longest_span_sec'] = spans;
    vote['threshold_fraction'] = fractions;
    vote['hysteresis_direction_at_end'] = held;
    if (good.length < (rule['minimum_valid_samples'] as num) ||
        (vote['coverage'] as double) < (rule['minimum_window_coverage'] as num) ||
        good.last.timestampSec - good.first.timestampSec <
            (rule['minimum_observed_span_sec'] as num) - 1e-9) {
      return vote;
    }
    final minConsistent =
        (fast
                ? (fastRule!['minimum_consistent_fraction'] as num)
                : (rule['minimum_consistent_fraction'] as num))
            .toDouble();
    final directions = [
      for (final side in const ['left', 'right'])
        if (spans[side]! >= minimumSpan - 1e-9 && fractions[side]! >= minConsistent - 1e-9) side,
    ];
    final normal =
        held == null &&
        (vote['median_angle_deg'] as double).abs() <= recovery + 1e-9 &&
        fractionWhere(values, (v) => v.abs() <= recovery + 1e-9) >=
            (rule['minimum_consistent_fraction'] as num) - 1e-9;
    final dir = directions.length == 1 ? directions[0] : null;
    vote['result'] = dir != null ? 'FAIL' : (normal ? 'PASS' : 'UNKNOWN');
    vote['model_direction'] = dir;
    vote['reason'] =
        (dir != null || normal) ? '' : 'insufficient_same_side_span_or_fraction_or_hysteresis_band';
    vote['trigger_tier'] = fast ? 'fast' : 'standard';
    return vote;
  }

  /// Live closing-phase scoring state, keyed by the closing start frame; frozen gap range.
  Map<String, Object?> _shoulderPhase(Endpoint start) {
    final existing = shoulderPhase;
    if (existing != null && existing['start_frame'] == start.frameIndex) return existing;
    if (cfg.ruleFor('shoulder_tilt')['evaluation_mode'] == 'full_rep') {
      return shoulderPhase = <String, Object?>{
        'start_frame': start.frameIndex, 'rep_id': repId + 1, 'failure': null, 'check': null,
      };
    }
    final previousClose = lastRep?.closeEp;
    final open = start.dFiltered!;
    final measured = (previousClose?.observed == true) ? previousClose?.dFiltered : null;
    final usePrevious =
        measured != null && open - measured >= (cfg.ruleFor('shoulder_tilt')['minimum_gap_span_B0'] as num);
    final closeRef =
        ((cfg.calibration['endpoints'] as Map)['distance_close_ref'] as num).toDouble();
    final phase = <String, Object?>{
      'start_frame': start.frameIndex,
      'rep_id': repId + 1,
      'gap_max': open,
      'gap_min': usePrevious ? measured : closeRef,
      'progress_source': usePrevious ? 'frozen_previous_observed_close' : 'frozen_calibration_close',
      'failure': null,
      'check': null,
    };
    shoulderPhase = phase;
    return phase;
  }

  void _updateShoulderFeedback(HistoryRow row) {
    final rule = cfg.ruleFor('shoulder_tilt');
    if (!cfg.ruleEnabled('shoulder_tilt') ||
        rule['live_feedback_enabled'] != true ||
        (rule['evaluation_mode'] != 'full_rep' && row.phase != effortPhase) ||
        !row.valid ||
        start == null) {
      return;
    }
    if (rule['evaluation_mode'] == 'full_rep') {
      final check = _fullRepShoulderSummary(start!, row.timestampSec, complete: false);
      _shoulderPhase(start!)['check'] = check;
      row.liveShoulderResult = check['result'] as String?;
      return;
    }
    final phase = _shoulderPhase(start!);
    final end = extreme!;
    // _shoulderSummary needs the closing endpoint context; during live closing we pass extreme as both.
    final endEp = _endpointSnapshotForLive(end);
    phase['check'] = _shoulderSummary(
      start!,
      endEp,
      endEp,
      'phase_in_progress',
      preview: true,
      duringClosing: true,
    );
    final check = phase['check'] as Map;
    final gapMax = phase['gap_max'] as num;
    final gapMin = phase['gap_min'] as num;
    // Overlay on the returned row only; the history copy (and thus endpoints) keep the pristine
    // segment-time shoulderTilt, exactly as the baseline stores a row copy before this runs.
    row.liveShoulderResult = check['result'] as String?;
    row.liveShoulderProgress = ((gapMax - row.dFiltered!) / (gapMax - gapMin)).toDouble();
  }

  /// Build a lightweight Endpoint from a history row for live closing summaries (not a confirmed one).
  Endpoint _endpointSnapshotForLive(HistoryRow r) => Endpoint(
    frameIndex: r.frameIndex,
    timestampSec: r.timestampSec,
    seen: r.seen,
    good: r.good,
    sampleValid: r.valid,
    kind: 'close',
    dFiltered: r.dFiltered,
    q: r.q,
    observed: false,
    confirmedReversal: false,
    windowSamples: 1,
    openingPose: r.openingPose,
    openingPoseObserved: false,
  );

  Map<String, Object?> _shoulderSummary(
    Endpoint start,
    Endpoint closed,
    Endpoint end,
    String status, {
    bool preview = false,
    bool duringClosing = false,
  }) {
    final rule = cfg.ruleFor('shoulder_tilt');
    if (rule['evaluation_mode'] == 'full_rep') {
      return _fullRepShoulderSummary(
        start,
        end.timestampSec,
        complete:
            !preview &&
            const ['complete_reversal_confirmed', 'complete_settled_return'].contains(status),
      );
    }
    final key = (start.frameIndex, closed.frameIndex);
    if (!preview && shoulderSummaryKey == key) return shoulderSummaryCache!;
    final phaseRows = [
      for (final r in history.items)
        if (start.timestampSec <= r.timestampSec && r.timestampSec <= closed.timestampSec) r,
    ];
    final gaps = [
      for (final r in phaseRows)
        if (r.valid && r.dFiltered != null) r.dFiltered!,
    ];
    num? gapMin = gaps.isEmpty ? null : gaps.reduce(math.min);
    num? gapMax = gaps.isEmpty ? null : gaps.reduce(math.max);
    final live = rule['live_feedback_enabled'] == true;
    final phase = live ? _shoulderPhase(start) : null;
    if (phase != null) {
      gapMin = phase['gap_min'] as num?;
      gapMax = phase['gap_max'] as num?;
    }
    final span = (gapMin != null && gapMax != null) ? (gapMax - gapMin) : 0.0;
    // closing: (row, progress) pairs; we attach progress via a shadow shoulderTilt['progress'].
    var closing = <HistoryRow>[];
    final closingProgress = <int, double>{};
    if (span >= (rule['minimum_gap_span_B0'] as num)) {
      final lo = (rule['closing_progress_range'] as List)[0] as num;
      final hi = (rule['closing_progress_range'] as List)[1] as num;
      for (final row in phaseRows) {
        if (row.valid && row.dFiltered != null) {
          final p = (gapMax! - row.dFiltered!) / span;
          if (lo - 1e-9 <= p && p <= hi + 1e-9) {
            closing.add(row);
            closingProgress[row.frameIndex] = p;
          }
        }
      }
    }
    if (live && closing.isNotEmpty) {
      final firstTime = closing.first.timestampSec;
      final lastTime = closing.last.timestampSec;
      closing = [
        for (final r in phaseRows)
          if (r.timestampSec >= firstTime && r.timestampSec <= lastTime) r,
      ];
      for (final r in closing) {
        if (r.dFiltered != null && gapMax != null) {
          closingProgress[r.frameIndex] = (gapMax - r.dFiltered!) / span;
        }
      }
    }
    final vote = _shoulderVote(closing, 'shoulder_tilt_angle_deg', 'shoulder_tilt_observed');
    final fallback = _shoulderVote(
      closing,
      'shoulder_tilt_fallback_angle_deg',
      'shoulder_tilt_fallback_observed',
    );
    final opening = [
      for (final r in history.items)
        if (end.timestampSec - (rule['open_aux_window_sec'] as num) - 1e-9 <= r.timestampSec &&
            r.timestampSec <= end.timestampSec &&
            r.timestampSec > closed.timestampSec &&
            r.dFiltered != null)
          r,
    ];
    final stable =
        opening.length >= (rule['minimum_valid_samples'] as num) &&
        (opening.isEmpty
            ? false
            : ptp([for (final r in opening) r.dFiltered!]) <=
                  (rule['open_aux_speed_max_B0_per_sec'] as num) *
                      (rule['open_aux_window_sec'] as num));
    final auxiliary = stable
        ? _shoulderVote(
            opening,
            'shoulder_tilt_angle_deg',
            'shoulder_tilt_observed',
            minimumSpan: (rule['minimum_observed_span_sec'] as num).toDouble(),
          )
        : <String, Object?>{'result': 'UNKNOWN', 'reason': 'no_observable_stable_open_end'};
    final closingConfirmed = closed.observed && closed.confirmedReversal;
    final reason = shoulderSetupBlocked
        ? 'initial_posture_asymmetry'
        : (!closingConfirmed && !(live && duringClosing) ? 'unconfirmed_closing_phase' : '');
    final candidate = vote['result'];
    final result = reason.isEmpty ? candidate : 'UNKNOWN';
    final ready = result == 'FAIL';
    final auxReady = reason.isEmpty && result == 'UNKNOWN' && fallback['result'] == 'FAIL';
    final direction = _shoulderSide(vote['model_direction'] as String?);
    final sideLabel =
        const {'left': '左肩相对偏高', 'right': '右肩相对偏高'}[direction] ?? '双肩相对躯干倾斜（左右未确认）';
    var message = result == 'FAIL' ? '$sideLabel，请调整双肩姿态' : '';
    final kind = (result == 'FAIL' && auxiliary['model_direction'] == vote['model_direction'])
        ? 'persistent_open_and_closing_asymmetry'
        : 'closing_phase_asymmetry';
    if (auxReady) {
      final auxSide = _shoulderSide(fallback['model_direction'] as String?);
      final label = const {'left': '左肩', 'right': '右肩'}[auxSide] ?? '一侧肩部';
      message = '$label相对固定参照偏高（髋点不可用，仅供辅助观察）';
    }
    var check = <String, Object?>{
      'result': result,
      'candidate_result': candidate,
      'reason': reason.isNotEmpty ? reason : (result == 'UNKNOWN' ? vote['reason'] : ''),
      'direction': direction,
      'model_direction': vote['model_direction'],
      'message': message,
      'feedback_ready': ready,
      'aux_feedback_ready': auxReady,
      'main': vote,
      'fallback': fallback,
      'open_auxiliary': auxiliary,
      'classification':
          result == 'FAIL' ? kind : (result == 'PASS' ? 'balanced' : 'insufficient_evidence'),
      'priority': auxReady ? 'low' : 'normal',
      'selected_frames': [for (final r in closing) r.frameIndex],
      'selected_progress': [for (final r in closing) closingProgress[r.frameIndex]],
      'progress_source': phase?['progress_source'] ?? 'observed_closing_phase_gap_range_only',
      'progress_gap_min_B0': gapMin,
      'progress_gap_max_B0': gapMax,
      'initial_posture_blocked': shoulderSetupBlocked,
      'validation_ready': false,
      'direction_source': 'configured_model_side_mapping_not_independently_mirror_verified',
    };
    if (phase != null) {
      check['rep_id'] = phase['rep_id'];
      check['evidence_time_sec'] = lastTime;
      check['feedback_stage'] = duringClosing ? 'during_closing' : 'closing_summary';
      if (phase['failure'] != null) {
        check = phase['failure'] as Map<String, Object?>;
      } else if (duringClosing && check['result'] == 'FAIL') {
        phase['failure'] = check;
      }
    }
    if (!preview) {
      shoulderSummaryKey = key;
      shoulderSummaryCache = check;
    }
    return check;
  }

  Map<String, Object?> _fullRepShoulderSummary(
    Endpoint anchor,
    double until, {
    required bool complete,
  }) {
    final rule = cfg.ruleFor('shoulder_tilt');
    final state = _shoulderPhase(anchor);
    final rows = [
      for (final r in history.items)
        if (anchor.timestampSec <= r.timestampSec && r.timestampSec <= until) r,
    ];
    final evaluated = state['evaluated_until'] as double?;
    if (evaluated != null && until < evaluated) {
      state['evaluated_until'] = null;
      final failure = state['failure'] as Map?;
      if (failure != null && (failure['evidence_time_sec'] as num) > until) state['failure'] = null;
    }
    if (state['failure'] != null) return state['failure'] as Map<String, Object?>;
    final supported = (rule['supported_views'] as List).contains(observationView);
    final historyComplete = rows.isNotEmpty && history.first.timestampSec <= anchor.timestampSec;
    final reason = !supported ? 'unsupported_or_unconfirmed_view' : shoulderSetupBlocked
        ? 'initial_posture_asymmetry' : !historyComplete ? 'motion_history_unavailable' : '';
    final window = (rule['trigger_duration_sec'] as num).toDouble();
    Map<String, Object?> vote = {
      'result': 'UNKNOWN',
      'reason': 'insufficient_shoulder_phase_observation',
    };
    var evidenceTime = until;
    // Replay newly entered rows once, including the start backdated by the causal segmenter.
    for (final current in rows) {
      if (state['evaluated_until'] != null &&
          current.timestampSec <= (state['evaluated_until'] as num)) {
        continue;
      }
      final recent = rows
          .where(
            (r) =>
                r.timestampSec <= current.timestampSec &&
                current.timestampSec - r.timestampSec <= window + 1e-9,
          )
          .toList();
      vote = _shoulderVote(recent, 'shoulder_tilt_angle_deg', 'shoulder_tilt_observed');
      state['evaluated_until'] = current.timestampSec;
      if (vote['result'] == 'FAIL' && reason.isEmpty) {
        evidenceTime = current.timestampSec;
        break;
      }
    }
    if (complete && vote['result'] != 'FAIL') {
      vote = _shoulderVote(rows, 'shoulder_tilt_angle_deg', 'shoulder_tilt_observed');
    }
    final result = reason.isEmpty ? vote['result'] : 'UNKNOWN';
    final direction = _shoulderSide(vote['model_direction'] as String?);
    final label = const {'left': '左肩相对偏高', 'right': '右肩相对偏高'}[direction] ?? '双肩相对躯干倾斜';
    final check = <String, Object?>{
      'result': result, 'reason': reason.isNotEmpty ? reason : vote['reason'],
      'evaluation_mode': 'full_rep', 'direction': direction,
      'message': result == 'FAIL' ? '$label，请调整双肩姿态' : '',
      'feedback_ready': result == 'FAIL', 'aux_feedback_ready': false,
      'main': vote, 'rep_id': complete ? repId : repId + 1,
      'evidence_time_sec': evidenceTime, 'feedback_stage': complete ? 'full_rep_summary' : 'during_rep',
      'initial_posture_blocked': shoulderSetupBlocked, 'validation_ready': false,
    };
    if (result == 'FAIL') state['failure'] = check;
    return check;
  }

  String _compareMotionTimes(
    List<double> openingBounds,
    List<double> closingBounds, {
    double allowedShortfall = 0.0,
    bool equalIsPass = true,
  }) {
    final passLhs = openingBounds[0] + allowedShortfall;
    final passRhs = closingBounds[1] + (equalIsPass ? -1e-9 : 1e-9);
    if (equalIsPass ? passLhs >= passRhs : passLhs > passRhs) return 'PASS';
    final failLhs = openingBounds[1] + allowedShortfall;
    final failRhs = closingBounds[0] + (equalIsPass ? -1e-9 : 1e-9);
    if (equalIsPass ? failLhs < failRhs : failLhs <= failRhs) return 'FAIL';
    return 'UNKNOWN';
  }

  Map<String, Object?> _motionTime(
    double start,
    double end,
    int direction,
    Map<dynamic, dynamic> config, {
    String? side,
    bool includeMotionStart = false,
  }) {
    final rows = [
      for (final r in history.items)
        if (start <= r.timestampSec && r.timestampSec <= end) r,
    ];
    if (rows.length < 3 || rows.first.timestampSec != start || rows.last.timestampSec != end) {
      return {'reason': 'motion_history_unavailable'};
    }
    if (!rows.every((r) => r.valid)) return {'reason': 'motion_observation_gap'};
    final times = [for (final r in rows) r.timestampSec];
    final dt = diff(times);
    final maxInterval = (config['maximum_sample_interval_sec'] as num).toDouble();
    if (dt.any((d) => d <= 0) || dt.reduce(math.max) > maxInterval) {
      return {'reason': 'motion_sampling_gap'};
    }
    final refs = side == null || cfg.projection != null
        ? null
        : (cfg.calibration['side_progress'] as Map)[side] as Map;
    final projectedSide = side == null ? null : cfg.projection?.sides[side == 'left' ? 0 : 1];
    final origin = projectedSide?.$4 ?? (refs?['distance_retracted_ref'] as num?)?.toDouble();
    final endReference = projectedSide?.$5 ?? (refs?['distance_extended_ref'] as num?)?.toDouble();
    final sig = [
      for (final r in rows)
        side == null
            ? r.dFiltered!
            : (side == 'left' ? r.qLeft! : r.qRight!) * (endReference! - origin!) + origin,
    ];
    final speed = [for (var i = 0; i < dt.length; i++) (sig[i + 1] - sig[i]) / dt[i]];
    final motionMin = (config['motion_speed_min_B0_per_sec'] as num).toDouble();
    final pauseMax = (config['pause_speed_max_B0_per_sec'] as num).toDouble();
    final directed = [for (final s in speed) direction * s];
    final moving = [for (final d in directed) d >= motionMin];
    final stationary = [for (final s in speed) s.abs() <= pauseMax];
    final opposite = [for (final d in directed) d <= -motionMin];
    var oppositeSec = 0.0;
    for (var i = 0; i < dt.length; i++) {
      if (opposite[i]) oppositeSec += dt[i];
    }
    if (oppositeSec > (config['maximum_opposite_motion_sec'] as num)) {
      return {'reason': 'nonmonotonic_motion', 'opposite_motion_sec': oppositeSec};
    }
    final minRun = (config['minimum_motion_run_sec'] as num).toDouble();
    int? runStart;
    final extended = [...moving, false];
    for (var index = 0; index < extended.length; index++) {
      final active = extended[index];
      if (active && runStart == null) {
        runStart = index;
      } else if (!active && runStart != null) {
        var runSum = 0.0;
        for (var j = runStart; j < index; j++) {
          runSum += dt[j];
        }
        if (runSum < minRun) {
          for (var j = runStart; j < index; j++) {
            moving[j] = false;
          }
        }
        runStart = null;
      }
    }
    var motionSec = 0.0, pauseSec = 0.0, ambiguousSec = 0.0;
    for (var i = 0; i < dt.length; i++) {
      if (moving[i]) motionSec += dt[i];
      if (stationary[i]) pauseSec += dt[i];
      if (!(moving[i] || stationary[i])) ambiguousSec += dt[i];
    }
    if (motionSec <= 0) return {'reason': 'no_resolved_motion'};
    final boundary = math.max(
      (config['boundary_uncertainty_sec'] as num).toDouble(),
      dt.reduce(math.max),
    );
    final bounds = [
      math.max(0.0, motionSec - 2 * boundary),
      motionSec + ambiguousSec + 2 * boundary,
    ];
    return {
      if (side != null || includeMotionStart) 'motion_start_sec': times[moving.indexOf(true)],
      if (side != null) 'motion_end_sec': times[moving.lastIndexOf(true) + 1],
      if (side != null) 'projected_span_B0': ptp(sig),
      'motion_sec': motionSec,
      'pause_sec': pauseSec,
      'ambiguous_sec': ambiguousSec,
      'opposite_motion_sec': oppositeSec,
      'motion_bounds_sec': bounds,
      'span_sec': end - start,
      'boundary_uncertainty_sec': boundary,
    };
  }

  Map<String, Object?> _tempo(
    Endpoint closed,
    String status,
    double coverage,
    Map<dynamic, dynamic> rule,
  ) {
    final decisionMode = (rule['decision_mode'] as String?) ?? 'uncertainty_bounds';
    final returnPhaseSpan = decisionMode == 'return_phase_span';
    final equalIsPass = rule['equal_is_pass'] == true;
    final definitionMatches =
        rule['metric'] == 'opening_motion_sec' && rule['reference_metric'] == 'closing_motion_sec';
    if (!returnPhaseSpan &&
        (!definitionMatches ||
            rule['operator'] != (equalIsPass ? '>=' : '>') ||
            rule['exclude_pauses'] != true)) {
      throw ArgumentError(
        'Supported tempo definition: opening motion + allowance > or >= closing motion, matching equal_is_pass, excluding pauses.',
      );
    }
    final allowance = (rule['allowed_opening_shortfall_sec'] as num?)?.toDouble() ?? 0.0;
    final phaseEst = rule['phase_estimation'] as Map<dynamic, dynamic>;
    final check = <String, Object?>{
      'result': 'UNKNOWN',
      'operator': rule['operator'],
      'equal_is_pass': rule['equal_is_pass'],
      'exclude_pauses': !returnPhaseSpan,
      if (returnPhaseSpan) ...{
        'decision_mode': decisionMode,
        'metric': rule['metric'],
        'value': null,
        'threshold': rule['threshold_sec'],
        'unit': 'sec',
      } else ...{
        'allowed_opening_shortfall_sec': allowance,
        'minimum_motion_difference_sec': -allowance,
        'opening_motion_sec': null,
        'closing_motion_sec': null,
      },
      'measurement_source': 'pose_velocity_provisional',
      'phase_estimation_status': phaseEst['status'],
      'motion_signal': cfg.projection != null
          ? 'mean_configured_axis_projection_B0'
          : cfg.usesEffortCycle
          ? 'mean_projected_wrist_shoulder_distance'
          : 'normalized_wrist_gap',
    };
    final supportedViews = (rule['supported_views'] as List?) ?? [observationView];
    if (!supportedViews.contains(observationView)) {
      return {...check, 'reason': 'unsupported_or_unconfirmed_view'};
    }
    if (status != 'complete_reversal_confirmed' && status != 'complete_settled_return') {
      return {...check, 'reason': status};
    }
    final covMin = (cfg.rules['gate_policy'] as Map)['observation_coverage_min'] as num;
    if (coverage < covMin) return {...check, 'reason': 'insufficient_observation_coverage'};
    if (start == null ||
        !start!.observed ||
        opened == null ||
        !opened!.observed ||
        !closed.observed) {
      return {...check, 'reason': 'incomplete_motion_cycle'};
    }
    final returnDirection = cfg.usesEffortCycle ? -1 : 1;
    final opening = _motionTime(
      closed.timestampSec,
      opened!.timestampSec,
      returnDirection,
      phaseEst,
      includeMotionStart: returnPhaseSpan,
    );
    if (returnPhaseSpan) {
      check['opening'] = opening;
      if (opening.containsKey('reason')) return {...check, 'reason': opening['reason']};
      // Measure the return phase, not the preceding top hold or the later
      // frame that confirms the endpoint. Mid-return pauses remain in the span.
      final returnStart = (opening['motion_start_sec'] as num).toDouble();
      final returnEnd = opened!.timestampSec;
      final seconds = returnEnd - returnStart;
      return {
        ...check,
        'result': seconds <= (rule['threshold_sec'] as num) + 1e-9 ? 'FAIL' : 'PASS',
        'reason': '',
        'value': seconds,
        'return_start_sec': returnStart,
        'return_end_sec': returnEnd,
      };
    }
    final closing = _motionTime(
      start!.timestampSec,
      closed.timestampSec,
      -returnDirection,
      phaseEst,
    );
    check['opening'] = opening;
    check['closing'] = closing;
    if (opening.containsKey('reason') || closing.containsKey('reason')) {
      return {...check, 'reason': opening['reason'] ?? closing['reason']};
    }
    final intervalResult = _compareMotionTimes(
      (opening['motion_bounds_sec'] as List).cast<double>(),
      (closing['motion_bounds_sec'] as List).cast<double>(),
      allowedShortfall: allowance,
      equalIsPass: equalIsPass,
    );
    if (decisionMode != 'uncertainty_bounds' && decisionMode != 'measured_motion') {
      throw ArgumentError('Unsupported tempo decision mode.');
    }
    var result = intervalResult;
    if (decisionMode == 'measured_motion') {
      final lhs = (opening['motion_sec'] as double) + allowance;
      final rhs = (closing['motion_sec'] as double) + (equalIsPass ? -1e-9 : 1e-9);
      result = (equalIsPass ? lhs >= rhs : lhs > rhs) ? 'PASS' : 'FAIL';
    }
    return {
      ...check,
      'result': result,
      'reason': result == 'UNKNOWN' ? 'timing_uncertainty_overlap' : '',
      'opening_motion_sec': opening['motion_sec'],
      'closing_motion_sec': closing['motion_sec'],
      'opening_pause_sec': opening['pause_sec'],
      'closing_pause_sec': closing['pause_sec'],
      'decision_mode': decisionMode,
      'interval_result': intervalResult,
      'motion_difference_sec': (opening['motion_sec'] as double) - (closing['motion_sec'] as double),
    };
  }
  // ===========================================================================================
  // elbow_height_open rule. Ported from _lock_elbow_height_reference / _elbow_height_window /
  // _elbow_height_phase / _elbow_height_summary / _update_opening_feedback. pec-fly only.
  // ===========================================================================================

  List<HistoryRow> _windowAround(double center, double r) => [
    for (final row in history.items)
      if ((row.timestampSec - center).abs() <= r + 1e-9) row,
  ];

  String _swap(String side) => side == 'left' ? 'right' : 'left';
  String _elbowLabel(String? anatomical) =>
      anatomical == 'left' ? '左肘' : (anatomical == 'right' ? '右肘' : '肘部（左右未确认）');

  /// Build the elbow-height feedback text for one (phase, side, direction).
  ///
  /// Per-action wording comes from the rule's `feedback_high` / `feedback_low`
  /// strings, where the `{side}` placeholder is replaced by [label] (左肘/右肘/
  /// 肘部（左右未确认）). This lets each action speak its own language (pec-fly vs
  /// chest press) from its own rules.json. If the configured string is absent,
  /// fall back to the legacy hard-coded phrasing so existing pec-fly configs
  /// that don't set these fields stay byte-identical.
  String _elbowMessage(
    Map<dynamic, dynamic> rule,
    bool isEffort,
    String label,
    String dir,
  ) {
    final template = rule[dir == 'high' ? 'feedback_high' : 'feedback_low'];
    if (template is String && template.isNotEmpty) {
      return template.replaceAll('{side}', label);
    }
    // Legacy fallback: 合拢/打开阶段 for the effort/return phase.
    final phaseWord = isEffort ? '合拢阶段' : '打开阶段';
    return phaseWord + label + (dir == 'high' ? '偏高' : '偏低');
  }

  void _lockElbowHeightReference(HistoryRow sample, bool confirmed) {
    final rule = cfg.ruleFor('elbow_height_open');
    final center = sample.timestampSec;
    final r = (rule['window_half_width_sec'] as num).toDouble();
    if (!confirmed ||
        !(rule['supported_views'] as List).contains(observationView) ||
        history.isEmpty ||
        history.first.timestampSec > center - r + 1e-9 ||
        history.last.timestampSec < center + r - 1e-9) {
      return;
    }
    final window = _windowAround(center, r);
    for (final side in const ['left', 'right']) {
      final good = <(double, ElbowHeightGeometry)>[
        for (final row in window)
          if (row.elbowHeightGeometry?[side] != null)
            (row.timestampSec, row.elbowHeightGeometry![side]!),
      ];
      if (!elbowHeightScales.containsKey(side) &&
          good.length >= (rule['minimum_valid_samples'] as num) &&
          good.length / window.length >= (rule['minimum_window_coverage'] as num) &&
          good.last.$1 - good.first.$1 >= (rule['minimum_observed_span_sec'] as num) &&
          maxDiff([for (final g in good) g.$1], fallback: 0) <=
              (rule['maximum_sample_interval_sec'] as num) + 1e-9) {
        elbowHeightScales[side] = median([for (final g in good) g.$2.lengthPx]);
      }
    }
  }

  Map<String, Object?> _elbowHeightWindow(List<HistoryRow> window) {
    final rule = cfg.ruleFor('elbow_height_open');
    final reason = (rule['supported_views'] as List).contains(observationView)
        ? ''
        : 'unsupported_or_unconfirmed_view';
    final checks = <String, Map<String, Object?>>{};
    final messages = <String>[];
    final mapping = rule['left_right_mapping'] as String;
    final fraction = (rule['minimum_consistent_fraction'] as num).toDouble();
    final ratio = rule['projection_ratio_range'] as List;
    final lowRatio = (ratio[0] as num).toDouble();
    final highRatio = (ratio[1] as num).toDouble();

    for (final side in const ['left', 'right']) {
      final bounds = (rule['sides'] as Map)[side] as Map;
      final check = <String, Object?>{
        'result': 'UNKNOWN',
        'direction': null,
        'd': null,
        'reason': reason,
        'coverage': 0.0,
        'reference_length_px': elbowHeightScales[side],
        ...bounds.map((k, v) => MapEntry(k as String, v as Object?)),
      };
      checks[side] = check;
      if (reason.isNotEmpty) continue;

      final scaleRef = elbowHeightScales[side];
      final good = <(double, ElbowHeightGeometry)>[
        for (final row in window)
          if (row.elbowHeightGeometry?[side] != null)
            (row.timestampSec, row.elbowHeightGeometry![side]!),
      ];
      final gated = <(double, ElbowHeightGeometry)>[
        for (final g in good)
          if (scaleRef != null &&
              lowRatio <= g.$2.lengthPx / scaleRef &&
              g.$2.lengthPx / scaleRef <= highRatio)
            g,
      ];
      final coverage = window.isNotEmpty ? gated.length / window.length : 0.0;
      check['coverage'] = coverage;
      check['reference_length_px'] = scaleRef;
      check['valid_samples'] = gated.length;

      if (gated.length < (rule['minimum_evaluation_samples'] as num) ||
          coverage < (rule['minimum_window_coverage'] as num) ||
          gated.last.$1 - gated.first.$1 < (rule['minimum_evaluation_span_sec'] as num) - 1e-9 ||
          maxDiff([for (final g in gated) g.$1], fallback: 0) >
              (rule['maximum_sample_interval_sec'] as num) + 1e-9) {
        check['reason'] = 'insufficient_side_observation_or_reference';
        continue;
      }

      final values = [for (final g in gated) g.$2.offsetPx / scaleRef!];
      final d = median(values);
      final variation = quantile([for (final v in values) (v - d).abs()], 0.95);
      check['d'] = d;
      check['temporal_deviation_p95'] = variation;
      final high = (bounds['T_high'] as num).toDouble();
      final low = (bounds['T_low'] as num).toDouble();
      final u = (bounds['threshold_tolerance'] as num).toDouble();
      final highFail = high - u;
      final lowFail = low + u;
      final passMin = highFail;
      final passMax = lowFail;
      check['high_fail_boundary'] = highFail;
      check['pass_min'] = passMin;
      check['pass_max'] = passMax;
      check['low_fail_boundary'] = lowFail;

      if (variation > (bounds['maximum_window_deviation'] as num)) {
        check['reason'] = 'unstable_side_measurement';
      } else if (d < highFail - 1e-9 && fractionWhere(values, (v) => v < highFail - 1e-9) > fraction) {
        check['result'] = 'FAIL';
        check['direction'] = 'high';
      } else if (d > lowFail + 1e-9 && fractionWhere(values, (v) => v > lowFail + 1e-9) > fraction) {
        check['result'] = 'FAIL';
        check['direction'] = 'low';
      } else if (passMin - 1e-9 <= d &&
          d <= passMax + 1e-9 &&
          fractionWhere(values, (v) => v >= passMin - 1e-9 && v <= passMax + 1e-9) > fraction) {
        check['result'] = 'PASS';
      } else if ((highFail - 1e-9 <= d && d <= passMin + 1e-9) ||
          (passMax - 1e-9 <= d && d <= lowFail + 1e-9)) {
        check['reason'] = 'threshold_tolerance_band';
      } else {
        check['reason'] = 'inconsistent_window';
      }

      final anatomical = mapping == 'coco' ? side : (mapping == 'swapped' ? _swap(side) : null);
      check['anatomical_side'] = anatomical;
      if (check['result'] == 'FAIL') {
        // This window-level message is no longer consumed for user feedback —
        // both the summary and live paths now rebuild wording via _elbowMessage
        // (config-driven {side} templates). Kept only as a raw diagnostic in the
        // returned window map; do not rely on it for the final phrase.
        messages.add(_elbowLabel(anatomical) + (check['direction'] == 'high' ? '偏高' : '偏低'));
      }
    }
    final results = [for (final c in checks.values) c['result']];
    return {
      'result': results.contains('FAIL')
          ? 'FAIL'
          : (results.every((r) => r == 'PASS') ? 'PASS' : 'UNKNOWN'),
      'sides': checks,
      'message': messages.join('、'),
      'window_start_sec': window.first.timestampSec,
      'window_end_sec': window.last.timestampSec,
      'left_right_mapping': mapping,
      'validation_ready': false,
    };
  }

  double _dirKey(Map<String, Object?> e, String dir) {
    final d = (e['d'] as num).toDouble();
    final tHigh = (e['T_high'] as num).toDouble();
    final tLow = (e['T_low'] as num).toDouble();
    return dir == 'high' ? tHigh - d : d - tLow;
  }

  double _absKey(Map<String, Object?> e) {
    final d = (e['d'] as num).toDouble();
    final tHigh = (e['T_high'] as num).toDouble();
    final tLow = (e['T_low'] as num).toDouble();
    final a = tHigh - d;
    final b = d - tLow;
    return a > b ? a : b;
  }

  void _updateOpeningFeedback(HistoryRow row) {
    final rule = cfg.ruleFor('elbow_height_open');
    if (currentRep == null || phase != returnPhase || !cfg.ruleEnabled('elbow_height_open')) return;
    final height = currentRep!.rules['elbow_height_open'];
    if (height == null) return;
    // Effort-phase progress is frozen for both phases; key it by this action's
    // effort phase, not a hard-coded 'closing'.
    final effortPhaseMap = (height['phases'] as Map?)?[_effortKey] as Map?;
    final progress = effortPhaseMap?['progress'] as Map<String, Object?>?;
    if (progress == null) return;
    final gapSpan = progress['gap_span'] as double?;
    if (gapSpan == null || gapSpan < (rule['minimum_gap_span'] as num)) return;
    final rRange = rule['opening_r_range'] as List;
    final rLow = (rRange[0] as num).toDouble();
    final rHigh = (rRange[1] as num).toDouble();
    final gapMin = progress['gap_min'] as double;
    final window = <HistoryRow>[];
    final hist = history.toList();
    for (var i = hist.length - 1; i >= 0; i--) {
      final sample = hist[i];
      if (sample.timestampSec < row.timestampSec - (rule['evaluation_window_sec'] as num) - 1e-9) {
        break;
      }
      final gap = sample.dFiltered;
      final r = gap == null ? null : (gap - gapMin) / gapSpan;
      if (!sample.valid || r == null || !(rLow <= r && r <= rHigh)) break;
      if (window.isNotEmpty &&
          window.last.timestampSec - sample.timestampSec >
              (rule['maximum_sample_interval_sec'] as num) + 1e-9) {
        break;
      }
      window.add(sample);
    }
    if (window.isEmpty) return;
    final check = _elbowHeightWindow(window.reversed.toList());
    if (check['result'] == 'FAIL') {
      height['result'] = 'FAIL';
      final returnPhaseMap =
          (height['phases'] as Map)[_returnKey] as Map<String, Object?>;
      returnPhaseMap['result'] = 'FAIL';
      returnPhaseMap['in_progress'] = true;
      (check['sides'] as Map).forEach((side, ev) {
        final evidence = ev as Map<String, Object?>;
        if (evidence['result'] == 'FAIL') {
          for (final summary in [
            (returnPhaseMap['sides'] as Map)[side] as Map<String, Object?>,
            (height['sides'] as Map)[side] as Map<String, Object?>,
          ]) {
            final dirSet = {
              ...((summary['directions'] as List?)?.cast<String>() ?? const <String>[]),
              evidence['direction'] as String,
            }.toList()
              ..sort();
            summary.addAll(evidence);
            summary['directions'] = dirSet;
          }
        }
      });
      final msg = height['message'] as String;
      final messages = msg.isNotEmpty ? msg.split('、') : <String>[];
      // Live return-phase feedback: rebuild each failing side's text through the
      // same config-driven _elbowMessage path the summary uses (isEffort=false),
      // so live and summary wording are identical and per-action configurable.
      (check['sides'] as Map).forEach((_, ev) {
        final evidence = ev as Map<String, Object?>;
        if (evidence['result'] != 'FAIL') return;
        final label = _elbowLabel(evidence['anatomical_side'] as String?);
        messages.add(
          _elbowMessage(rule, false, label, evidence['direction'] as String),
        );
      });
      height['message'] = LinkedHashSet<String>.from(messages).join('、');
      final existing = height['live_opening_failures'] as List?;
      if (existing != null) {
        existing.add(check);
      } else {
        height['live_opening_failures'] = <Map<String, Object?>>[check];
      }
    }
  }

  // ===========================================================================================
  // Endpoint aggregation + segmentation state machine + rep emission + finish.
  // Ported from _endpoint / _segment / _emit / finish; shared causal cycle for all configured features.
  // ===========================================================================================

  Map<String, Object?> normalizationState() => {
        'mode': cfg.normalizationMode,
        'status': scale.status,
        'shoulder_width_px': scale.width,
        'horizontal_axis': [scale.axis.x, scale.axis.y],
        'sample_count': scale.sampleCount,
        'amplitude_thresholds_ready': cfg.amplitudeReady,
        'observation_view': observationView,
        'amplitude_rules_ready': Map<String, bool>.of(cfg.rangeReady),
        'open_reference_frame': openReference?.frameIndex,
        'open_reference_source': openReference?.source,
        'open_reference_scope': openReference?.scope,
        'automatic_reference_status': autoReferenceStatus,
      };

  Endpoint _endpoint(String kind, HistoryRow sample, bool confirmed, {bool asSettled = false}) {
    var window = _windowAround(sample.timestampSec, radius);
    if (cfg.realtimeEnabled && window.length < 3) {
      final rows = history.toList();
      final at = rows.indexWhere((r) => r.frameIndex == sample.frameIndex);
      if (at > 0 && at + 1 < rows.length) {
        final nearby = rows.sublist(at - 1, at + 2);
        final center = sample.timestampSec;
        if (center - nearby.first.timestampSec <= 0.10 + 1e-9 &&
            nearby.last.timestampSec - center <= 0.10 + 1e-9) {
          window = nearby;
        }
      }
    }
    final context =
        history.isNotEmpty &&
        history.first.timestampSec <= sample.timestampSec - radius &&
        history.last.timestampSec >= sample.timestampSec + radius;
    final distance = [
      for (final r in window)
        if (r.valid) r.dFiltered!,
    ];
    final values = [
      for (final r in window)
        if (r.valid) r.q!,
    ];
    final poses = [
      for (final r in window)
        if (r.openingPose != null) r.openingPose!,
    ];
    if (kind == 'open' && cfg.ruleEnabled('elbow_height_open')) {
      _lockElbowHeightReference(sample, confirmed);
    }
    List<double>? medianPose;
    if (poses.isNotEmpty) {
      final n = poses.first.length;
      medianPose = [
        for (var j = 0; j < n; j++) median([for (final p in poses) p[j]]),
      ];
    }
    final observed = confirmed && context && window.length >= 3 && window.every((r) => r.valid);
    return Endpoint(
      frameIndex: sample.frameIndex,
      timestampSec: sample.timestampSec,
      seen: sample.seen,
      good: sample.good,
      sampleValid: sample.valid,
      kind: kind,
      dFiltered: distance.isNotEmpty ? median(distance) : sample.dFiltered,
      q: values.isNotEmpty ? median(values) : sample.q,
      observed: observed,
      confirmedReversal: asSettled ? false : confirmed,
      windowSamples: window.length,
      openingPose: medianPose,
      openingPoseObserved:
          confirmed && context && window.length >= 3 && poses.length == window.length,
      confirmation: asSettled ? 'settled_return' : null,
      sourceRow: sample,
      // Freeze the row's shoulder-tilt map as it is NOW (before _updateShoulderFeedback mutates
      // result/progress later this frame), so the serialized endpoint reflects segment-time state.
      frozenShoulderTilt:
          sample.shoulderTilt == null ? null : Map<String, Object?>.of(sample.shoulderTilt!),
    );
  }

  /// 重复区间 [start]..[end] 内逐帧主关键点平均置信度的均值；区间内没有任何
  /// 置信度观测时返回 null（调用方不得据此抑制计次）。
  double? _repMeanKeypointConfidence(Endpoint start, Endpoint end) {
    var sum = 0.0;
    var n = 0;
    for (final r in history.items) {
      if (r.timestampSec < start.timestampSec || r.timestampSec > end.timestampSec) {
        continue;
      }
      final c = r.meanKeypointConfidence;
      if (c != null) {
        sum += c;
        n += 1;
      }
    }
    return n == 0 ? null : sum / n;
  }

  RepEvent _emit(Endpoint closed, String status, {bool preview = false}) {
    final start = this.start ?? opened!;
    final end = (cfg.repCycle == 'open_close_open' && opened != null) ? opened! : closed;
    final total = end.seen - start.seen + 1;
    final coverage = (end.good - start.good + (start.sampleValid ? 1 : 0)) / total;
    if (!preview) {
      repId += 1;
      // 有效重复计次移到规则判定之后：完整相位确认逻辑不变，另叠加
      // confidence_min / severe_error_no_count 两个可配置闸门（见下方）。
    }
    final metrics = <String, Object?>{
      'q_open': opened?.q,
      'q_close': closed.q,
      'normalized_gap_open': opened?.dFiltered,
      'normalized_gap_close': closed.dFiltered,
      'initial_arm_pose_rmse': null,
      'initial_pose_shortfall': null,
    };
    if (opened != null &&
        opened!.openingPose != null &&
        openReference != null &&
        scale.width != null) {
      final reference = _armPose(openReference!.rawPose); // flat-8
      final openedPose = opened!.openingPose!;
      var sq = 0.0;
      for (var i = 0; i < reference.length; i++) {
        final d = openedPose[i] - reference[i];
        sq += d * d;
      }
      metrics['initial_arm_pose_rmse'] = math.sqrt(sq / reference.length);
      if (closed.openingPose != null) {
        final closedPose = closed.openingPose!;
        final dir = [for (var i = 0; i < reference.length; i++) closedPose[i] - reference[i]];
        final span = math.sqrt(dir.fold<double>(0, (a, v) => a + v * v));
        final minSpan = ((cfg.rules['opening_reference'] as Map?)?['min_direction_span'] as num?)
                ?.toDouble() ??
            0.1;
        if (span / math.sqrt(8) >= minSpan) {
          var dot = 0.0;
          for (var i = 0; i < reference.length; i++) {
            dot += (openedPose[i] - reference[i]) * (dir[i] / span);
          }
          metrics['initial_pose_shortfall'] = math.max(0.0, dot / math.sqrt(8));
        }
      }
    }

    final checks = <String, Map<String, Object?>>{};
    for (final entry in cfg.rulesMap.entries) {
      final name = entry.key as String;
      final rule = entry.value as Map<dynamic, dynamic>;
      if (!((rule['enabled'] as bool?) ?? true)) {
        checks[name] = <String, Object?>{'result': 'DISABLED'};
        continue;
      }
      if (name == 'open_range' && rule['metric'] == 'shoulder_elbow_open_angle_deg') {
        final check = openingAngleSummary(opened, status, coverage, preview: preview);
        checks[name] = check;
        metrics['opening_angle_deg'] = check['value'];
        continue;
      }
      if (name == 'bilateral_sync') {
        final check = _bilateralPushSummary(start, closed, coverage, status, preview: preview);
        checks[name] = check;
        metrics['bilateral_push_phase_lag_sec'] = check['value'];
        continue;
      }
      if (name == 'tempo') {
        checks[name] = _tempo(closed, status, coverage, rule);
        continue;
      }
      if (name == 'elbow_height_open') {
        checks[name] = _elbowHeightSummary(start, closed);
        continue;
      }
      if (MetricRule.isMetricRule(rule)) {
        checks[name] = _metricSummary(
          cfg.metricRules.firstWhere((r) => r.name == name),
          start,
          end,
          coverage,
          complete: !preview &&
              const ['complete_reversal_confirmed', 'complete_settled_return'].contains(status),
        );
        checks[name]!['rep_id'] = repId + (preview ? 1 : 0);
        continue;
      }
      if (name == 'shoulder_shrug') {
        checks[name] = _shrugSummary(
          start,
          this.closed,
          end.timestampSec,
          complete:
              !preview &&
              const ['complete_reversal_confirmed', 'complete_settled_return'].contains(status),
        );
        checks[name]!['rep_id'] = repId + (preview ? 1 : 0);
        continue;
      }
      if (name == 'shoulder_tilt') {
        checks[name] = _shoulderSummary(start, closed, end, status, preview: preview);
        continue;
      }
      if (name == 'elbow_flexion_compensation') {
        checks[name] = _flexionSummary(start, closed);
        continue;
      }
      final endpoint = name == cfg.returnRule ? opened : closed;
      if (!cfg.rangeNames.contains(name)) {
        throw ArgumentError('Unsupported enabled rule: $name');
      }
      final value = metrics[rule['metric']];
      final threshold = rule['threshold'];
      final margin = cfg.autoScale ? rule['uncertainty_margin'] : cfg.uncertaintyQ;
      var reason = '';
      if (status == 'observation_gap') {
        reason = 'observation_gap';
      } else if (coverage <
          ((cfg.rules['gate_policy'] as Map)['observation_coverage_min'] as num)) {
        reason = 'insufficient_observation_coverage';
      } else if (endpoint == null || !endpoint.observed) {
        reason = (name == cfg.pressRule && status == 'right_censored')
            ? 'right_censored_close'
            : 'missing_endpoint';
      } else if (!((rule['supported_views'] as List?) ?? [observationView]).contains(
        observationView,
      )) {
        reason = 'unsupported_or_unconfirmed_view';
      } else if (name == cfg.returnRule && cfg.needsOpenReference && openReference == null) {
        reason = 'initial_open_reference_required';
      } else if (name == cfg.returnRule &&
          cfg.needsOpenReference &&
          openReference!.scope == 'observed_open_only') {
        reason = 'recovered_open_not_full_rom_verified';
      } else if (name == cfg.returnRule &&
          cfg.needsOpenReference &&
          openReference!.view != observationView) {
        reason = 'reference_view_changed';
      } else if (name == cfg.returnRule &&
          cfg.needsOpenReference &&
          openReference!.timestampSec > endpoint.timestampSec) {
        reason = 'reference_captured_after_endpoint';
      } else if (name == cfg.returnRule && cfg.needsOpenReference && !endpoint.openingPoseObserved) {
        reason = 'opening_arm_pose_not_observable';
      } else if (rule['metric'] == 'initial_pose_shortfall' && !closed.openingPoseObserved) {
        reason = 'closing_direction_not_observable';
      } else if (closed.timestampSec - start.timestampSec < 2 * radius + cfg.reversalConfirmSec ||
          (name == cfg.returnRule &&
              endpoint.timestampSec - closed.timestampSec < 2 * radius + cfg.reversalConfirmSec)) {
        reason = 'insufficient_separated_endpoint_context';
      } else if (name == cfg.returnRule && openReference!.timestampSec > start.timestampSec) {
        reason = 'reference_not_available_at_attempt_start';
      } else if (value == null) {
        reason = 'measurement_unavailable';
      } else if (!(cfg.rangeReady[name] ?? false)) {
        reason =
            (rule['validation_reason'] as String?) ?? 'cross_person_amplitude_thresholds_unvalidated';
      } else if (threshold == null) {
        reason = 'amplitude_threshold_not_configured';
      } else if (margin == null) {
        reason = 'amplitude_uncertainty_not_configured';
      } else if ((threshold as num) - (margin as num) <= (value as num) &&
          (value) <= (threshold) + (margin)) {
        reason = 'near_threshold_tolerance';
      }
      if (reason.isNotEmpty) {
        checks[name] = <String, Object?>{
          'result': 'UNKNOWN',
          'reason': reason,
          'value': value,
          'threshold': threshold,
        };
      } else {
        final op = rule['operator'];
        if (op != '<=' && op != '>=') {
          throw ArgumentError('Unsupported rule operator: $op');
        }
        final passed =
            op == '<=' ? (value as num) <= (threshold as num) : (value as num) >= (threshold as num);
        checks[name] = <String, Object?>{
          'result': passed ? 'PASS' : 'FAIL',
          'value': value,
          'threshold': threshold,
        };
      }
    }

    // 有效重复计次：完整相位（下降→底部→上升）的确认状态仍是计次前提，
    // 在此基础上叠加两个可配置闸门（rules.rep_counting）：
    //   1) severe_error_no_count：本次重复含 high 级错误（严重代偿）则不计次；
    //   2) confidence_min：重复区间内主关键点平均置信度低于阈值则不计次。
    // 无置信度数据时不做抑制（不造数）；被抑制的原因随事件输出，供复盘展示。
    final completes =
        const {'complete_reversal_confirmed', 'complete_settled_return'}.contains(status);
    String? suppressedReason;
    double? repMeanConfidence;
    if (!preview && completes) {
      repMeanConfidence = _repMeanKeypointConfidence(start, end);
      if (cfg.severeErrorNoCount &&
          checks.entries.any(
            (e) =>
                e.value['result'] == 'FAIL' &&
                severityForErrorCode(
                  e.key,
                  metric: cfg.ruleFor(e.key)['metric'] as String?,
                ) ==
                ErrorSeverity.high,
          )) {
        suppressedReason = 'severe_error';
      } else if (repMeanConfidence != null && repMeanConfidence < cfg.confidenceMin) {
        suppressedReason = 'low_confidence';
      }
      if (suppressedReason == null) completedReps += 1;
    }
    metrics['rep_mean_keypoint_confidence'] = repMeanConfidence;
    metrics['rep_count_suppressed_reason'] = suppressedReason;

    final result = RepEvent(
      repId: repId + (preview ? 1 : 0),
      completedReps: completedReps,
      emittedAtSec: lastTime,
      feedbackStage: preview ? 'in_progress' : 'final',
      trackId: trackId,
      status: status,
      startEp: start,
      openEp: opened,
      closeEp: closed,
      endEp: end,
      repCycle: (cfg.rules['rep_cycle'] as String?) ?? cfg.repCycle,
      observationCoverage: coverage,
      rules: checks,
      metrics: metrics,
      mode: cfg.mode,
      productionErrorFeedbackEnabled: cfg.feedbackEnabled,
      normalization: normalizationState(),
      progressScope: cfg.autoScale ? 'single_template_index_only' : 'fixed_reference',
      openReference: openReference,
    );
    if (!preview) {
      lastRep = result;
      currentRep = null;
    }
    return result;
  }

  /// Summarize one metric_threshold rule over the repetition [anchor]..[end]. Samples are the
  /// per-frame metric values recorded in history, each tagged with the phase it was taken in.
  Map<String, Object?> _metricSummary(
    MetricRule rule,
    Endpoint anchor,
    Endpoint end,
    double coverage, {
    required bool complete,
  }) {
    final gate = (cfg.rules['gate_policy'] as Map)['observation_coverage_min'] as num;
    if (coverage < gate) {
      return {
        'result': 'UNKNOWN',
        'reason': 'insufficient_observation_coverage',
        'metric': rule.metric,
        'value': null,
        'threshold': rule.thresholdFor(observationView),
        'message': '',
      };
    }
    final samples = <MetricSample>[
      for (final r in history.items)
        if (r.valid &&
            r.timestampSec >= anchor.timestampSec &&
            r.timestampSec <= end.timestampSec &&
            r.metricValues?[rule.name] != null)
          MetricSample(
            r.timestampSec,
            r.metricValues![rule.name]!['left'],
            r.metricValues![rule.name]!['right'],
            r.phase,
          ),
    ];
    return evaluateMetricRule(
      rule,
      samples,
      view: observationView,
      effortPhase: effortPhase,
      returnPhase: returnPhase,
      setupBaseline: rule.baselineSetup ? _setupBaseline(rule.name) : const {},
      complete: complete,
    );
  }

  Map<String, Object?> _bilateralPushSummary(
    Endpoint anchor,
    Endpoint pushed,
    double coverage,
    String status, {
    required bool preview,
  }) {
    final rule = cfg.ruleFor('bilateral_sync');
    final check = <String, Object?>{
      'result': 'UNKNOWN',
      'reason': 'push_endpoint_not_confirmed',
      'metric': rule['metric'],
      'unit': 'sec',
      'value': null,
      'threshold': rule['threshold_sec'],
      'evaluation_mode': 'full_push',
      'message': '',
    };
    if (!(rule['supported_views'] as List).contains(observationView)) {
      return {...check, 'reason': 'unsupported_or_unconfirmed_view'};
    }
    if (!pushed.observed ||
        !pushed.confirmedReversal ||
        !anchor.observed ||
        (!preview &&
            !const ['complete_reversal_confirmed', 'complete_settled_return'].contains(status))) {
      return check;
    }
    if (coverage < ((cfg.rules['gate_policy'] as Map)['observation_coverage_min'] as num)) {
      return {...check, 'reason': 'insufficient_observation_coverage'};
    }
    final rows = history.items
        .where(
          (r) => r.timestampSec >= anchor.timestampSec && r.timestampSec <= pushed.timestampSec,
        )
        .toList();
    final good = rows.where((r) => r.valid && r.qLeft != null && r.qRight != null).toList();
    if (good.length < (rule['minimum_valid_samples'] as num) ||
        rows.isEmpty ||
        rows.first.timestampSec > anchor.timestampSec ||
        good.length / rows.length < (rule['minimum_window_coverage'] as num) ||
        good.last.timestampSec - good.first.timestampSec <
            (rule['minimum_observed_span_sec'] as num) - 1e-9) {
      return {...check, 'reason': 'insufficient_bilateral_observation'};
    }
    final timing = rule['phase_estimation'] as Map;
    final left = _motionTime(anchor.timestampSec, pushed.timestampSec, 1, timing, side: 'left');
    final right = _motionTime(anchor.timestampSec, pushed.timestampSec, 1, timing, side: 'right');
    if (left.containsKey('reason') || right.containsKey('reason')) {
      return {...check, 'reason': left['reason'] ?? right['reason'], 'left': left, 'right': right};
    }
    if ((left['projected_span_B0'] as num) < (rule['minimum_projected_span_B0'] as num) ||
        (right['projected_span_B0'] as num) < (rule['minimum_projected_span_B0'] as num)) {
      return {...check, 'reason': 'insufficient_side_projected_motion'};
    }
    final startLag = ((left['motion_start_sec'] as num) - (right['motion_start_sec'] as num)).abs();
    final endLag = ((left['motion_end_sec'] as num) - (right['motion_end_sec'] as num)).abs();
    final lag = math.max(startLag, endLag);
    final failed = lag > (rule['threshold_sec'] as num) + 1e-9;
    return {
      ...check,
      'result': failed ? 'FAIL' : 'PASS',
      'reason': '',
      'value': lag,
      'left': left,
      'right': right,
      'start_lag_sec': startLag,
      'end_lag_sec': endLag,
      'evidence_time_sec': pushed.timestampSec,
      'evidence_phase': effortPhase,
      'message': failed ? rule['feedback'] : '',
    };
  }

  Map<String, Object?> _shrugSummary(
    Endpoint anchor,
    Endpoint? close,
    double until, {
    required bool complete,
  }) {
    final rule = shrug!;
    if (_shrugStartFrame != anchor.frameIndex) {
      _shrugStartFrame = anchor.frameIndex;
      _shrugFailure = null;
      _shrugOpenGap = anchor.dFiltered;
      // A calibrated close is causal and is not replaced by this rep's occluded endpoint.
      _shrugCloseGap = cfg.projection != null
          ? 1.0
          : ((cfg.calibration['endpoints'] as Map)['distance_close_ref'] as num).toDouble();
    }
    final span = cfg.projection != null
        ? 1.0
        : cfg.usesEffortCycle
        ? (_shrugCloseGap ?? 0) - (_shrugOpenGap ?? 0)
        : (_shrugOpenGap ?? 0) - (_shrugCloseGap ?? 0);
    final retainedStart = history.isEmpty
        ? anchor.timestampSec
        : math.max(anchor.timestampSec, history.first.timestampSec);
    final context = (anchor.frameIndex, close?.timestampSec, retainedStart);
    // Confirmed endpoints can backdate the phase/end; rebuild only when that scope changes.
    if (_shrugContext != context || (_shrugUntil != null && until < _shrugUntil!)) {
      _shrugAccumulator = ShrugAccumulator(rule.config);
      _shrugContext = context;
      _shrugUntil = null;
    }
    final additions = <HistoryRow>[];
    for (final r in history.reversed) {
      if (r.timestampSec < anchor.timestampSec ||
          (_shrugUntil != null && r.timestampSec <= _shrugUntil!)) {
        break;
      }
      if (r.timestampSec <= until) additions.add(r);
    }
    for (final r in additions.reversed) {
      final opening = close != null && r.timestampSec >= close.timestampSec;
      final closingProgress = cfg.projection != null
          ? r.q
          : r.dFiltered != null && span >= rule.config.minimumGapSpan
          ? (cfg.usesEffortCycle ? r.dFiltered! - _shrugOpenGap! : _shrugOpenGap! - r.dFiltered!) /
                span
          : null;
      final progress = closingProgress == null
          ? null
          : opening
          ? 1 - closingProgress
          : closingProgress;
      _shrugAccumulator!.add(
        ShrugFrame(
          r.shoulderShrug ??
              ShrugObservation(r.timestampSec, null, null, 'insufficient_observation'),
          opening ? returnPhase : effortPhase,
          progress,
        ),
      );
    }
    _shrugUntil = until;
    final result = _shrugAccumulator!.result(
      complete: complete,
      historyComplete: history.isNotEmpty && history.first.timestampSec <= anchor.timestampSec,
    );
    if (result['result'] == 'FAIL') {
      _shrugFailure = Map<String, Object?>.of(result);
    } else if (_shrugFailure != null) {
      for (final key in [
        'result',
        'reason',
        'value',
        'direction',
        'message',
        'evidence_time_sec',
        'evidence_phase',
        'sides_failed',
        'bilateral_confirmed',
      ]) {
        result[key] = _shrugFailure![key];
      }
    }
    result['progress_source'] = 'frozen_open_and_calibration_close';
    result['progress_gap_open_B0'] = _shrugOpenGap;
    result['progress_gap_close_B0'] = _shrugCloseGap;
    return result;
  }

  ({Vec2 offset, double? armLength, double? straightness}) _countingWrist(
    Keypoints points, int i, Vec2 shoulder, Vec2 wrist, Vec2 offset, double confidence, int w, int h,
  ) {
    final elbow = points.point(i);
    double? length;
    if (points.visible[i] >= confidence &&
        elbow.x >= 0 && elbow.x < w && elbow.y >= 0 && elbow.y < h) {
      final upper = (elbow - shoulder).norm, lower = (elbow - wrist).norm;
      if (upper > 0 && lower > 0) length = upper + lower;
    }
    return (offset: offset, armLength: length,
        straightness: length == null ? null : (wrist - shoulder).norm / length);
  }

  // The experimental counter keeps projected q for existing form checks, but counts with
  // shoulder-relative 2D travel over the arm length measured at the start of the same cycle.
  RepEvent? _segmentWristTravel(HistoryRow sample, double minimum) {
    final cycle = cfg.cycle!;
    final time = sample.timestampSec;
    if (history.length >= 2 &&
        time - history.reversed.skip(1).first.timestampSec > cycle.maximumIntervalSec + 1e-9) {
      pending = null;
      return null;
    }
    final wrists = sample.countingWrists!;
    if (_lastWristPush != null && _wristReturn == null) {
      if (wrists.any((wrist) => wrist.armLength != null)) _wristReturn = sample;
      return null;
    }
    Vec2 shift(int side, HistoryRow a, HistoryRow b) =>
        a.countingWrists![side].offset - b.countingWrists![side].offset;
    if (phase == 'SEEK') {
      var best = minimum - 1e-9;
      for (var side = 0; side < wrists.length; side++) {
        var home = _wristReturn;
        if (_lastWristPush == null) {
          // Until a push direction is known, follow this arm into flexion. Travel
          // alone is unsigned, so require observable straightening away from home.
          final current = wrists[side].straightness;
          if (current == null) continue;
          home = _firstWristHome[side];
          if (home == null || current <= home.countingWrists![side].straightness!) {
            _firstWristHome[side] = sample;
            continue;
          }
          if (current - home.countingWrists![side].straightness! < _firstPushStraightnessGain) {
            continue;
          }
        }
        if (home == null) continue;
        final length = home.countingWrists![side].armLength;
        if (length == null) continue;
        // A rebound past home is not a new push. Learn direction from the preceding cycle,
        // not from the camera view or whether the hand moved left or right on screen.
        final prior = _lastWristPush?[side];
        if (prior != null && shift(side, sample, home).dot(prior) <= 0) continue;
        final travel = shift(side, sample, home).norm / length;
        if (travel >= best) {
          best = travel;
          _countingSide = side;
          _wristReturn = home;
        }
      }
      if (_countingSide == null) return null;
      final side = _countingSide!;
      final baseline = _wristReturn!;
      final armLength = baseline.countingWrists![side].armLength!;
      start = _endpoint('open', baseline, true);
      // Prefer the last observed sample near home, not the sample when scale first locked.
      for (final row in history.reversed) {
        if (row.timestampSec < baseline.timestampSec) break;
        if (!row.valid || time - row.timestampSec < radius ||
            shift(side, row, baseline).norm / armLength > minimum / 4) {
          continue;
        }
        final endpoint = _endpoint('open', row, true);
        if (endpoint.observed) {
          start = endpoint;
          break;
        }
      }
      extreme = sample;
      phase = effortPhase;
      return null;
    }

    final side = _countingSide!, baseline = _wristReturn!;
    final anchors = baseline.countingWrists!;
    double distance(int side, HistoryRow a, HistoryRow b) =>
        shift(side, a, b).norm / anchors[side].armLength!;
    final radial = distance(side, sample, baseline);
    if (phase == effortPhase) {
      final peak = distance(side, extreme!, baseline);
      if (radial >= peak) {
        extreme = sample;
        pending = null;
      } else if (radial > peak * cycle.nearReturnFraction) {
        pending = null;
      } else if (time - (pending ??= time) >= cycle.confirmationSec - 1e-9) {
        closed = _endpoint('close', extreme!, true);
        currentRep = _emit(closed!, 'phase_in_progress', preview: true);
        extreme = sample;
        phase = returnPhase;
        pending = null;
      }
      return null;
    }

    final peakRow = closed!.sourceRow!;
    final push = shift(side, peakRow, baseline);
    final peak = push.norm / anchors[side].armLength!;
    // A change in wrist height across the push axis is not a shorter return.
    final projectionScale = peak / push.dot(push);
    double alongPush(HistoryRow row) => shift(side, row, baseline).dot(push) * projectionScale;
    final position = alongPush(sample);
    if (position < alongPush(extreme!)) extreme = sample;
    final returned = extreme!;
    final trough = alongPush(returned);
    if (peak - trough < minimum - 1e-9) {
      pending = null;
      return null;
    }
    final reachedHome = trough <= peak * (1 - cycle.nearReturnFraction);
    final reversed = position >= trough + minimum / 4 &&
        time - returned.timestampSec >= cycle.confirmationSec - 1e-9;
    RepEvent? event;
    if (reachedHome) {
      var settled = false;
      if (!reversed) {
        for (final row in history.reversed) {
          if (!row.valid || row.timestampSec < peakRow.timestampSec ||
              distance(side, row, returned) > minimum / 5) {
            break;
          }
          if (time - row.timestampSec >= cycle.settledSec - 1e-9) {
            settled = true;
            break;
          }
        }
      }
      if (!reversed && !settled) return null;
      opened = _endpoint('open', returned, true, asSettled: !reversed);
      event = _emit(closed!, reversed ? 'complete_reversal_confirmed' : 'complete_settled_return');
    } else {
      // A pause halfway back is not a new starting position. Require a sustained next push.
      if (!reversed) {
        pending = null;
        return null;
      }
      if (time - (pending ??= time) < cycle.confirmationSec - 1e-9) return null;
      currentRep = null;
    }
    // A confirmed but short return is only a new starting position, not a completion.
    _lastWristPush = [
      for (var i = 0; i < anchors.length; i++) shift(i, peakRow, baseline),
    ];
    _wristReturn = returned.countingWrists!.any((wrist) => wrist.armLength != null) ? returned : null;
    _countingSide = null;
    start = opened = closed = null;
    extreme = null;
    pending = null;
    phase = 'SEEK';
    return event;
  }

  bool _enoughSideMotion(Endpoint? anchor, HistoryRow end, bool returning) {
    final cycle = cfg.cycle;
    if (cycle == null || cycle.minimumSideExcursion == 0) return true;
    final a = anchor?.sourceRow;
    final direction = returning ? -1 : 1;
    return a?.qLeft != null &&
        a?.qRight != null &&
        end.qLeft != null &&
        end.qRight != null &&
        direction * (end.qLeft! - a!.qLeft!) >= cycle.minimumSideExcursion &&
        direction * (end.qRight! - a.qRight!) >= cycle.minimumSideExcursion;
  }

  RepEvent? _segment(HistoryRow sample) {
    final q = sample.q!;
    final time = sample.timestampSec;
    if (cfg.cycle != null &&
        history.length >= 2 &&
        time - history.reversed.skip(1).first.timestampSec > cfg.cycle!.maximumIntervalSec + 1e-9) {
      pending = null;
      return null;
    }
    if (phase == 'SEEK') {
      if (cfg.realtimeEnabled &&
          cfg.autoReferenceEnabled &&
          cfg.needsOpenReference &&
          openReference == null) {
        return null;
      }
      low = (low == null || q < low!.q! || (cfg.usesEffortCycle && q == low!.q!)) ? sample : low;
      high = (high == null || q > high!.q!) ? sample : high;
      if (high!.q! - low!.q! < cfg.reversalQ) return null;
      if (high!.timestampSec > low!.timestampSec) {
        start = _endpoint('open', low!, false);
        if (openReference != null &&
            openReference!.scope == 'observed_open_only' &&
            openReference!.capturePhase == 'SEEK') {
          HistoryRow? anchor;
          for (final r in history.items) {
            if (r.frameIndex == openReference!.frameIndex) {
              anchor = r;
              break;
            }
          }
          if (anchor != null && anchor.timestampSec < high!.timestampSec) {
            start = _endpoint('open', anchor, true);
          }
        }
        if (cfg.usesEffortCycle) {
          start = _endpoint('open', low!, true);
          if (cfg.projection != null && !start!.observed) {
            // A nearby fully observed start can replace an extremum adjacent to an invalid frame.
            Endpoint? observed;
            for (final r in history.items) {
              if (!r.valid ||
                  r.timestampSec < low!.timestampSec ||
                  r.timestampSec >= high!.timestampSec ||
                  r.q! > low!.q! + cfg.cycle!.reversal) {
                continue;
              }
              final candidate = _endpoint('open', r, true);
              if (candidate.observed && (observed == null || candidate.q! < observed.q!)) {
                observed = candidate;
              }
            }
            if (observed == null) return null;
            start = observed;
          }
        }
        phase = effortPhase;
        extreme = high;
      } else {
        closed = _endpoint('close', high!, false);
        phase = returnPhase;
        extreme = low;
      }
      return null;
    }
    final opening = phase == returnPhase;
    if ((opening && q < extreme!.q!) || (!opening && q > extreme!.q!)) {
      extreme = sample;
      pending = null;
    }
    final reversedQ = opening ? q - extreme!.q! : extreme!.q! - q;
    var reversalQ = cfg.reversalQ;
    if (cfg.realtimeEnabled) {
      final anchor = opening ? closed : start;
      if (anchor == null ||
          (extreme!.q! - anchor.q!).abs() < reversalQ ||
          !_enoughSideMotion(anchor, extreme!, opening)) {
        pending = null;
        return null;
      }
      reversalQ = cfg.cycle?.reversal ?? (cfg.realtime['endpoint_reversal_q'] as num).toDouble();
    }
    HistoryRow? settled;
    if (cfg.realtimeEnabled && opening && start != null && closed != null) {
      final duration =
          cfg.cycle?.settledSec ?? (cfg.realtime['settled_return_sec'] as num).toDouble();
      final minSamples = cfg.cycle?.minimumStableSamples ?? 5;
      final tail = <HistoryRow>[];
      for (final r in history.toList().reversed) {
        tail.add(r);
        if (tail.length >= minSamples && time - r.timestampSec >= duration - 1e-9) break;
      }
      final tailOrdered = tail.reversed.toList();
      final reference = openReference?.rawPose;
      double? referenceQ;
      if (!cfg.usesEffortCycle && reference != null && scale.width != null) {
        final referenceGap = ((reference[2] - reference[5]).dot(scale.axis)).abs() / scale.width!;
        referenceQ = (cfg.openRef - referenceGap) / cfg.span;
      } else if (start!.observed) {
        referenceQ = start!.q;
      }
      final span = referenceQ == null ? null : closed!.q! - referenceQ;
      final nearReturn =
          span != null &&
          tailOrdered.every(
            (r) =>
                r.valid &&
                r.q != null &&
                r.q! <=
                    referenceQ! +
                        (1 -
                                (cfg.cycle?.nearReturnFraction ??
                                    (cfg.realtime['near_return_fraction'] as num))) *
                            span,
          );
      final tempoPhaseEst = (cfg.ruleFor('tempo')['phase_estimation'] as Map?) ?? const {};
      final maxInterval =
          cfg.cycle?.maximumIntervalSec ?? (tempoPhaseEst['maximum_sample_interval_sec'] as num);
      final stableRange = cfg.cycle?.maximumSettledRange;
      if (span != null &&
          span >= cfg.reversalQ &&
          nearReturn &&
          tailOrdered.length >= minSamples &&
          tailOrdered.every((r) => r.valid && r.dFiltered != null) &&
          tailOrdered.last.timestampSec - tailOrdered.first.timestampSec >= duration - 1e-9 &&
          maxDiff([for (final r in tailOrdered) r.timestampSec]) <= maxInterval + 1e-9 &&
          (stableRange != null
              ? ptp([for (final r in tailOrdered) r.q!]) <= stableRange
              : ptp([for (final r in tailOrdered) r.dFiltered!]) <=
                    (tempoPhaseEst['pause_speed_max_B0_per_sec'] as num) * duration)) {
        settled = tailOrdered[tailOrdered.length ~/ 2];
        final openRule = cfg.ruleFor('open_range');
        if (openRule['metric'] == 'shoulder_elbow_open_angle_deg') {
          final half = (openRule['window_half_width_sec'] as num).toDouble();
          settled = tailOrdered.lastWhere((r) => time - r.timestampSec >= half - 1e-9);
        }
      }
    }
    if (settled == null) {
      if (reversedQ < reversalQ) {
        pending = null;
        return null;
      }
      pending ??= time;
      if (time - pending! < cfg.reversalConfirmSec) return null;
    }
    final openRule = cfg.ruleFor('open_range');
    if (opening &&
        openRule['metric'] == 'shoulder_elbow_open_angle_deg' &&
        time - (settled ?? extreme!).timestampSec <
            (openRule['window_half_width_sec'] as num) - 1e-9) {
      return null;
    }
    final endpoint = _endpoint(
      opening ? 'open' : 'close',
      settled ?? extreme!,
      true,
      asSettled: settled != null,
    );
    RepEvent? event;
    if (opening) {
      if (cfg.autoReferenceEnabled &&
          ((cfg.autoReferenceConfig['recover_observed_open'] as bool?) ?? false) &&
          openReference == null &&
          endpoint.observed) {
        captureOpenReference(
          source: 'automatic_observed_open_reversal',
          frameIndex: endpoint.frameIndex,
        );
      }
      opened = endpoint;
      if (start != null && closed != null) {
        final incompleteStart =
            ((cfg.autoReferenceConfig['recover_observed_open'] as bool?) ?? false) &&
                !start!.observed &&
                (openReference == null || openReference!.scope == 'observed_open_only');
        event = _emit(
          closed!,
          incompleteStart
              ? 'left_censored'
              : (settled != null ? 'complete_settled_return' : 'complete_reversal_confirmed'),
        );
      }
      start = endpoint;
      opened = null;
      closed = null;
    } else {
      closed = endpoint;
      if (cfg.realtimeEnabled && start != null) {
        currentRep = _emit(endpoint, 'phase_in_progress', preview: true);
      }
    }
    final candidates = [
      for (final r in history.items)
        if (r.valid && r.timestampSec >= endpoint.timestampSec) r,
    ];
    HistoryRow best = candidates.first;
    for (final r in candidates.skip(1)) {
      if (opening ? r.q! > best.q! : r.q! < best.q!) best = r;
    }
    extreme = best;
    phase = opening ? effortPhase : returnPhase;
    pending = null;
    return event;
  }

  RepEvent? finish({String status = 'right_censored'}) {
    RepEvent? event;
    if (start != null && extreme != null && history.isNotEmpty) {
      if (phase == returnPhase && closed != null) {
        opened = _endpoint('open', extreme!, false);
        event = _emit(closed!, status);
      } else if (phase == effortPhase &&
          (!cfg.realtimeEnabled ||
              cfg.projection?.countingWristTravelMin != null ||
              (extreme!.q! - start!.q!).abs() >= cfg.reversalQ)) {
        final closedEp = _endpoint('close', extreme!, false);
        event = _emit(closedEp, status);
      }
    }
    _reset(
      resetScale:
          cfg.autoScale &&
          status == 'observation_gap' &&
          (!cfg.realtimeEnabled || openReference == null),
    );
    return event;
  }
}
