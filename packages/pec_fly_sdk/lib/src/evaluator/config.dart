// Typed configuration for the pec-fly evaluator, parsed and validated once from the JSON calibration
// (profile) and rules maps. Mirrors the baseline __init__ validation exactly; unsupported metrics /
// formats / versions are rejected here (never silently defaulted). Raw JSON is confined to this
// boundary; everything downstream reads typed fields.
import '../numeric/scalars.dart';
import 'metric_rule.dart';
import 'scale_estimator.dart';
import 'shoulder_shrug.dart';

/// Thrown for a configuration problem (unsupported/mismatched/invalid). Maps to ArgumentError at the
/// public boundary, matching the baseline which raised ValueError/ArgumentError on these.
class ConfigError extends ArgumentError {
  ConfigError(super.message);
  @override
  String toString() => 'ConfigError: $message';
}

num _num(Object? v, String where) {
  if (v is num && v.isFinite) return v;
  throw ConfigError('expected a finite number at $where, got $v');
}

double _dbl(Object? v, String where) => _num(v, where).toDouble();

bool _isFiniteNum(Object? v) => v is num && v.isFinite;

double _n(Object? v) => (v as num).toDouble();

Object? _freezeConfig(Object? value) {
  if (value is Map) {
    final copy = <String, Object?>{};
    for (final entry in value.entries) {
      if (entry.key is! String) throw ConfigError('Configuration keys must be strings.');
      copy[entry.key as String] = _freezeConfig(entry.value);
    }
    return Map<String, Object?>.unmodifiable(copy);
  }
  if (value is List) return List<Object?>.unmodifiable(value.map(_freezeConfig));
  if (value == null || value is String || value is bool || (value is num && value.isFinite)) {
    return value;
  }
  throw ConfigError('Configuration must contain finite JSON values.');
}

Map<dynamic, dynamic> _object(Object? value, String path) {
  if (value is! Map) throw ConfigError('$path must be an object.');
  return value;
}

/// Camera views an action is validated for: `action.supported_views` when present (every entry a
/// non-empty string, no duplicates), otherwise just the legacy `required_view`.
List<String> _supportedViews(Map<dynamic, dynamic> action) {
  final declared = action['supported_views'];
  if (declared == null) {
    final single = action['required_view'];
    return [if (single is String && single.isNotEmpty) single];
  }
  if (declared is! List ||
      declared.isEmpty ||
      declared.any((v) => v is! String || v.isEmpty || v == 'unknown') ||
      declared.toSet().length != declared.length) {
    throw ConfigError('action.supported_views must be a list of distinct camera view names.');
  }
  return declared.cast<String>();
}

/// One implemented feature operator; axes belong to the action, references to the camera profile.
class ProjectionConfig {
  final List<(int, int, Vec2, double, double)> sides;
  double? countingWristTravelMin;
  ProjectionConfig(
    Map<dynamic, dynamic> action,
    Map<dynamic, dynamic> profile,
    List<String> required,
  ) : sides = [] {
    final feature = _object(action['motion_feature'], 'action.motion_feature');
    final references = _object(profile['motion_reference'], 'profile.motion_reference');
    if (feature.containsKey('counting_wrist_travel_min')) {
      final minimum = _dbl(feature['counting_wrist_travel_min'], 'counting_wrist_travel_min');
      if (minimum <= 0 || minimum > 1) {
        throw ConfigError('counting_wrist_travel_min must be in (0, 1].');
      }
      countingWristTravelMin = minimum;
    }
    if (feature['mode'] != 'bilateral' ||
        feature['normalization'] != 'session_shoulder_width' ||
        feature['phase_labels'] is! List ||
        (feature['phase_labels'] as List).length != 2 ||
        (feature['phase_labels'] as List).any(
          (v) => v is! String || v.isEmpty || const ['SEEK', 'UNKNOWN'].contains(v),
        ) ||
        feature['phase_labels'][0] == feature['phase_labels'][1] ||
        references['view'] != action['required_view']) {
      // references.view stays the view the shared reference was measured in (the default view).
      throw ConfigError('Invalid projection mode, phase labels or camera view.');
    }
    for (final side in const ['left', 'right']) {
      final f = _object(feature[side], 'motion_feature.$side');
      final ref = _object(references[side], 'motion_reference.$side');
      if (f['point'] is! String || f['origin'] is! String) {
        throw ConfigError('Projection point and origin must be keypoint names.');
      }
      final point = required.indexOf(f['point'] as String);
      final origin = required.indexOf(f['origin'] as String);
      final axis = f['axis'];
      if (point < 0 || origin < 0 || point == origin || axis is! List || axis.length != 2) {
        throw ConfigError(
          'Projection points must be distinct primary keypoints and axis must be 2D.',
        );
      }
      final vector = Vec2(_dbl(axis[0], 'axis.x'), _dbl(axis[1], 'axis.up'));
      final start = _dbl(ref['return'], '$side.return');
      final end = _dbl(ref['effort'], '$side.effort');
      if ((vector.norm - 1).abs() > 1e-5 || end <= start) {
        throw ConfigError('Projection requires a unit axis and an increasing fixed reference.');
      }
      sides.add((point, origin, vector, start, end));
    }
  }

  double progress(int side, double signal) =>
      (signal - sides[side].$4) / (sides[side].$5 - sides[side].$4);
}

