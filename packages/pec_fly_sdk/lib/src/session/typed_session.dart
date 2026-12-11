// Serializes typed evaluator state for the app, worker and replay consumers.
import '../evaluator/config.dart';
import '../evaluator/error_severity.dart';
import '../evaluator/models.dart';
import '../evaluator/typed_evaluator.dart';
import '../numeric/scalars.dart';

/// Convert a possibly-nested typed value (Vec2, lists, maps) to JSON-compatible form; drops non-finite
/// doubles to null (matching the legacy jsonCompatible).
Object? _json(Object? v) {
  if (v is Vec2) return [v.x, v.y];
  if (v is double) return v.isFinite ? v : null;
  if (v is Map) {
    return {for (final e in v.entries) e.key.toString(): _json(e.value)};
  }
  if (v is Iterable) return [for (final e in v) _json(e)];
  return v;
}

List<List<double>>? _points(List<Vec2>? pts) => pts == null
    ? null
    : [
        for (final p in pts) [p.x, p.y],
      ];

class TypedFitnessSession {
  final PecFlyConfig _cfg;
  TypedPecFlyEvaluator _ev;
  int? _lastShrugFeedbackRep;

  TypedFitnessSession._(this._cfg, this._ev);

  static TypedFitnessSession create(Map<String, dynamic> config, {String view = 'unknown'}) {
    final cfg = PecFlyConfig.fromSession(config, view: view);
    return TypedFitnessSession._(cfg, TypedPecFlyEvaluator(cfg, view: view));
  }

  Map<String, dynamic> update(Map<String, dynamic> frame) {
    final people = (frame['people'] as List).cast<Map<dynamic, dynamic>>();
    final shape = (frame['image_shape'] as List).map((e) => (e as num).toInt()).toList();
    final (row, events) = _ev.update(
      frame['frame_index'] as int,
      (frame['timestamp_sec'] as num).toDouble(),
      people,
      shape,
    );
    return _snapshot(row, events);
  }

  // Row fields present at _endpoint call time (during _segment), i.e. BEFORE the late per-rule derived
  // blocks are written. The baseline spreads this subset into each endpoint via {**sample}.
  Map<String, dynamic> _rowBase(HistoryRow row) {
    final open = _ev.openReference;
    return <String, dynamic>{
      'frame_index': row.frameIndex,
      'timestamp_sec': row.timestampSec,
      'track_id': row.trackId,
      'valid': row.valid,
      'reason': row.reason,
      'D_raw': _json(row.dRaw),
      'D_filtered': _json(row.dFiltered),
      'q': _json(row.q),
      'q_left': _json(row.qLeft),
      'q_right': _json(row.qRight),
      'scale_status': _ev.scaleStatus,
      'body_scale_px': _json(_ev.width),
      'scale_samples': _ev.scaleSampleCount,
      'normalization_mode': _cfg.normalizationMode,
      'amplitude_thresholds_ready': _cfg.amplitudeReady,
      'observation_view': _ev.observationView,
      'open_range_ready': _cfg.rangeReady[_cfg.returnRule],
      'close_range_ready': _cfg.rangeReady[_cfg.pressRule] ?? false,
      'opening_pose': _json(row.openingPose),
      'arm_reference_sample': _points(row.armReferenceSample),
      'seen': row.seen,
      'good': row.good,
      'open_reference_captured': row.openReferenceCaptured,
      'open_reference_frame': open?.frameIndex,
      'open_reference_source': open?.source,
      'automatic_reference_status': _ev.autoReferenceStatus,
      if (_cfg.ruleFor('open_range')['metric'] == 'shoulder_elbow_open_angle_deg')
        'opening_angles_deg': row.openingAnglesDeg == null
            ? null
            : {for (final e in row.openingAnglesDeg!.entries) e.key: _json(e.value)},
      'elbow_height_geometry': row.elbowHeightGeometry == null
          ? null
          : {
              for (final e in row.elbowHeightGeometry!.entries)
                e.key: e.value == null
                    ? null
                    : {'offset_px': e.value!.offsetPx, 'length_px': e.value!.lengthPx},
            },
      if (_cfg.ruleEnabled('elbow_flexion_compensation') || _cfg.ruleEnabled('elbow_angle_min'))
        'left_elbow_angle_deg': _json(row.leftElbowAngleDeg),
      if (_cfg.ruleEnabled('elbow_flexion_compensation') || _cfg.ruleEnabled('elbow_angle_min'))
        'right_elbow_angle_deg': _json(row.rightElbowAngleDeg),
      if (_cfg.ruleEnabled('elbow_flexion_compensation'))
        'elbow_flexion_progress': _json(row.elbowFlexionProgress),
      if (_cfg.ruleEnabled('shoulder_shrug')) 'shoulder_shrug': row.shoulderShrug?.toMap(),
      // Shoulder-tilt flattened per-frame fields (written in update() before _segment).
      if (_cfg.ruleEnabled('shoulder_tilt')) ..._shoulderFlat(row.shoulderTilt),
    };
  }

