import 'dart:math' as math;

import '../numeric/scalars.dart';
import 'geometry.dart';

/// A window uses phase-local displacement progress (0=start, 1=end), not elapsed time.
class ShrugWindow {
  final String phase;
  final double min;
  final double max;
  const ShrugWindow(this.phase, this.min, this.max);
}

class ShrugConfig {
  static const metric = 'fixed_axis_shoulder_hip_elevation_px_v1';
  final String mode;
  final List<ShrugWindow> windows;
  final List<double> trigger;
  final List<double> recovery;
  final double duration;
  final double recoveryDuration;
  final double maxInterval;
  final int minSamples;
  final double minCoverage;
  final double confidence;
  final double referenceDuration;
  final double referenceMaxRange;
  final double filterDuration;
  final double maxTorsoAngle;
  final double minimumGapSpan;
  final List<String> supportedViews;

  ShrugConfig._(
    this.supportedViews,
    this.mode,
    this.windows,
    this.trigger,
    this.recovery,
    this.duration,
    this.recoveryDuration,
    this.maxInterval,
    this.minSamples,
    this.minCoverage,
    this.confidence,
    this.referenceDuration,
    this.referenceMaxRange,
    this.filterDuration,
    this.maxTorsoAngle,
    this.minimumGapSpan,
  );

  factory ShrugConfig.fromMap(Map<dynamic, dynamic> m) {
    Never bad(String key) => throw ArgumentError('Invalid shoulder_shrug.$key');
    double number(Map<dynamic, dynamic> map, String key) {
      final v = map[key];
      if (v is! num || !v.isFinite) bad(key);
      return v.toDouble();
    }

    final mode = m['evaluation_mode'];
    if (m['metric'] != metric ||
        m['unit'] != 'px' ||
        m['operator'] != '>=' ||
        m['reference_mode'] != 'stable_relaxed_setup' ||
        !const ['phase_windows', 'full_rep'].contains(mode)) {
      bad('metric_or_mode');
    }
    if (m['feedback_enabled'] is! bool) bad('feedback_enabled');
    final views = m['supported_views'];
    if (views is! List ||
        views.isEmpty ||
        views.any((v) => v is! String || v.isEmpty) ||
        views.toSet().length != views.length) {
      bad('supported_views');
    }
    final windows = <ShrugWindow>[];
    if (m['windows'] is! List) bad('windows');
    for (final w in m['windows'] as List) {
      if (w is! Map ||
          w['phase'] is! String ||
          (w['phase'] as String).isEmpty) {
        bad('windows');
      }
      final lo = number(w, 'min_progress');
      final hi = number(w, 'max_progress');
      if (!(0 <= lo && lo < hi && hi <= 1)) bad('windows');
      if (windows.any(
        (p) => p.phase == w['phase'] && lo <= p.max && hi >= p.min,
      )) {
        bad('overlapping_windows');
      }
      windows.add(ShrugWindow(w['phase'] as String, lo, hi));
    }
    if ((mode == 'phase_windows' && windows.isEmpty) ||
        (mode == 'full_rep' && windows.isNotEmpty)) {
      bad('windows');
    }
    final triggers = <double>[];
    final recoveries = <double>[];
    if (m['sides'] is! Map) bad('sides');
    for (final side in ['left', 'right']) {
      final s = (m['sides'] as Map)[side];
      if (s is! Map) bad('sides.$side');
      final tr = number(s, 'trigger_px');
      final rc = number(s, 'recovery_px');
      if (!(0 <= rc && rc < tr)) bad('sides.$side');
      triggers.add(tr);
      recoveries.add(rc);
    }
    final duration = number(m, 'trigger_duration_sec');
    final recoveryDuration = number(m, 'recovery_duration_sec');
    final interval = number(m, 'maximum_sample_interval_sec');
    final samples = number(m, 'minimum_valid_samples');
    final coverage = number(m, 'minimum_window_coverage');
    final confidence = number(m, 'confidence_min');
    final ref = number(m, 'reference_duration_sec');
    final range = number(m, 'reference_max_range_px');
    final filter = number(m, 'filter_window_sec');
    final angle = number(m, 'maximum_torso_change_deg');
    final span = number(m, 'minimum_gap_span_B0');
    if (!(duration > 0 &&
        recoveryDuration > 0 &&
        interval > 0 &&
        interval <= duration &&
        samples >= 3 &&
        samples == samples.roundToDouble() &&
        coverage > 0 &&
        coverage <= 1 &&
        confidence > 0 &&
        confidence <= 1 &&
        ref >= duration &&
        range > 0 &&
        filter >= 0 &&
        filter < duration &&
        angle > 0 &&
        angle < 90 &&
        span > 0)) {
      bad('timing_or_quality');
    }
    return ShrugConfig._(
      List<String>.unmodifiable(views.cast<String>()),
      mode as String,
      List.unmodifiable(windows),
      List.unmodifiable(triggers),
      List.unmodifiable(recoveries),
      duration,
      recoveryDuration,
      interval,
      samples.toInt(),
      coverage,
      confidence,
      ref,
      range,
      filter,
      angle,
      span,
    );
  }
}