/// Shared causal cycle settings, independent of feature geometry and form correctness.
class CycleConfig {
  final double minimumExcursion,
      reversal,
      confirmationSec,
      maximumGapSec,
      maximumIntervalSec,
      settledSec,
      nearReturnFraction,
      maximumSettledRange,
      minimumSideExcursion;
  final int minimumStableSamples;
  CycleConfig(Map<dynamic, dynamic> m)
    : minimumExcursion = _dbl(m['minimum_phase_excursion_q'], 'cycle.minimum_phase_excursion_q'),
      reversal = _dbl(m['endpoint_reversal_q'], 'cycle.endpoint_reversal_q'),
      confirmationSec = _dbl(m['reversal_confirm_sec'], 'cycle.reversal_confirm_sec'),
      maximumGapSec = _dbl(m['maximum_observation_gap_sec'], 'cycle.maximum_observation_gap_sec'),
      maximumIntervalSec = _dbl(
        m['maximum_sample_interval_sec'],
        'cycle.maximum_sample_interval_sec',
      ),
      settledSec = _dbl(m['settled_return_sec'], 'cycle.settled_return_sec'),
      nearReturnFraction = _dbl(m['near_return_fraction'], 'cycle.near_return_fraction'),
      maximumSettledRange = _dbl(m['maximum_settled_range_q'], 'cycle.maximum_settled_range_q'),
      minimumSideExcursion = _dbl(m['minimum_side_excursion_q'], 'cycle.minimum_side_excursion_q'),
      minimumStableSamples = _num(
        m['minimum_stable_samples'],
        'cycle.minimum_stable_samples',
      ).toInt() {
    if (m['mode'] != 'bilateral' ||
        !(minimumExcursion > 0 &&
            reversal > 0 &&
            reversal <= minimumExcursion &&
            confirmationSec > 0 &&
            maximumIntervalSec > 0 &&
            maximumGapSec >= maximumIntervalSec &&
            settledSec > 0 &&
            nearReturnFraction > 0 &&
            nearReturnFraction <= 1 &&
            maximumSettledRange > 0 &&
            minimumSideExcursion >= 0 &&
            minimumSideExcursion <= minimumExcursion &&
            minimumStableSamples >= 3 &&
            m['minimum_stable_samples'] == minimumStableSamples)) {
      throw ConfigError('Invalid cycle_counting parameters or unsupported counting mode.');
    }
  }
}