  /// Flatten a shoulder-tilt snapshot into `shoulder_tilt_*` fields. The live row and the frozen
  /// endpoint snapshot are different data sources but share this one field list.
  Map<String, dynamic> _shoulderFlat(Map<String, Object?>? st) => {
    for (final key in _shoulderKeys) 'shoulder_tilt_$key': _json(st?[key]),
  };

  static const _shoulderKeys = [
    'raw_angle_deg', 'angle_deg', 'observed', 'active', 'model_direction', 'direction',
    'confirmed_direction', 'delta_h_px', 'shoulder_width_px', 'message', 'left_right_verified',
    'direction_source', 'fallback_angle_deg', 'fallback_observed', 'setup_prompt_once',
    'setup_angle_deg', 'progress', 'result', 'reason',
  ];

  // --- full row serialization (base + late per-rule derived blocks + phase) ---
  Map<String, dynamic> _serializeRow(HistoryRow row) {
    final m = _rowBase(row);
    // Expose current-frame geometry on the supported camera view. Several
    // research thresholds use the same physical measurement; send it once.
    final values = row.metricValues;
    if (row.valid && values != null && _cfg.rules['production_error_feedback_enabled'] == true) {
      final measured = <String, Object?>{};
      for (final rule in _cfg.metricRules) {
        final sides = values[rule.name];
        if (rule.supportedViews.contains(_ev.observationView) &&
            sides != null &&
            sides.values.any((v) => v?.isFinite == true)) {
          measured[rule.metric] = sides;
        }
      }
      if (measured.isNotEmpty) m['motion_metrics'] = measured;
    }
    m['phase'] = row.phase;
    if (_ev.shoulderSetupBlocked) m['shoulder_setup_blocked'] = true;
    m['open_reference_scope'] = _ev.openReference?.scope;
    // Live closing-phase shoulder feedback overlays only the returned (current-frame) row.
    if (row.liveShoulderResult != null) {
      m['shoulder_tilt_result'] = row.liveShoulderResult;
      m['shoulder_tilt_progress'] = _json(row.liveShoulderProgress);
    }
    final compensation = _cfg.ruleEnabled('elbow_flexion_compensation');
    if (compensation) {
      final chk = _ev.elbowCheck ?? const {};
      m['elbow_angle_result'] = chk['result'];
      m['elbow_angle_reason'] = chk['reason'] ?? '';
      m['elbow_angle_threshold_deg'] = null;
      m['elbow_compensation_message'] = chk['message'];
      m['elbow_compensation_baseline_reps'] = _ev.flexionReferences.length;
      m['elbow_compensation_baseline_ready'] = _ev.flexionCurves.isNotEmpty;
      final delta = (chk['delta_deg'] as Map?) ?? const {};
      m['elbow_compensation_delta_left'] = _json(delta['left']);
      m['elbow_compensation_delta_right'] = _json(delta['right']);
    }
    if (_cfg.ruleEnabled('elbow_height_open')) {
      final feedbackRep = _ev.currentRep ?? _ev.lastRep;
      final height = (feedbackRep?.rules['elbow_height_open']) ?? const <String, Object?>{};
      m['elbow_height_open_result'] = height['result'] ?? 'PENDING';
      m['elbow_height_open_message'] = height['message'] ?? '';
      final sides = (height['sides'] as Map?) ?? const {};
      for (final side in const ['left', 'right']) {
        final chk = (sides[side] as Map?) ?? const {};
        m['elbow_height_open_${side}_d'] = _json(chk['d']);
        m['elbow_height_open_${side}_result'] = chk['result'] ?? 'PENDING';
        m['elbow_height_open_${side}_direction'] = chk['direction'];
      }
    }
    return m;
  }