/// Already observed geometry. Null elevations mean unavailable, never zero.
class ShrugObservation {
  final double time;
  final double? left;
  final double? right;
  final double? leftEarReduction;
  final double? rightEarReduction;
  final String reason;
  final double? referenceTime;
  const ShrugObservation(
    this.time,
    this.left,
    this.right,
    this.reason, {
    this.leftEarReduction,
    this.rightEarReduction,
    this.referenceTime,
  });
  bool get valid => left != null && right != null;
  Map<String, Object?> toMap() => {
    'left_elevation_px': left,
    'right_elevation_px': right,
    'mean_elevation_px': valid ? (left! + right!) / 2 : null,
    'left_ear_gap_reduction_px': leftEarReduction,
    'right_ear_gap_reduction_px': rightEarReduction,
    'observed': valid,
    'reason': reason,
    'reference_time_sec': referenceTime,
  };
}

class ShrugFrame {
  final ShrugObservation observation;
  final String phase;
  final double? progress;
  const ShrugFrame(this.observation, this.phase, this.progress);
}

class _Geometry {
  final double time;
  final List<double> height;
  final List<double?> ears;
  final Vec2 torso;
  const _Geometry(this.time, this.height, this.ears, this.torso);
}

/// Independent of the exercise/segmenter. Fixed pixel geometry + bounded setup/filter windows.
class ShoulderShrug {
  final ShrugConfig config;
  final List<_Geometry> _setup = [];
  final List<_Geometry> _filter = [];
  _Geometry? _reference;
  int? _height;
  int? _width;
  ShoulderShrug(this.config);

  void reset() {
    _setup.clear();
    _filter.clear();
    _reference = null;
    _height = _width = null;
  }

  ShrugObservation observe(
    Keypoints? points,
    double time, {
    required Vec2 up,
    required double? scale,
    required bool frameValid,
    required bool captureAllowed,
    required String view,
    required int imageHeight,
    required int imageWidth,
  }) {
    ShrugObservation invalid(String reason) {
      _setup.clear();
      _filter.clear();
      return ShrugObservation(
        time,
        null,
        null,
        reason,
        referenceTime: _reference?.time,
      );
    }

    if (!config.supportedViews.contains(view)) return invalid('unsupported_or_unconfirmed_view');
    if (_height != null && (_height != imageHeight || _width != imageWidth)) {
      return invalid('reference_resolution_changed');
    }
    if (!frameValid ||
        points == null ||
        scale == null ||
        !points.personConfidence.isFinite ||
        points.personConfidence < config.confidence) {
      return invalid('insufficient_observation');
    }
    bool visible(int i) =>
        points.x[i].isFinite &&
        points.y[i].isFinite &&
        points.visible[i].isFinite &&
        points.visible[i] >= config.confidence &&
        points.x[i] >= 0 &&
        points.x[i] < imageWidth &&
        points.y[i] >= 0 &&
        points.y[i] < imageHeight;
    if (![5, 6, 11, 12].every(visible)) {
      return invalid('shoulder_or_hip_unobserved');
    }
    final hip = (points.point(11) + points.point(12)) * .5;
    final center = (points.point(5) + points.point(6)) * .5;
    final torso = center - hip;
    if (torso.norm < scale * .5 || torso.dot(up) <= 0) {
      return invalid('invalid_torso_geometry');
    }
    final reference = _reference;
    if (reference != null &&
        degrees(
              acosClamped(
                torso.dot(reference.torso) /
                    (torso.norm * reference.torso.norm),
              ),
            ) >
            config.maxTorsoAngle) {
      return invalid('torso_pose_changed');
    }
    final raw = _Geometry(
      time,
      [
        for (final i in [5, 6]) (points.point(i) - hip).dot(up),
      ],
      [
        for (var s = 0; s < 2; s++)
          visible(3 + s)
              ? (points.point(3 + s) - points.point(5 + s)).dot(up)
              : null,
      ],
      torso,
    );
    if (_filter.isNotEmpty && time - _filter.last.time > config.maxInterval) {
      _filter.clear();
    }
    _filter.add(raw);
    _filter.removeWhere((g) => time - g.time > config.filterDuration + 1e-9);
    final heights = [
      for (var s = 0; s < 2; s++)
        median([for (final g in _filter) g.height[s]]),
    ];
    if (reference == null) {
      if (!captureAllowed) return invalid('reference_not_ready');
      if (_setup.isNotEmpty && time - _setup.last.time > config.maxInterval) {
        _setup.clear();
      }
      _setup.add(raw);
      while (_setup.length > 1 &&
          time - _setup[1].time >= config.referenceDuration - 1e-9) {
        _setup.removeAt(0);
      }
      if (_setup.length < config.minSamples ||
          time - _setup.first.time < config.referenceDuration - 1e-9) {
        return ShrugObservation(time, null, null, 'reference_collecting');
      }
      if ([0, 1].any(
        (s) =>
            ptp([for (final g in _setup) g.height[s]]) >
            config.referenceMaxRange,
      )) {
        return ShrugObservation(time, null, null, 'reference_unstable');
      }
      final ears = <double?>[];
      for (var s = 0; s < 2; s++) {
        final values = [
          for (final g in _setup)
            if (g.ears[s] != null) g.ears[s]!,
        ];
        ears.add(values.length >= config.minSamples ? median(values) : null);
      }
      _reference = _Geometry(
        time,
        [
          for (var s = 0; s < 2; s++)
            median([for (final g in _setup) g.height[s]]),
        ],
        ears,
        Vec2(
          median([for (final g in _setup) g.torso.x]),
          median([for (final g in _setup) g.torso.y]),
        ),
      );
      _height = imageHeight;
      _width = imageWidth;
      _setup.clear();
    }
    final ref = _reference!;
    double? ear(int s) => ref.ears[s] == null || raw.ears[s] == null
        ? null
        : ref.ears[s]! - raw.ears[s]!;
    return ShrugObservation(
      time,
      heights[0] - ref.height[0],
      heights[1] - ref.height[1],
      '',
      leftEarReduction: ear(0),
      rightEarReduction: ear(1),
      referenceTime: ref.time,
    );
  }