/// Validation of the per-rule blocks (elbow height, shoulder tilt incl. fast trigger, flexion).
/// Mirrors the baseline _initialize checks, evaluated only for enabled rules (the fast-trigger block is
/// validated whenever it is present, as in the baseline).
ShrugConfig? _validateRuleBlocks(
  Map<dynamic, dynamic> rules,
  String repCycle,
  double reversalQ,
  bool usesEffortCycle,
  List<String> phaseLabels,
) {
  final all = rules['rules'] as Map<dynamic, dynamic>;
  final shrug = all['shoulder_shrug'];
  ShrugConfig? shrugConfig;
  if (shrug is Map && shrug['enabled'] == true) {
    shrugConfig = ShrugConfig.fromMap(shrug);
    if (shrugConfig.windows.any((w) => !phaseLabels.contains(w.phase))) {
      throw ConfigError('Unsupported shoulder_shrug phase for this action.');
    }
  }

  final height = (all['elbow_height_open'] as Map<dynamic, dynamic>?) ?? const <dynamic, dynamic>{};
  if ((height['enabled'] as bool?) ?? false) {
    final sides = (height['sides'] as Map<dynamic, dynamic>).values;
    final badSide = sides.any((side) {
      final s = side as Map<dynamic, dynamic>;
      final finite = [
        s['T_high'],
        s['T_low'],
        s['maximum_window_deviation'],
        s['threshold_tolerance'],
      ].every(_isFiniteNum);
      return !(finite &&
          0 <= _n(s['threshold_tolerance']) &&
          _n(s['threshold_tolerance']) < (_n(s['T_low']) - _n(s['T_high'])) / 2 &&
          _n(s['maximum_window_deviation']) >= 0);
    });
    if (!const {'coco', 'swapped', 'unknown'}.contains(height['left_right_mapping']) || badSide) {
      throw ConfigError('Invalid elbow-height thresholds or left/right mapping.');
    }
    final closing = height['closing_r_range'] as List;
    final opening = height['opening_r_range'] as List;
    final phases = (height['phases'] as List).toSet();
    final ok = 0.2 < _n(closing[0]) &&
        _n(closing[0]) < _n(closing[1]) &&
        _n(closing[1]) < 1 &&
        0.2 < _n(opening[0]) &&
        _n(opening[0]) < _n(opening[1]) &&
        _n(opening[1]) < 1 &&
        0.5 < _n(height['minimum_consistent_fraction']) &&
        _n(height['minimum_consistent_fraction']) < 1 &&
        _n(height['minimum_valid_samples']) >= 3 &&
        _n(height['minimum_evaluation_samples']) >= 3 &&
        0 < _n(height['minimum_evaluation_span_sec']) &&
        _n(height['minimum_evaluation_span_sec']) <= _n(height['evaluation_window_sec']) &&
        0 < _n(height['minimum_observed_span_sec']) &&
        _n(height['minimum_observed_span_sec']) <= _n(height['evaluation_window_sec']) &&
        _n(height['minimum_gap_span']) > 0 &&
        phases.length == 2 &&
        // Generic: the two height phases must be this action's own effort/return
        // phase labels (pec-fly => CLOSING/OPENING, chest press => PUSHING/RETURNING),
        // not a pec-fly-specific hard-coded pair.
        phases.containsAll(phaseLabels.toSet());
    if (!ok) throw ConfigError('Invalid elbow-height progress windows or sampling settings.');
  }

  final shoulder = (all['shoulder_tilt'] as Map<dynamic, dynamic>?) ?? const <dynamic, dynamic>{};
  if ((shoulder['enabled'] as bool?) ?? false) {
    final fullRep = shoulder['evaluation_mode'] == 'full_rep';
    if (shoulder.containsKey('evaluation_mode') &&
        !const ['phase_windows', 'full_rep'].contains(shoulder['evaluation_mode'])) {
      throw ConfigError('Invalid shoulder_tilt.evaluation_mode');
    }
    if (usesEffortCycle && !fullRep) {
      throw ConfigError('Chest press shoulder_tilt requires full_rep evaluation.');
    }
    final range = fullRep ? const [0.0, 1.0] : shoulder['closing_progress_range'] as List;
    final ok =
        0 < _n(shoulder['trigger_angle_deg']) &&
        _n(shoulder['trigger_angle_deg']) < _n(shoulder['setup_angle_deg']) &&
        _n(shoulder['setup_angle_deg']) < 90 &&
        shoulder['coordinate_median_frames'] == 5 &&
        (fullRep || (0 < _n(range[0]) && _n(range[0]) < _n(range[1]) && _n(range[1]) < 1)) &&
        0 <= _n(shoulder['recovery_angle_deg']) &&
        _n(shoulder['recovery_angle_deg']) < _n(shoulder['trigger_angle_deg']) &&
        _n(shoulder['trigger_duration_sec']) > 0 &&
        0 < _n(shoulder['maximum_missing_span_sec']) &&
        _n(shoulder['maximum_missing_span_sec']) <= _n(shoulder['maximum_sample_interval_sec']) &&
        0.5 <= _n(shoulder['minimum_consistent_fraction']) &&
        _n(shoulder['minimum_consistent_fraction']) < 1 &&
        0 < _n(shoulder['confidence_min']) &&
        _n(shoulder['confidence_min']) <= 1;
    if (!ok) throw ConfigError('Invalid shoulder phase voting or confidence settings.');
  }
  final fast = shoulder['fast_trigger'] as Map<dynamic, dynamic>?;
  if (fast != null) {
    final ok = _isFiniteNum(fast['angle_deg']) &&
        _n(fast['angle_deg']) > _n(shoulder['trigger_angle_deg']) &&
        _n(fast['angle_deg']) < _n(shoulder['setup_angle_deg']) &&
        _isFiniteNum(fast['duration_sec']) &&
        _n(fast['duration_sec']) >= _n(shoulder['minimum_observed_span_sec']) &&
        _n(fast['duration_sec']) <= _n(shoulder['trigger_duration_sec']) &&
        _isFiniteNum(fast['window_sec']) &&
        _n(fast['window_sec']) >= _n(fast['duration_sec']) &&
        _isFiniteNum(fast['minimum_consistent_fraction']) &&
        _n(fast['minimum_consistent_fraction']) >= _n(shoulder['minimum_consistent_fraction']) &&
        _n(fast['minimum_consistent_fraction']) <= 1;
    if (!ok) throw ConfigError('Invalid fast shoulder trigger settings.');
  }

  final flexion =
      (all['elbow_flexion_compensation'] as Map<dynamic, dynamic>?) ?? const <dynamic, dynamic>{};
  if ((flexion['enabled'] as bool?) ?? false) {
    final range = flexion['progress_range'] as List;
    final ok =
        !usesEffortCycle &&
        repCycle == 'open_close_open' &&
        _n(flexion['baseline_repetitions']) >= 1 &&
        0 <= _n(range[0]) &&
        _n(range[0]) < _n(range[1]) &&
        _n(range[1]) <= 1 &&
        0 < _n(flexion['progress_bin_step']) &&
        _n(flexion['progress_bin_step']) <= _n(range[1]) - _n(range[0]) &&
        0 <= _n(flexion['other_side_tolerance_deg']) &&
        _n(flexion['other_side_tolerance_deg']) < _n(flexion['flexion_change_deg']) &&
        _n(flexion['side_angle_difference_deg']) > 0 &&
        0 < _n(flexion['minimum_observed_span_sec']) &&
        _n(flexion['minimum_observed_span_sec']) <= _n(flexion['window_sec']) &&
        0.5 < _n(flexion['minimum_consistent_fraction']) &&
        _n(flexion['minimum_consistent_fraction']) < 1;
    if (!ok) throw ConfigError('Invalid elbow-compensation phase or threshold configuration.');
  }
  return shrugConfig;
}

Object? _dig(Map<dynamic, dynamic> cfg, List<String> path) {
  Object? cur = cfg;
  for (final k in path) {
    if (cur is Map && cur.containsKey(k)) {
      cur = cur[k];
    } else {
      return null;
    }
  }
  return cur;
}

/// Parsed, validated pec-fly configuration snapshot. Immutable for the life of a session.
class PecFlyConfig {
  static const sdkVersion = '0.1.0';