  Map<String, dynamic>? _serializeEndpoint(Endpoint? e) {
    if (e == null) return null;
    // Baseline spreads the source row ({**sample}) then overrides endpoint-specific fields.
    final m = e.sourceRow != null ? _rowBase(e.sourceRow!) : <String, dynamic>{};
    // Re-apply the shoulder-tilt flat fields from the frozen (segment-time) snapshot, since _rowBase
    // read the row's shoulderTilt which _updateShoulderFeedback mutated later this frame.
    if (_cfg.ruleEnabled('shoulder_tilt') && e.sourceRow != null) {
      m.addAll(_shoulderFlat(e.frozenShoulderTilt));
    }
    m['kind'] = e.kind;
    m['D_filtered'] = _json(e.dFiltered);
    m['q'] = _json(e.q);
    m['observed'] = e.observed;
    m['confirmed_reversal'] = e.confirmedReversal;
    m['window_samples'] = e.windowSamples;
    m['opening_pose'] = _json(e.openingPose);
    m['opening_pose_observed'] = e.openingPoseObserved;
    if (e.confirmation != null) m['confirmation'] = e.confirmation;
    return m;
  }

  Map<String, dynamic>? _serializeOpenReference(OpenReference? o) {
    if (o == null) return null;
    return {
      'raw_pose': _points(o.rawPose),
      'frame_index': o.frameIndex,
      'timestamp_sec': o.timestampSec,
      'samples': o.samples,
      if (o.currentPose != null) 'current_pose': _points(o.currentPose),
      'view': o.view,
      'source': o.source,
      'scope': o.scope,
      'capture_phase': o.capturePhase,
    };
  }

  bool _requiresFeedbackOptIn(String id, Map<dynamic, dynamic> rule) =>
      const {'shoulder_tilt', 'bilateral_sync', 'shoulder_shrug'}.contains(id) ||
      rule['type'] == 'metric_threshold';

  bool _formalRule(RepEvent ev, String id) {
    final rule = _cfg.ruleFor(id);
    return ev.productionErrorFeedbackEnabled &&
        _cfg.rules['production_error_feedback_enabled'] == true &&
        _cfg.ruleEnabled(id) &&
        (_requiresFeedbackOptIn(id, rule)
            ? rule['feedback_enabled'] == true
            : rule['feedback_enabled'] != false);
  }

  /// Final display only. A silent metric can appear here without becoming a live error.
  Map<String, String> _completedCorrections(RepEvent ev) {
    final corrections = <String, String>{};
    if (_cfg.rules['production_error_feedback_enabled'] != true) return corrections;
    for (final entry in ev.rules.entries) {
      final id = entry.key;
      if (entry.value['result'] != 'FAIL' || !_cfg.ruleEnabled(id)) continue;
      final rule = _cfg.ruleFor(id);
      final observation =
          rule['type'] == 'metric_threshold' &&
          rule['feedback_enabled'] != true;
      if (!observation && !_formalRule(ev, id)) {
        continue;
      }
      final message = entry.value['message'];
      final detail = message is String && message.trim().isNotEmpty ? message : rule['feedback'];
      if (detail is String && detail.trim().isNotEmpty) {
        corrections[id] = detail.trim();
      } else if (observation) {
        corrections[id] = '$id 未达标';
      }
    }
    return corrections;
  }