  /// Batch callers use the same state transitions as streaming evaluation.
  Map<String, Object?> evaluate(
    List<ShrugFrame> frames, {
    required bool complete,
    bool historyComplete = true,
  }) {
    final accumulator = ShrugAccumulator(config);
    for (final frame in frames) {
      accumulator.add(frame);
    }
    return accumulator.result(
      complete: complete,
      historyComplete: historyComplete,
    );
  }
}

/// Temporal evidence for one repetition; the action adapter supplies ordered frames.
class ShrugAccumulator {
  final ShrugConfig config;
  final List<_Stats> _stats;
  final _runs = List.generate(
    3,
    (_) => _Run(),
  ); // left, right, simultaneous bilateral
  final _failures = <String>{};
  double? _evidenceTime;
  double? _firstEvidenceValue;
  String? _evidencePhase;
  int? _previousWindow;
  ShrugFrame? _previous;
  String _currentReason = 'outside_evaluation_scope';

  ShrugAccumulator(this.config)
    : _stats = List.generate(
        config.mode == 'full_rep' ? 1 : config.windows.length,
        (_) => _Stats(),
      );

  int? _selected(ShrugFrame f) {
    if (config.mode == 'full_rep') return 0;
    final p = f.progress;
    if (p == null || !p.isFinite) return null;
    for (var i = 0; i < config.windows.length; i++) {
      final w = config.windows[i];
      if (f.phase == w.phase && p >= w.min - 1e-9 && p <= w.max + 1e-9) {
        return i;
      }
    }
    return null;
  }

  void add(ShrugFrame frame) {
    if (config.mode == 'phase_windows' && frame.progress != null) {
      for (var i = 0; i < config.windows.length; i++) {
        final w = config.windows[i];
        if (frame.phase == w.phase) {
          if (frame.progress! <= w.min + 1e-9) _stats[i].reachedStart = true;
          if (frame.progress! >= w.max - 1e-9) _stats[i].reachedEnd = true;
        }
      }
    }
    final index = _selected(frame);
    final o = frame.observation;
    final dt = _previous == null ? 0.0 : o.time - _previous!.observation.time;
    final contiguous =
        index != null &&
        _previousWindow == index &&
        dt > 0 &&
        dt <= config.maxInterval + 1e-9 &&
        _previous!.observation.valid &&
        o.valid;
    if (!contiguous) {
      for (final run in _runs) {
        run.breakEvidence();
      }
    }
    if (index != null) {
      final st = _stats[index];
      st.total++;
      st.first ??= o.time;
      st.last = o.time;
      if (o.valid) {
        st.valid++;
        if (contiguous) st.validDuration += dt;
        final values = [o.left!, o.right!];
        final flags = [
          for (var s = 0; s < 2; s++) values[s] >= config.trigger[s] - 1e-9,
        ];
        final low = [
          for (var s = 0; s < 2; s++) values[s] <= config.recovery[s] + 1e-9,
        ];
        for (var s = 0; s < 3; s++) {
          final high = s == 2 ? flags.every((v) => v) : flags[s];
          final recovered = s == 2 ? low.every((v) => v) : low[s];
          if (_runs[s].update(o.time, high, recovered, config)) {
            _failures.add(['left', 'right', 'bilateral'][s]);
            if (_evidenceTime == null) {
              _evidenceTime = o.time;
              _evidencePhase = frame.phase;
              _firstEvidenceValue = s == 2
                  ? math.min(o.left!, o.right!)
                  : values[s];
            }
          }
        }
        _currentReason = 'collecting_evidence';
      } else {
        _currentReason = o.reason;
      }
    } else {
      _currentReason = frame.progress == null && config.mode == 'phase_windows'
          ? 'progress_unavailable_or_outside_scope'
          : 'outside_evaluation_scope';
    }
    _previous = frame;
    _previousWindow = index;
  }