  /// Freeze and validate the complete public configuration before any frames are processed.
  static PecFlyConfig fromSession(Map<String, dynamic> config, {String view = 'unknown'}) {
    final snapshot = _object(_freezeConfig(config), 'config');
    final action = _object(snapshot['action'], 'action');
    final profile = _object(snapshot['profile'], 'profile');
    final rules = _object(snapshot['rules'], 'rules');
    if (action['schema_version'] != '1.0' ||
        profile['schema_version'] != '1.0' ||
        (rules.containsKey('schema_version') && rules['schema_version'] != '1.0')) {
      throw ConfigError('Unsupported configuration schema_version.');
    }
    final projected = action['feature_extractor'] == 'bilateral_projection_v1';
    final usesEffortCycle = projected || action['action_id'] == 'seated_chest_press';
    if ((projected &&
            (action['action_id'] is! String ||
                !RegExp(r'^[a-z0-9_]+$').hasMatch(action['action_id'] as String) ||
                action['action_id'] == 'pec_fly_handle')) ||
        (!usesEffortCycle && action['action_id'] != 'pec_fly_handle') ||
        profile['exercise'] != action['action_id'] ||
        rules['exercise'] != action['action_id']) {
      throw ConfigError('Unsupported or mismatched action, profile and rules.');
    }
    if (projected
        ? (action['rep_segmenter'] != 'causal_reversal_v1' ||
              action['rep_cycle'] != 'return_effort_return' ||
              rules['rep_cycle'] != 'return_effort_return')
        : (action['feature_extractor'] !=
                  (usesEffortCycle ? 'seated_chest_press_front_v1' : 'pec_fly_front_v1') ||
              action['rep_segmenter'] !=
                  (usesEffortCycle
                      ? 'chest_press_causal_reversal_v1'
                      : 'pec_fly_causal_reversal_v1') ||
              (usesEffortCycle &&
                  (action['rep_cycle'] != 'retract_push_retract' ||
                      rules['rep_cycle'] != 'retract_push_retract')))) {
      throw ConfigError('Unsupported feature_extractor, rep_segmenter or repetition cycle.');
    }
    if (projected) {
      // An action may declare several camera views sharing one set of thresholds
      // (action.supported_views). Without it the legacy single required_view applies.
      final supported = _supportedViews(action);
      if ((view != 'unknown' && !supported.contains(view)) ||
          rules['observation_view'] != action['required_view'] ||
          !supported.contains(action['required_view'])) {
        throw ConfigError('Projection requires one of the configured camera views.');
      }
    }
    if (action.containsKey('sdkCompatibility') && action['sdkCompatibility'] != sdkVersion) {
      throw ConfigError('sdkCompatibility must equal $sdkVersion when supplied.');
    }
    final entries = _object(rules['rules'], 'rules.rules');
    for (final name
        in (usesEffortCycle
            ? const ['return_range']
            : const ['open_range', 'close_range'])) {
      _object(entries[name], 'rules.rules.$name');
    }
    const metrics = {
      'bilateral_sync': 'bilateral_push_phase_lag_sec',
      'open_range': 'shoulder_elbow_open_angle_deg',
      'close_range': 'normalized_gap_close',
      'tempo': 'opening_motion_sec',
      'shoulder_tilt': 'signed_shoulder_to_torso_tilt_2d_deg',
      'shoulder_shrug': ShrugConfig.metric,
      'elbow_height_open':
          'signed_elbow_offset_normal_to_shoulder_line_divided_by_fixed_same_side_upper_arm_reference',
      'elbow_flexion_compensation': 'phase_aligned_personal_2d_elbow_angle_change',
    };
    for (final entry in entries.entries) {
      final name = entry.key;
      final rule = _object(entry.value, 'rules.rules.$name');
      if (name == 'push_extension') {
        if (rule['enabled'] != false) {
          throw ConfigError('push_extension has been removed; use push_short instead.');
        }
        // Retired disabled placeholders are not parsed or executed.
        continue;
      }
      if (MetricRule.isMetricRule(rule)) {
        if (metrics.containsKey(name) || name == 'return_range') {
          throw ConfigError('metric_threshold "$name" uses a reserved legacy rule ID.');
        }
        // Generic metric_threshold rules are validated by their own parser (library metric,
        // dimensionless thresholds, no unknown fields) regardless of the legacy rule whitelists.
        try {
          final parsed = MetricRule.parse(name as String, rule);
          // Torso-scaled metrics need the projected pipeline's torso-length estimator; shoulder-width
          // and scale-free metrics (e.g. wrist_gap, arm_straightness) also work on a legacy action
          // such as pec-fly, which locks a shoulder-width scale and has valid phase labels.
          if (!projected && parsed.spec.scale == 'torso') {
            throw ConfigError(
              'metric_threshold "$name" uses a torso-scaled metric that requires a projected action.',
            );
          }
          final declared = _supportedViews(action);
          final bad = parsed.supportedViews.where((v) => !declared.contains(v)).toList();
          if (parsed.supportedViews.isNotEmpty && bad.isNotEmpty) {
            throw ConfigError('metric_threshold "$name" lists views $bad outside action.supported_views.');
          }
        } on MetricRuleError catch (e) {
          throw ConfigError(e.message.toString());
        }
        continue;
      }
      if (rule['enabled'] is! bool) throw ConfigError('$name.enabled must be a boolean.');
      if (rule['enabled'] == false) continue;
      if ((usesEffortCycle &&
              !const [
                'bilateral_sync',
                'shoulder_tilt',
                'shoulder_shrug',
                'tempo',
                // elbow_height_open now works on any effort-return action via
                // the generic effortPhase/returnPhase mapping (not just pec-fly).
                'elbow_height_open',
              ].contains(name)) ||
          (!usesEffortCycle && name == 'bilateral_sync')) {
        throw ConfigError('Unsupported enabled rule for this action: $name');
      }
      if (!metrics.containsKey(name)) throw ConfigError('Unsupported enabled rule: $name');
      final returnPhaseSpan = name == 'tempo' && rule['decision_mode'] == 'return_phase_span';
      final expectedMetric = returnPhaseSpan ? 'return_phase_span_sec' : metrics[name];
      if (rule['metric'] != expectedMetric) {
        throw ConfigError('Unsupported $name metric: ${rule['metric']}');
      }
      if (name == 'bilateral_sync') {
        if (rule['operator'] != '<=') throw ConfigError('bilateral_sync.operator must be <=');
        final timing = _object(rule['phase_estimation'], 'bilateral_sync.phase_estimation');
        if (!(_dbl(rule['threshold_sec'], 'bilateral_sync.threshold_sec') >= 0 &&
            rule['evaluation_mode'] == 'full_push' &&
            _dbl(rule['minimum_projected_span_B0'], 'minimum_projected_span_B0') > 0 &&
            0 <= _dbl(timing['pause_speed_max_B0_per_sec'], 'pause_speed') &&
            _dbl(timing['pause_speed_max_B0_per_sec'], 'pause_speed') <
                _dbl(timing['motion_speed_min_B0_per_sec'], 'motion_speed') &&
            _dbl(timing['minimum_motion_run_sec'], 'minimum_motion_run_sec') > 0 &&
            _dbl(timing['maximum_opposite_motion_sec'], 'maximum_opposite_motion_sec') >= 0 &&
            _dbl(timing['boundary_uncertainty_sec'], 'boundary_uncertainty_sec') >= 0 &&
            _dbl(timing['maximum_sample_interval_sec'], 'maximum_sample_interval_sec') > 0 &&
            _dbl(rule['minimum_valid_samples'], 'bilateral_sync.minimum_valid_samples') >= 3 &&
            _dbl(rule['minimum_window_coverage'], 'bilateral_sync.minimum_window_coverage') > 0 &&
            _dbl(rule['minimum_window_coverage'], 'bilateral_sync.minimum_window_coverage') <= 1 &&
            _dbl(rule['minimum_observed_span_sec'], 'bilateral_sync.minimum_observed_span_sec') >
                0)) {
          throw ConfigError('Invalid bilateral_sync thresholds or sampling settings.');
        }
      } else if (name == 'open_range' || name == 'close_range') {
        final expected = name == 'open_range' ? '>=' : '<=';
        if (rule['operator'] != expected) throw ConfigError('$name.operator must be $expected.');
      } else if (name == 'shoulder_shrug') {
        if (rule['operator'] != '>=') throw ConfigError('shoulder_shrug.operator must be >=.');
      } else if (name == 'tempo') {
        if (returnPhaseSpan) {
          if (!projected ||
              !usesEffortCycle ||
              rule['operator'] != '>' ||
              rule['equal_is_pass'] != false ||
              rule['exclude_pauses'] != false ||
              rule.containsKey('reference_metric') ||
              rule.containsKey('allowed_opening_shortfall_sec') ||
              _dbl(rule['threshold_sec'], 'tempo.threshold_sec') <= 0) {
            throw ConfigError('Return phase tempo requires a positive absolute time limit.');
          }
        } else if (rule['reference_metric'] != 'closing_motion_sec' ||
            rule['equal_is_pass'] is! bool ||
            rule['operator'] != (rule['equal_is_pass'] == true ? '>=' : '>') ||
            rule['exclude_pauses'] != true ||
            !const {
              'measured_motion',
              'uncertainty_bounds',
            }.contains(rule['decision_mode'] ?? 'uncertainty_bounds')) {
          throw ConfigError('Unsupported or inconsistent tempo definition.');
        }
      } else if (rule.containsKey('operator')) {
        throw ConfigError('$name does not support a configurable operator.');
      }
    }
    return parse(profile, rules, view: view, action: action);
  }