  Map<String, dynamic> _serializeEvent(RepEvent ev) {
    return _json(<String, dynamic>{
          'rep_id': ev.repId,
          'completed_reps': ev.completedReps,
          'emitted_at_sec': ev.emittedAtSec,
          'feedback_stage': ev.feedbackStage,
          'track_id': ev.trackId,
          'status': ev.status,
          'start': _serializeEndpoint(ev.startEp),
          if (_cfg.usesEffortCycle) 'push': _serializeEndpoint(ev.closeEp),
          if (_cfg.usesEffortCycle) 'retracted': _serializeEndpoint(ev.openEp),
          'open': _serializeEndpoint(ev.openEp),
          'close': _serializeEndpoint(ev.closeEp),
          'end': _serializeEndpoint(ev.endEp),
          'rep_cycle': ev.repCycle,
          ...ev.metrics,
          'observation_coverage': ev.observationCoverage,
          'rules': ev.rules,
          if (ev.feedbackStage == 'final' &&
              const {
                'complete_reversal_confirmed',
                'complete_settled_return',
              }.contains(ev.status)) ...{
            'completed_rep_corrections': _completedCorrections(
              ev,
            ), // Includes display-only observations.
            'coach_rule_results': {
              for (final r in ev.rules.entries)
                if (_formalRule(ev, r.key) &&
                    const {'PASS', 'FAIL'}.contains(r.value['result']))
                  r.key: r.value['result'],
            },
          },
          'mode': ev.mode,
          'production_error_feedback_enabled':
              ev.productionErrorFeedbackEnabled,
          'normalization': ev.normalization,
          'normalized_gap_open': ev.metrics['normalized_gap_open'],
          'normalized_gap_close': ev.metrics['normalized_gap_close'],
          'progress_scope': ev.progressScope,
          'open_reference': _serializeOpenReference(ev.openReference),
        })
        as Map<String, dynamic>;
  }

  Map<String, dynamic> _normalizationState() =>
      _json(_ev.normalizationState()) as Map<String, dynamic>;