  Map<String, Object?> result({
    required bool complete,
    bool historyComplete = true,
  }) {
    final enough = _stats.every(
      (s) =>
          (config.mode == 'full_rep' || (s.reachedStart && s.reachedEnd)) &&
          s.valid >= config.minSamples &&
          s.validDuration >= config.duration - 1e-9 &&
          s.coverage >= config.minCoverage - 1e-9,
    );
    final failed = _failures.isNotEmpty;
    final passed = complete && historyComplete && enough && !failed;
    final direction = _failures.contains('bilateral')
        ? 'bilateral'
        : _failures.length > 1
        ? 'alternating'
        : _failures.firstOrNull;
    final latest = _previous?.observation;
    return {
      'result': failed
          ? 'FAIL'
          : passed
          ? 'PASS'
          : 'UNKNOWN',
      'reason': failed || passed
          ? ''
          : !historyComplete
          ? 'history_truncated'
          : complete
          ? 'insufficient_window_coverage'
          : _currentReason,
      'metric': ShrugConfig.metric,
      'unit': 'px',
      'value': failed
          ? _firstEvidenceValue
          : latest?.valid == true
          ? math.max(latest!.left!, latest.right!)
          : null,
      'threshold': {'left': config.trigger[0], 'right': config.trigger[1]},
      'recovery_threshold': {
        'left': config.recovery[0],
        'right': config.recovery[1],
      },
      'direction': direction,
      'message': failed ? '请放松肩膀，避免耸肩' : '',
      'evidence_time_sec': _evidenceTime,
      'evidence_phase': _evidencePhase,
      'evaluation_mode': config.mode,
      'interval_result': [
        for (var i = 0; i < _stats.length; i++)
          {
            'phase': config.mode == 'full_rep'
                ? 'full_rep'
                : config.windows[i].phase,
            if (config.mode == 'phase_windows')
              'progress_range': [config.windows[i].min, config.windows[i].max],
            'valid_samples': _stats[i].valid,
            'selected_samples': _stats[i].total,
            'valid_duration_sec': _stats[i].validDuration,
            'coverage': _stats[i].coverage,
          },
      ],
      'current_state': _previousWindow == null || latest?.valid != true
          ? 'UNKNOWN'
          : _runs.any((r) => r.active)
          ? 'ELEVATED'
          : 'CLEAR',
      'sides_failed': [
        for (final s in ['left', 'right'])
          if (_failures.contains(s)) s,
      ],
      'bilateral_confirmed': _failures.contains('bilateral'),
    };
  }
}

class _Stats {
  bool reachedStart = false;
  bool reachedEnd = false;
  int total = 0;
  int valid = 0;
  double validDuration = 0;
  double? first;
  double? last;
  double get coverage =>
      first == null || last == first ? 0 : validDuration / (last! - first!);
}

class _Run {
  double? start;
  double? recoveryStart;
  int samples = 0;
  bool active = false;
  void breakEvidence() {
    start = recoveryStart = null;
    samples = 0;
    active = false;
  }

  bool update(double time, bool high, bool low, ShrugConfig cfg) {
    if (high) {
      start ??= time;
      samples++;
    } else {
      start = null;
      samples = 0;
    }
    final confirmed =
        start != null &&
        samples >= cfg.minSamples &&
        time - start! >= cfg.duration - 1e-9;
    if (confirmed) active = true;
    if (low) {
      recoveryStart ??= time;
      if (time - recoveryStart! >= cfg.recoveryDuration - 1e-9) active = false;
    } else {
      recoveryStart = null;
    }
    return confirmed;
  }
}