  final Map<dynamic, dynamic> calibration; // profile JSON (echoed passthrough fields)
  final Map<dynamic, dynamic> rules; // rules JSON

  final bool usesEffortCycle;
  final ProjectionConfig? projection;
  final CycleConfig? cycle;
  final List<String> phaseLabels;
  final List<String> rangeNames;
  final String returnRule;
  final String? pressRule; // No traditional effort-range rule for chest press.
  final bool autoScale;
  final String repCycle;
  final String observationView;
  final Map<String, bool> rangeReady;
  final bool amplitudeReady;
  final bool tempoFeedbackEnabled;
  final bool feedbackEnabled;
  final String mode;
  final bool needsOpenReference;

  // Geometry / calibration scalars.
  final Vec2 referenceAxis;
  final double referenceWidth;
  final double openRef;
  final double span;
  final List<String> names; // keypoint names
  final List<String> required; // primary required names
  final List<int> indices; // required → index into keypoints
  final double radius; // endpoint_radius_sec
  final int medianWindowFrames;
  final double emaTauSec;

  final ScaleConfig scaleConfig;
  final ShrugConfig? shrugConfig;

  // Settings (segmentation).
  final double reversalQ;
  final double reversalConfirmSec;
  final double maxGapSec;
  final double uncertaintyQ;

  // Opening-reference automatic-capture config.
  final Map<dynamic, dynamic> autoReferenceConfig;
  final bool autoReferenceEnabled;
  final int armRawMedianFrames;
  final double imageBorderFraction;

  // Realtime feedback.
  final Map<dynamic, dynamic> realtime;
  final bool realtimeEnabled;

  // 有效重复计次开关（rules.rep_counting，可选块，旧配置不传时使用默认值）。
  /// 一次重复期间主关键点平均置信度低于该阈值则不计为有效重复；0 表示关闭该闸门。
  final double confidenceMin;

  /// 开启后，本次重复若含 high 级（安全相关 / 严重代偿）错误则不计次。
  final bool severeErrorNoCount;

  PecFlyConfig._({
    required this.calibration,
    required this.rules,
    required this.usesEffortCycle,
    required this.projection,
    required this.cycle,
    required this.phaseLabels,
    required this.rangeNames,
    required this.returnRule,
    required this.pressRule,
    required this.autoScale,
    required this.repCycle,
    required this.observationView,
    required this.rangeReady,
    required this.amplitudeReady,
    required this.tempoFeedbackEnabled,
    required this.feedbackEnabled,
    required this.mode,
    required this.needsOpenReference,
    required this.referenceAxis,
    required this.referenceWidth,
    required this.openRef,
    required this.span,
    required this.names,
    required this.required,
    required this.indices,
    required this.radius,
    required this.medianWindowFrames,
    required this.emaTauSec,
    required this.scaleConfig,
    required this.shrugConfig,
    required this.reversalQ,
    required this.reversalConfirmSec,
    required this.maxGapSec,
    required this.uncertaintyQ,
    required this.autoReferenceConfig,
    required this.autoReferenceEnabled,
    required this.armRawMedianFrames,
    required this.imageBorderFraction,
    required this.realtime,
    required this.realtimeEnabled,
    required this.confidenceMin,
    required this.severeErrorNoCount,
  });