  Map<String, dynamic> _snapshot(HistoryRow row, List<RepEvent> events) {
    final rowMap = _serializeRow(row);
    final eventMaps = [for (final e in events) _serializeEvent(e)];
    final rep = _ev.currentRep ?? _ev.lastRep;
    final checks = <String, Map<String, Object?>>{...?rep?.rules};
    // shoulder_tilt live injection: CLOSING + same start frame + phase.check present.
    final sp = _ev.shoulderPhase;
    if ((row.phase == _ev.effortPhase ||
            (_cfg.ruleFor('shoulder_tilt')['evaluation_mode'] == 'full_rep' &&
                row.phase == _ev.returnPhase)) &&
        sp != null &&
        sp['start_frame'] == _ev.start?.frameIndex &&
        sp['check'] != null) {
      checks['shoulder_tilt'] = sp['check'] as Map<String, Object?>;
    }
    if (_cfg.ruleEnabled('shoulder_shrug')) {
      final finalCheck = events.isEmpty ? null : events.last.rules['shoulder_shrug'];
      checks['shoulder_shrug'] = finalCheck ?? _ev.shrugCheck ??
          <String, Object?>{'result': 'UNKNOWN', 'reason': 'reference_not_ready'};
    }
    final errors = <Map<String, dynamic>>[];
    if (row.valid && _cfg.feedbackEnabled) {
      for (final entry in checks.entries) {
        final check = entry.value;
        if (check['result'] != 'FAIL' && check['aux_feedback_ready'] != true) continue;
        final rule = _cfg.ruleFor(entry.key);
        if ((_requiresFeedbackOptIn(entry.key, rule) && rule['feedback_enabled'] != true) ||
            (entry.key == 'tempo' && rule['feedback_enabled'] == false)) {
          continue;
        }
        if (entry.key == 'shoulder_shrug' && check['rep_id'] == _lastShrugFeedbackRep) {
          continue;
        }
        final message = check['message'] ?? rule['feedback'] ?? '';
        final repId = check['rep_id'] ?? rep?.repId;
        if (message is! String || message.isEmpty) continue;
        if (entry.key == 'shoulder_shrug') _lastShrugFeedbackRep = repId as int?;
        errors.add({
          'code': entry.key,
          // 错误分级：按规则语义查表，未知错误码默认 medium（向后兼容）。
          'severity': severityForErrorCode(entry.key, metric: rule['metric'] as String?).name,
          'side': check['direction'],
          'phase': check['evidence_phase'] ?? row.phase,
          'message': message,
          'repId': repId,
          'emittedAtSec': row.timestampSec,
          'evidenceTimeSec': check['evidence_time_sec'] ?? rep?.endEp?.timestampSec,
          'eventId': entry.key == 'shoulder_shrug'
              ? '$repId:shoulder_shrug' : '$repId:${entry.key}:${check['direction']}:$message',
        });
      }
      final live = _ev.elbowCheck;
      if (live?['result'] == 'FAIL' &&
          !errors.any((e) => e['code'] == 'elbow_flexion_compensation')) {
        final message = live?['message'] ?? '';
        if (message != '') {
          final rid = _ev.repId + 1;
          errors.add({
            'code': 'elbow_flexion_compensation',
            'severity': severityForErrorCode('elbow_flexion_compensation').name,
            'side': null,
            'phase': row.phase,
            'message': message,
            'repId': rid,
            'emittedAtSec': row.timestampSec,
            'evidenceTimeSec': row.timestampSec,
            'eventId': '$rid:elbow_flexion_compensation:null:$message',
          });
        }
      }
    }
    final st = row.shoulderTilt;
    if (st?['setup_prompt_once'] == true) {
      errors.add({
        'code': 'setup',
        'severity': severityForErrorCode('setup').name,
        'message': st?['message'] ?? '请先坐正后再开始',
        'eventId': 'setup',
        'side': null,
        'phase': 'SEEK',
      });
    }
    final active = <String, dynamic>{};
    for (final e in checks.entries) {
      final check = e.value;
      active[e.key] = {
        for (final k in const [
          'result',
          'reason',
          'value',
          'metric',
          'unit',
          'threshold',
          'message',
          'direction',
          'interval_result',
        ])
          if (check.containsKey(k)) k: _json(check[k]),
      };
      if (e.key == 'shoulder_shrug') {
        (active[e.key] as Map<String, Object?>).addAll(<String, Object?>{
          for (final k in [
            'evaluation_mode',
            'current_state',
            'recovery_threshold',
            'evidence_time_sec',
            'evidence_phase',
            'bilateral_confirmed',
            'sides_failed',
            'progress_source',
          ])
            if (check.containsKey(k)) k: _json(check[k]),
        });
      }
      if (e.key == 'close_range' && check['result'] == 'PASS') {
        active[e.key]['message'] = _cfg.ruleFor('close_range')['feedback_pass'];
      }
    }
    final successes = <Map<String, dynamic>>[];
    if (row.valid && _cfg.feedbackEnabled) {
      for (final ev in events) {
        final rules = ev.rules;
        if (const ['complete_reversal_confirmed', 'complete_settled_return'].contains(ev.status) &&
            (rules['close_range']?['result']) == 'PASS' &&
            !rules.values.any((c) => c['result'] == 'FAIL') &&
            (!_cfg.ruleEnabled('shoulder_shrug') || rules['shoulder_shrug']?['result'] == 'PASS')) {
          successes.add({
            'code': 'close_range_pass',
            'repId': ev.repId,
            'eventId': '${ev.repId}:close_range_pass',
            'message': _cfg.ruleFor('close_range')['feedback_pass'],
          });
        }
      }
    }
    return _json(<String, dynamic>{
      'row': rowMap,
      'events': eventMaps,
      'completed_reps': _ev.completedReps,
      'normalization': _normalizationState(),
      'open_reference': _serializeOpenReference(_ev.openReference),
      'baseline_reference_ids': _ev.flexionReferenceIds.map((e) => [e.$1, e.$2]).toList()
        ..sort((a, b) {
          final c = a[0].compareTo(b[0]);
          return c != 0 ? c : a[1].compareTo(b[1]);
        }),
      'active_rules': active,
      'errors': errors,
      'successes': successes,
    }) as Map<String, dynamic>;
  }