  /// The normalization mode string the baseline echoes in normalization_state (e.g.
  /// 'session_shoulder_width'); comes from the rules `normalization.mode`, default 'fixed_reference'.
  String get normalizationMode {
    final n = rules['normalization'];
    if (n is Map && n['mode'] is String) return n['mode'] as String;
    return 'fixed_reference';
  }

  Map<dynamic, dynamic> get rulesMap => rules['rules'] as Map<dynamic, dynamic>;
  Map<dynamic, dynamic> ruleFor(String name) =>
      (rulesMap[name] as Map<dynamic, dynamic>?) ?? const <dynamic, dynamic>{};

  bool ruleEnabled(String name) {
    final r = rulesMap[name];
    if (r is! Map) return false;
    return (r['enabled'] as bool?) ?? true;
  }

  /// Enabled generic `metric_threshold` rules, parsed once. Empty for legacy-only configs.
  late final List<MetricRule> metricRules = [
    for (final e in rulesMap.entries)
      if (MetricRule.isMetricRule(e.value) && (e.value as Map)['enabled'] == true)
        MetricRule.parse(e.key as String, e.value as Map<dynamic, dynamic>),
  ];

  /// Parse + validate. Throws [ConfigError] on any unsupported/invalid setting.
  static PecFlyConfig parse(
    Map<dynamic, dynamic> calibration,
    Map<dynamic, dynamic> rules, {
    String view = 'unknown',
    Map<dynamic, dynamic>? action,
  }) {
    final projected = action?['feature_extractor'] == 'bilateral_projection_v1';
    final exercise = rules['exercise'];
    if ((!projected && !const {'pec_fly_handle', 'seated_chest_press'}.contains(exercise)) ||
        calibration['exercise'] != exercise) {
      throw ConfigError('Unsupported or mismatched exercise calibration and rules.');
    }
    final usesEffortCycle = projected || exercise == 'seated_chest_press';
    final rangeNames = usesEffortCycle
        ? const ['return_range']
        : const ['open_range', 'close_range'];
    final returnRule = rangeNames[0];
    final pressRule = usesEffortCycle ? null : 'close_range';

    final scaleCfg = (rules['normalization'] as Map?) ?? const {'mode': 'fixed_reference'};
    final autoScale = scaleCfg['mode'] == 'session_shoulder_width';

    var repCycle = (rules['rep_cycle'] as String?) ?? 'close_open_close';
    if (usesEffortCycle) repCycle = 'open_close_open';
    if (!const {'close_open_close', 'open_close_open'}.contains(repCycle)) {
      throw ConfigError('Unsupported repetition cycle.');
    }

    final observationView = (rules['observation_view'] as String?) ?? 'front';
    final amplitudeValidation = (rules['amplitude_validation'] as Map?) ?? const {};

    final rangeReady = <String, bool>{};
    for (final name in rangeNames) {
      final r = (rules['rules'] as Map)[name] as Map;
      final ready = !autoScale ||
          ((r['scoring_enabled'] as bool?) ??
              (r['validation_ready'] as bool?) ??
              (amplitudeValidation['ready'] as bool? ?? false));
      rangeReady[name] = ready;
    }
    final amplitudeReady = rangeNames.any((name) {
      final r = (rules['rules'] as Map)[name] as Map;
      final enabled = (r['enabled'] as bool?) ?? true;
      return enabled && rangeReady[name]!;
    });

    final tempo = ((rules['rules'] as Map)['tempo'] as Map?) ?? const {};
    if ((tempo['enabled'] as bool?) ?? false) {
      final timing = tempo['phase_estimation'] as Map;
      final pauseMax = _dbl(timing['pause_speed_max_B0_per_sec'], 'tempo.pause_speed_max');
      final motionMin = _dbl(timing['motion_speed_min_B0_per_sec'], 'tempo.motion_speed_min');
      final shortfall = (tempo['allowed_opening_shortfall_sec'] as num?)?.toDouble() ?? 0.0;
      if (!(0 <= pauseMax && pauseMax < motionMin) ||
          _dbl(timing['minimum_motion_run_sec'], 'tempo.min_run') <= 0 ||
          _dbl(timing['maximum_opposite_motion_sec'], 'tempo.max_opp') < 0 ||
          _dbl(timing['maximum_sample_interval_sec'], 'tempo.max_interval') <= 0 ||
          _dbl(timing['boundary_uncertainty_sec'], 'tempo.boundary') < 0 ||
          !shortfall.isFinite ||
          shortfall < 0) {
        throw ConfigError('Invalid tempo observation/phase settings.');
      }
    }
    final tempoFeedbackEnabled =
        ((tempo['enabled'] as bool?) ?? false) && ((tempo['feedback_enabled'] as bool?) ?? false);

    final feedbackEnabled = (rules['production_error_feedback_enabled'] as bool? ?? false) &&
        (amplitudeReady ||
            tempoFeedbackEnabled ||
            (rules['rules'] as Map).values.any((r) {
              final m = r as Map;
              return ((m['enabled'] as bool?) ?? true) && ((m['feedback_enabled'] as bool?) ?? false);
            }));

    final mode = !amplitudeReady
        ? (feedbackEnabled ? 'adaptive_feedback' : 'adaptive_observation')
        : (feedbackEnabled ? 'feedback' : 'shadow');

    if (_dig(calibration, ['filter', 'type']) != 'trailing_median_then_causal_ema') {
      throw ConfigError('Unsupported calibration filter.');
    }

    final opening = (rules['rules'] as Map)[returnRule] as Map;
    final needsOpenReference =
        (usesEffortCycle &&
            (!projected ||
                ((rules['rules'] as Map)['shoulder_shrug'] as Map?)?['enabled'] == true)) ||
        const {
          'initial_arm_pose_rmse',
          'initial_pose_shortfall',
          'opening_shortfall_ratio',
          'shoulder_elbow_open_angle_deg',
        }.contains(opening['metric']);

    if (!usesEffortCycle &&
        ((opening['enabled'] as bool?) ?? true) &&
        opening['metric'] != 'shoulder_elbow_open_angle_deg') {
      // The legacy opening_shortfall_ratio metric is not supported by the typed evaluator; reject
      // explicitly rather than falling through to a generic path with a missing measurement.
      throw ConfigError('Unsupported open_range metric: ${opening['metric']}');
    }
    if (!usesEffortCycle && opening['enabled'] == true) {
      final t = opening['threshold'];
      final ok =
          t is num &&
          t.isFinite &&
          t > 0 &&
          t <= 180 &&
          opening['upper_deg'] == 180 &&
          opening['window_half_width_sec'] == 0.10 &&
          (opening['minimum_valid_samples'] as num) >= 3 &&
          (opening['minimum_segment_length_px'] as num) > 0 &&
          (opening['confidence_min'] as num) >= 0 &&
          (opening['confidence_min'] as num) <= 1 &&
          (opening['minimum_window_coverage'] as num) > 0 &&
          (opening['minimum_window_coverage'] as num) <= 1 &&
          (opening['minimum_observed_span_sec'] as num) > 0 &&
          (opening['maximum_sample_interval_sec'] as num) > 0;
      if (!ok) throw ConfigError('Invalid endpoint angle settings.');
    }

    final geometry = calibration['geometry'] as Map;
    final axisList = (geometry['horizontal_axis'] as List)
        .map((e) => (e as num).toDouble())
        .toList();
    final referenceAxis = Vec2(axisList[0], axisList[1]);
    final referenceWidth = _dbl(
      geometry['shoulder_width_ref_px'],
      'geometry.shoulder_width_ref_px',
    );
    final endpoints = calibration['endpoints'] as Map;
    final openRef = projected
        ? 0.0
        : _dbl(endpoints['distance_open_ref'], 'endpoints.distance_open_ref');
    final closeRef = projected
        ? 1.0
        : _dbl(endpoints['distance_close_ref'], 'endpoints.distance_close_ref');
    final span = projected
        ? 1.0
        : usesEffortCycle
        ? closeRef - openRef
        : openRef - closeRef;

    {
      final axisNorm = referenceAxis.norm;
      if (referenceWidth <= 0 || span <= 0 || (axisNorm - 1).abs() > 1e-8 + 1e-5) {
        throw ConfigError(
          'Calibration requires positive shoulder width/span and a unit horizontal axis.',
        );
      }
    }

    final names = (_dig(calibration, ['source_metadata', 'keypoint_names']) as List)
        .map((e) => e as String)
        .toList();
    final required =
        (_dig(calibration, ['quality', 'primary_required']) as List).map((e) => e as String).toList();
    final indices = [for (final n in required) names.indexOf(n)];
    final requiredSet = required.toSet();
    if (requiredSet.length != required.length ||
        indices.any((i) => i < 0) ||
        !requiredSet.containsAll(const [
          'left_shoulder',
          'right_shoulder',
          'left_wrist',
          'right_wrist',
        ])) {
      throw ConfigError(
        'Primary keypoints must include both shoulders and wrists without duplicates.',
      );
    }
    final radius = _dbl(endpoints['endpoint_radius_sec'], 'endpoints.endpoint_radius_sec');
    final medianWindowFrames = (_dig(calibration, ['filter', 'median_window_frames']) as num).toInt();
    final emaTauSec = _dbl(_dig(calibration, ['filter', 'ema_tau_sec']), 'filter.ema_tau_sec');

    final scaleConfig = ScaleConfig(
      minShoulderWidthPx: _dbl(scaleCfg['min_shoulder_width_px'] ?? 40.0, 'min_shoulder_width_px'),
      windowSec: _dbl(scaleCfg['window_sec'] ?? 1.0, 'window_sec'),
      minimumSpanSec: _dbl(scaleCfg['minimum_span_sec'] ?? 0.6, 'minimum_span_sec'),
      minimumSamples: (scaleCfg['minimum_samples'] as num? ?? 12).toInt(),
      maxRelativeMadSigma: _dbl(
        scaleCfg['max_relative_mad_sigma'] ?? 0.04,
        'max_relative_mad_sigma',
      ),
      maxRelativeP95P05: _dbl(scaleCfg['max_relative_p95_p05'] ?? 0.15, 'max_relative_p95_p05'),
      maxLockedScaleRatioChange: _dbl(
        scaleCfg['max_locked_scale_ratio_change'] ?? 0.25,
        'max_locked_scale_ratio_change',
      ),
      maxLockedAxisDeltaDeg: _dbl(
        scaleCfg['max_locked_axis_delta_deg'] ?? 20.0,
        'max_locked_axis_delta_deg',
      ),
    );

    if (usesEffortCycle && !projected) {
      for (final side in const ['left', 'right']) {
        final stroke = _object(_object(calibration['side_progress'], 'side_progress')[side], side);
        final retracted = _dbl(stroke['distance_retracted_ref'], '$side.distance_retracted_ref');
        final extended = _dbl(stroke['distance_extended_ref'], '$side.distance_extended_ref');
        if (!(0 <= retracted && extended > retracted)) {
          throw ConfigError('Chest press requires a positive fixed projected stroke per side.');
        }
      }
      if (_dbl(_dig(calibration, ['segmentation', 'minimum_reversal_B0']), 'minimum_reversal_B0') <=
          0) {
        throw ConfigError('Invalid chest press reversal threshold.');
      }
    }
    final diagnostics = (calibration['threshold_diagnostics'] as Map?) ?? const {};
    final uncertaintyQ = (diagnostics['extra_q_margin'] as num?)?.toDouble() ?? 0.0;
    var reversalQ = 0.25;
    if (usesEffortCycle && !projected) {
      reversalQ = _dbl(
        _dig(calibration, ['segmentation', 'minimum_reversal_B0']),
        'seg.minimum_reversal_B0',
      );
    }

    final projection = projected ? ProjectionConfig(action!, calibration, required) : null;
    final cycle = rules.containsKey('cycle_counting')
        ? CycleConfig(_object(rules['cycle_counting'], 'cycle_counting'))
        : null;
    if (projected && (cycle == null || !autoScale || cycle.minimumSideExcursion <= 0)) {
      throw ConfigError(
        'Projection requires cycle_counting and session shoulder-width normalization.',
      );
    }
    if (cycle != null) {
      if (cycle.settledSec < 2 * radius || repCycle != 'open_close_open') {
        throw ConfigError(
          'Unified cycles require return-effort-return and an observable endpoint window.',
        );
      }
      reversalQ = cycle.minimumExcursion;
    }
    final openingReference = (rules['opening_reference'] as Map?) ?? const {};
    final autoReferenceConfig = (openingReference['automatic'] as Map?) ?? const {};
    final autoReferenceEnabled = (autoReferenceConfig['enabled'] as bool?) ?? false;
    final armRawMedianFrames = (openingReference['raw_median_frames'] as num? ?? 3).toInt();
    final imageBorderFraction = (openingReference['image_border_fraction'] as num? ?? 0.01).toDouble();

    final realtime = (rules['realtime_feedback'] as Map?) ?? const {};
    final realtimeEnabled = (realtime['enabled'] as bool?) ?? false;
    if (projected && !realtimeEnabled) {
      throw ConfigError('Projection requires realtime cycle confirmation.');
    }
    if (realtimeEnabled && cycle == null) {
      final ok =
          repCycle == 'open_close_open' &&
          0 < _dbl(realtime['endpoint_reversal_q'], 'realtime.endpoint_reversal_q') &&
          _dbl(realtime['endpoint_reversal_q'], 'realtime.endpoint_reversal_q') <= reversalQ &&
          _dbl(realtime['settled_return_sec'], 'realtime.settled_return_sec') >= 2 * radius &&
          0 < _dbl(realtime['near_return_fraction'], 'realtime.near_return_fraction') &&
          _dbl(realtime['near_return_fraction'], 'realtime.near_return_fraction') <= 1;
      if (!ok) throw ConfigError('Invalid realtime endpoint confirmation settings.');
    }

    // 有效重复计次开关：rules.rep_counting 为可选块，缺省时 confidence_min=0.6、
    // severe_error_no_count=false，旧配置无需改动即可保持原有计次行为。
    final repCounting = (rules['rep_counting'] as Map?) ?? const {};
    final rawConfidenceMin = repCounting['confidence_min'];
    if (rawConfidenceMin != null &&
        (rawConfidenceMin is! num ||
            !rawConfidenceMin.isFinite ||
            rawConfidenceMin < 0 ||
            rawConfidenceMin > 1)) {
      throw ConfigError('rep_counting.confidence_min must be a finite number within [0,1].');
    }
    final confidenceMin = (rawConfidenceMin as num?)?.toDouble() ?? 0.6;
    final rawSevereNoCount = repCounting['severe_error_no_count'];
    if (rawSevereNoCount != null && rawSevereNoCount is! bool) {
      throw ConfigError('rep_counting.severe_error_no_count must be a boolean.');
    }
    final severeErrorNoCount = (rawSevereNoCount as bool?) ?? false;

    final phaseLabels = projected
        ? (action!['motion_feature']['phase_labels'] as List).cast<String>()
        : (usesEffortCycle ? const ['PUSHING', 'RETURNING'] : const ['CLOSING', 'OPENING']);
    final shrugConfig = _validateRuleBlocks(
      rules,
      repCycle,
      reversalQ,
      usesEffortCycle,
      phaseLabels,
    );

    return PecFlyConfig._(
      calibration: calibration,
      rules: rules,
      usesEffortCycle: usesEffortCycle,
      projection: projection,
      cycle: cycle,
      phaseLabels: phaseLabels,
      rangeNames: rangeNames,
      returnRule: returnRule,
      pressRule: pressRule,
      autoScale: autoScale,
      repCycle: repCycle,
      observationView: observationView,
      rangeReady: rangeReady,
      amplitudeReady: amplitudeReady,
      tempoFeedbackEnabled: tempoFeedbackEnabled,
      feedbackEnabled: feedbackEnabled,
      mode: mode,
      needsOpenReference: needsOpenReference,
      referenceAxis: referenceAxis,
      referenceWidth: referenceWidth,
      openRef: openRef,
      span: span,
      names: names,
      required: required,
      indices: indices,
      radius: radius,
      medianWindowFrames: medianWindowFrames,
      emaTauSec: emaTauSec,
      scaleConfig: scaleConfig,
      shrugConfig: shrugConfig,
      reversalQ: reversalQ,
      reversalConfirmSec: cycle?.confirmationSec ?? 0.08,
      maxGapSec: cycle?.maximumGapSec ?? 0.25,
      uncertaintyQ: uncertaintyQ,
      autoReferenceConfig: autoReferenceConfig,
      autoReferenceEnabled: autoReferenceEnabled,
      armRawMedianFrames: armRawMedianFrames,
      imageBorderFraction: imageBorderFraction,
      realtime: realtime,
      realtimeEnabled: realtimeEnabled,
      confidenceMin: confidenceMin,
      severeErrorNoCount: severeErrorNoCount,
    );
  }
}