  // ---------------------------------------------------------------------------------------------
  // TEST-ONLY entry points. They exist so unit tests can isolate one rule from segmentation, as the
  // task-label validation does. Production code must not call them; they expose no internal state.
  // ---------------------------------------------------------------------------------------------

  /// Evaluate the opening-angle rule at an oracle endpoint at [timestampSec], over the history this
  /// session has already accumulated through [update]. Bypasses segmentation only.
  Map<String, dynamic> debugOpeningAngleAt(double timestampSec, String status, double coverage) {
    final oracle = Endpoint(
      frameIndex: -1,
      timestampSec: timestampSec,
      seen: 0,
      good: 0,
      sampleValid: true,
      kind: 'open',
      dFiltered: null,
      q: null,
      observed: true,
      confirmedReversal: true,
      windowSamples: 0,
      openingPose: null,
      openingPoseObserved: false,
    );
    return _json(_ev.openingAngleSummary(oracle, status, coverage)) as Map<String, dynamic>;
  }

  /// Assemble the public snapshot from a synthetic row, synthetic events and a synthetic last
  /// repetition (rule-result maps only). Used to test error/success event assembly in isolation.
  Map<String, dynamic> debugSnapshot(
    Map<String, dynamic> row,
    List<Map<String, dynamic>> events, {
    Map<String, dynamic>? lastRep,
  }) {
    RepEvent shell(Map<String, dynamic> m) => RepEvent(
          repId: m['rep_id'] as int,
          completedReps: 0,
          emittedAtSec: null,
          feedbackStage: 'final',
          trackId: 1,
          status: m['status'] as String,
          startEp: null,
          openEp: null,
          closeEp: null,
          endEp: null,
          repCycle: _cfg.repCycle,
          observationCoverage: 1.0,
          rules: {
            for (final e in (m['rules'] as Map).entries)
              e.key as String: Map<String, Object?>.from(e.value as Map),
          },
          metrics: const {},
          mode: _cfg.mode,
          productionErrorFeedbackEnabled: _cfg.feedbackEnabled,
          normalization: const {},
          progressScope: '',
          openReference: null,
        );
    _ev.lastRep = lastRep == null ? null : shell(lastRep);
    final historyRow = HistoryRow(
      frameIndex: 0,
      timestampSec: (row['timestamp_sec'] as num).toDouble(),
      trackId: 1,
      valid: row['valid'] == true,
      phase: row['phase'] as String,
    );
    return _snapshot(historyRow, [for (final e in events) shell(e)]);
  }

  Map<String, dynamic> captureReference() =>
      _json(_ev.captureOpenReference()) as Map<String, dynamic>;

  Map<String, dynamic> finish(String reason) {
    final event = _ev.finish(status: reason);
    return _json(<String, dynamic>{
      'event': event == null ? null : _serializeEvent(event),
      'completed_reps': _ev.completedReps,
      'normalization': _normalizationState(),
    }) as Map<String, dynamic>;
  }

  void reset() {
    _lastShrugFeedbackRep = null;
    _ev = TypedPecFlyEvaluator(_cfg, view: _ev.observationView);
  }
}
