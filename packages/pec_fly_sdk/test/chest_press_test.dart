

import 'dart:math' as math;

import 'package:pec_fly_sdk/pec_fly_sdk.dart';
import 'package:pec_fly_sdk/src/evaluator/config.dart';
import 'package:pec_fly_sdk/src/evaluator/models.dart';
import 'package:pec_fly_sdk/src/evaluator/typed_evaluator.dart';
import 'package:test/test.dart';
import 'support/fixtures.dart';

Map<String, dynamic> chestConfig() {
  final config = <String, dynamic>{
    'action': readAsset('actions/seated_chest_press.json'),
    'profile': readAsset('profiles/seated_chest_press/front_session_scale.json'),
    'rules': readAsset('rules/seated_chest_press.rules.json'),
  };
  for (final (side, axis) in [
    ('left', [-1, 0]),
    ('right', [1, 0]),
  ]) {
    config['action']['motion_feature'][side]['axis'] = axis;
    config['profile']['motion_reference'][side] = {'return': .35, 'effort': 1.1};
  }
  return config;
}

Map<String, dynamic> frame(
  int i,
  double left,
  double right, {
  double angle = 178,
  double? rightAngle,
  double lift = 0,
  double tilt = 0,
  bool hidden = false,
}) {
  final x = List<double>.filled(17, 500), y = List<double>.filled(17, 300);
  final visible = List<double>.filled(17, 1);
  for (final (shoulder, elbow, wrist, side, distance) in [
    (5, 7, 9, -1, left),
    (6, 8, 10, 1, right),
  ]) {
    x[shoulder] = side < 0 ? 400 : 600;
    y[shoulder] = 400 - lift + side * tilt;
    x[wrist] = x[shoulder] + side * distance;
    y[wrist] = y[shoulder];
    x[elbow] = (x[shoulder] + x[wrist]) / 2;
    final bend = side < 0 ? angle : rightAngle ?? angle;
    y[elbow] = y[shoulder] + distance / (2 * math.tan(bend * math.pi / 360));
    if (hidden) visible[wrist] = 0;
  }
  x[11] = 420;
  x[12] = 580;
  y[11] = y[12] = 650;
  x[3] = 400;
  x[4] = 600;
  y[3] = y[4] = 340;
  return {
    'frame_index': i,
    'timestamp_sec': i * .02,
    'image_shape': [1000, 1000],
    'people': [
      {
        'track_id': 1,
        'confidence': 1.0,
        'keypoints': {'x': x, 'y': y, 'visible': visible},
      },
    ],
  };
}

List<Map<String, dynamic>> runCycle({
  Map<String, dynamic>? configuration,
  double lag = 0,
  double angle = 178,
  String? shoulderError,
  bool hidden = false,
  double syncThreshold = .3,
  double rightDuration = 1,
  bool still = false,
}) {
  final config = configuration ?? chestConfig();
  config['rules']['rules']['bilateral_sync']['threshold_sec'] = syncThreshold;
  final session = PecFlySession.createSession(config, view: 'front');
  double distance(double t, double delay, double duration) {
    if (still) return 70;
    final local = t - 1.6 - delay;
    if (local < 0) return 70;
    if (local < duration) return 70 + 150 * local / duration;
    if (t < 3.2) return 220;
    return math.max(70, 220 - (t - 3.2) * 100);
  }

  final results = <Map<String, dynamic>>[];
  for (var i = 0; i <= 280; i++) {
    final t = i * .02;
    // Only return-stage errors, outside the old 30%-70% effort window.
    final error = shoulderError == 'early_tilt' ? t >= 1.6 && t < 1.78 : t >= 3.5 && t < 4.3;
    final left = distance(t, 0, 1), right = distance(t, lag, rightDuration);
    double elbowAngle(double reach) => 100 + (angle - 100) * (reach - 70) / 150;
    results.add(
      session.update(
        frame(
          i,
          left,
          right,
          angle: elbowAngle(left),
          rightAngle: elbowAngle(right),
          lift: error && shoulderError == 'shrug' ? 8 : 0,
          tilt: error && (shoulderError == 'tilt' || shoulderError == 'early_tilt') ? 10 : 0,
          hidden: hidden && t > 2.1 && t < 2.22,
        ),
      ),
    );
  }
  return results;
}

Map lastComplete(List<Map<String, dynamic>> results) => results
    .expand((r) => r['events'] as List)
    .cast<Map>()
    .lastWhere((e) => (e['status'] as String).startsWith('complete_'));

Map<String, dynamic> actionConfig(String id) {
  return {
    'action': readAsset('actions/$id.json'),
    'profile': readAsset('profiles/$id/front_session_scale.json'),
    'rules': readAsset('rules/$id.rules.json'),
  };
}

List<Map<String, dynamic>> projectedReplay(
  Map<String, dynamic> config, {
  double fps = 30,
  bool stationary = false,
  bool oneSide = false,
  double gapAt = -1,
  double stopAt = 9.8,
  double topHold = .4,
  double returnDuration = 1.3,
}) {
  final session = PecFlySession.createSession(config, view: 'front');
  final rows = <Map<String, dynamic>>[];
  for (var i = 0; i / fps <= stopAt; i++) {
    final t = i / fps, local = (t - 1.4) % 4;
    final q = stationary || t < 1.4
        ? 0.0
        : local < 1
        ? local
        : local < 1 + topHold
        ? 1.0
        : local < 1 + topHold + returnDuration
        ? 1 - (local - 1 - topHold) / returnDuration
        : 0.0;
    final input = frame(i, 70, 70);
    input['timestamp_sec'] = t;
    final k = input['people'][0]['keypoints'] as Map;
    for (final (side, shoulder, wrist) in [('left', 5, 9), ('right', 6, 10)]) {
      final f = config['action']['motion_feature'][side] as Map;
      final ref = config['profile']['motion_reference'][side] as Map;
      final progress = oneSide && side == 'right' ? 0 : q;
      final signal =
          (ref['return'] as num) + progress * ((ref['effort'] as num) - (ref['return'] as num));
      k['x'][wrist] = k['x'][shoulder] + signal * 200 * (f['axis'][0] as num);
      k['y'][wrist] = k['y'][shoulder] - signal * 200 * (f['axis'][1] as num);
      if (config['action']['action_id'] == 'seated_chest_press') {
        setElbow(k, shoulder, wrist, .80 + .19 * progress);
      }
    }
    if (gapAt >= 0 && gapAt <= t && t < gapAt + .4) input['people'] = [];
    rows.add(session.update(input));
  }
  return rows;
}

// Position the elbow perpendicular to the shoulder-wrist midpoint, at the specified
// projected |shoulder-wrist| / (upper + forearm) ratio.
void setElbow(Map points, int shoulder, int wrist, double straightness) {
  final x = points['x'] as List<double>, y = points['y'] as List<double>;
  final dx = x[wrist] - x[shoulder], dy = y[wrist] - y[shoulder];
  final offset = math.sqrt(1 / (straightness * straightness) - 1) / 2;
  final elbow = wrist - 2;
  final sign = dx < 0 ? -1 : 1;
  x[elbow] = (x[shoulder] + x[wrist]) / 2 - sign * dy * offset;
  y[elbow] = (y[shoulder] + y[wrist]) / 2 + sign * dx * offset;
}

int wristTravelReplay(
  String view,
  double dx,
  double dy, {
  required double excursion,
  double remainder = 0,
}) {
  final session = PecFlySession.createSession(actionConfig('seated_chest_press'), view: view);
  final cycles = remainder == 0 ? 2 : 1;
  for (var i = 0; i <= 60 + cycles * 120; i++) {
    final local = (i - 60) % 120;
    final distance = i < 60
        ? 0.0
        : local < 30
        ? excursion * local / 30
        : local < 50
        ? excursion
        : local < 85
        ? remainder + (excursion - remainder) * (85 - local) / 35
        : remainder;
    final message = frame(i, 90, 90);
    final points = message['people'][0]['keypoints'] as Map;
    for (final (shoulder, wrist) in [(5, 9), (6, 10)]) {
      points['x'][wrist] += dx * distance;
      points['y'][wrist] += dy * distance;
      // Start arm length: 90 / .90 = 100px, keeping the 9/11px threshold test intact.
      setElbow(points, shoulder, wrist, .90 + .008 * distance);
    }
    session.update(message);
  }
  return session.finish('user_stop')['completed_reps'] as int;
}

void main() {
  test('a set starting extended waits for a bent-push-bent cycle', () {
    final session = PecFlySession.createSession(actionConfig('seated_chest_press'), view: 'front');
    final rows = <Map<String, dynamic>>[];
    for (var i = 0; i <= 300; i++) {
      final extension = i < 70 ? 1.0 : i < 120 ? (120 - i) / 50
          : i < 150 ? 0.0 : i < 190 ? (i - 150) / 40
          : i < 215 ? 1.0 : i < 265 ? (265 - i) / 50 : 0.0;
      final reach = 70 + 150 * extension;
      rows.add(session.update(frame(i, reach, reach, angle: 100 + 78 * extension)));
    }
    expect(rows.take(150).any((r) => r['row']['phase'] == 'PUSHING'), isFalse,
        reason: 'the initial retraction is not an effort');
    expect(rows[214]['completed_reps'], 0, reason: 'the first real push still needs its return');
    expect(rows.last['completed_reps'], 1);
  });

  test('retired push_extension is absent and no longer required for sessions', () {
    for (final id in ['seated_chest_press', 'flat_chest_press', 'incline_chest_press']) {
      final c = actionConfig(id);
      final rules = c['rules']['rules'] as Map;
      expect(rules.containsKey('push_extension'), false, reason: id);
      rules.remove('push_extension');
      final s = PecFlySession.createSession(c, view: 'front');
      final out = s.update({'frame_index': 0, 'timestamp_sec': 0.0,
        'image_shape': [1000, 1000], 'people': []});
      expect((out['row'] as Map).containsKey('extension_angles_deg'), false);
      expect(out['row']['close_range_ready'], false);
    }
  });

  test('retired push_extension rejects enabled old and disguised metric rules', () {
    final c = chestConfig();
    // This is the previously supported traditional rule, not an invalid generic placeholder.
    final legacy = <String, dynamic>{
      'enabled': true, 'feedback_enabled': true, 'scoring_enabled': true,
      'metric': 'elbow_extension_angle_deg', 'operator': '>=', 'threshold': 175.0,
      'upper_deg': 180.0, 'keypoint_triplets': [['left', [9, 7, 5]], ['right', [10, 8, 6]]],
      'window_half_width_sec': .1, 'confidence_min': .6, 'minimum_segment_length_px': 12,
      'minimum_valid_samples': 3, 'minimum_window_coverage': .8,
      'minimum_observed_span_sec': .06, 'maximum_sample_interval_sec': .1,
      'supported_views': ['front'], 'feedback': '推出不足',
    };
    c['rules']['rules']['push_extension'] = legacy;
    expect(() => PecFlySession.validateConfig(c), throwsA(isA<ArgumentError>()
      .having((e) => e.toString(), 'message', contains('removed'))));
    final disguised = Map<String, dynamic>.from(c['rules']['rules']['push_short'] as Map);
    c['rules']['rules']['push_extension'] = disguised;
    expect(() => PecFlySession.validateConfig(c), throwsA(isA<ArgumentError>()
      .having((e) => e.toString(), 'message', contains('removed'))));
  });

  test('retired disabled placeholder remains inert in old complete overrides', () {
    final c = chestConfig();
    c['rules']['rules']['push_extension'] = {'enabled': false};
    final event = lastComplete(runCycle(configuration: c));
    expect(event['rules']['push_extension'], {'result': 'DISABLED'});
    expect(event.containsKey('elbow_extension_angle_deg'), false);
  });

  test('unknown view is not silently confirmed as front', () {
    final result = PecFlySession.createSession(actionConfig('seated_chest_press'))
        .update({'frame_index': 0, 'timestamp_sec': 0.0, 'image_shape': [1000, 1000], 'people': []});
    expect(result['row']['observation_view'], 'unknown');
  });

  test('atomic defaults create four sessions and keep required disabled entries', () {
    for (final id in ['pec_fly_handle', 'seated_chest_press', 'flat_chest_press', 'incline_chest_press']) {
      final c = id == 'pec_fly_handle' ? loadConfig() : actionConfig(id);
      expect(() => PecFlySession.createSession(c, view: 'front'), returnsNormally);
      if (id != 'seated_chest_press' && id != 'incline_chest_press') continue;
      if (id == 'incline_chest_press') {
        expect(c['rules']['rules'], isNot(contains('elbow_rise')));
      }
      for (final key in ['push_short', if (id == 'seated_chest_press') 'elbow_rise', 'shrug_ratio']) {
        expect(c['rules']['rules'][key]['enabled'], isTrue);
        expect(c['rules']['rules'][key]['feedback_enabled'], isFalse);
      }
      for (final key in ['return_range']) {
        final removed = (c['rules']['rules'] as Map).remove(key);
        expect(() => PecFlySession.validateConfig(c), throwsArgumentError);
        c['rules']['rules'][key] = removed;
        expect(removed['enabled'], isFalse);
      }
    }
  });

  test('silent generic failures retain facts without user errors', () {
    for (final enabled in [false, true]) {
      final c = actionConfig('seated_chest_press');
      c['rules']['rules']['push_short']['feedback_enabled'] = enabled;
      final session = PecFlySession.createSession(c, view: 'front');
      final rep = <String, dynamic>{'rep_id': 1, 'status': 'complete_ok', 'rules': {
        'push_short': {'result': 'FAIL', 'message': 'push test', 'value': .2},
      }};
      Map<String, dynamic> snapshot() => session.debugSnapshot(
          {'timestamp_sec': 1.0, 'valid': true, 'phase': 'PUSHING'}, [], lastRep: rep);
      final result = snapshot();
      expect(result['active_rules']['push_short']['result'], 'FAIL');
      expect((result['errors'] as List).where((e) => e['code'] == 'push_short'),
          hasLength(enabled ? 1 : 0));
      if (enabled) expect(snapshot()['errors'][0]['eventId'], result['errors'][0]['eventId']);
    }
  });

  test('complete legacy wrist-shoulder configuration remains replayable', () {
    final c = actionConfig('seated_chest_press');
    c['action']['feature_extractor'] = 'seated_chest_press_front_v1';
    c['action']['rep_segmenter'] = 'chest_press_causal_reversal_v1';
    c['action']['rep_cycle'] = c['rules']['rep_cycle'] = 'retract_push_retract';
    c['action'].remove('motion_feature');
    // The legacy configuration predates metric_threshold rules, which need a projected action.
    (c['rules']['rules'] as Map).removeWhere((_, v) => v is Map && v['type'] == 'metric_threshold');
    c['profile']['endpoints'] = {
      'distance_open_ref': .35,
      'distance_close_ref': 1.1,
      'endpoint_radius_sec': .06,
    };
    c['profile']['segmentation'] = {'minimum_reversal_B0': .25};
    c['profile']['side_progress'] = {
      for (final side in ['left', 'right'])
        side: {'distance_retracted_ref': .35, 'distance_extended_ref': 1.1},
    };
    c['rules'].remove('cycle_counting');
    c['rules']['realtime_feedback'] = {
      'enabled': true,
      'endpoint_reversal_q': .05,
      'settled_return_sec': .15,
      'near_return_fraction': .95,
    };
    expect(lastComplete(runCycle(configuration: c))['completed_reps'], 1);
  });

  test('seated wrist travel counts the same small 2D cycle from all three views', () {
    for (final (view, dx, dy) in [
      ('front', 0.0, 1.0),
      ('left_oblique', -1.0, 0.0),
      ('right_oblique', 1.0, 0.0),
    ]) {
      expect(wristTravelReplay(view, dx, dy, excursion: 11), 2, reason: view);
      expect(wristTravelReplay(view, dx, dy, excursion: 9), 0, reason: view);
      expect(wristTravelReplay(view, dx, dy, excursion: 11, remainder: 3), 0, reason: view);
      expect(wristTravelReplay(view, dx, dy, excursion: 0), 0, reason: view);
    }
  });

  test('lower elbows and a shifted return do not suppress complete seated reps', () {
    final session = PecFlySession.createSession(actionConfig('seated_chest_press'), view: 'front');
    for (var i = 0; i < 720; i++) {
      final rep = i ~/ 120;
      final local = i % 120;
      final push = math.min(1.0, math.max(0.0, (local - 30) / 25));
      final back = math.min(1.0, math.max(0.0, (local - 60) / 30));
      final reach = 70 + 100 * (push - back);
      final low = rep == 2 || rep == 3;
      // The hands return the full distance along the push, but at a different height.
      final drop = low ? 30 * (rep == 2 ? back : 1 - back) : 0.0;
      final input = frame(i, reach, reach);
      final points = input['people'][0]['keypoints'] as Map;
      for (final (shoulder, wrist) in [(5, 9), (6, 10)]) {
        points['y'][wrist] += drop;
        setElbow(points, shoulder, wrist, (low ? .62 : .80) + .17 * (push - back));
      }
      final result = session.update(input);
      if (local == 119) {
        expect(result['completed_reps'], rep + 1, reason: 'after rep ${rep + 1}');
        expect(result['row']['phase'], 'SEEK');
      }
    }
  });

  test('a confirmed new return re-anchors without counting a short return', () {
    final session = PecFlySession.createSession(
      actionConfig('seated_chest_press'),
      view: 'front',
    );
    for (var i = 0; i < 360; i++) {
      final rep = i ~/ 120;
      final local = i % 120;
      final push = math.min(1.0, math.max(0.0, (local - 30) / 25));
      final back = math.min(1.0, math.max(0.0, (local - 60) / 30));
      final home = rep == 0 ? 70 : 110;
      final reach = home + 100 * push - (rep == 0 ? 60 : 100) * back;
      final result = session.update(frame(i, reach, reach, angle: 100 + 70 * (push - back)));
      if (rep == 1 && local == 57) {
        expect(result['row']['phase'], 'PUSHING');
        expect(result['completed_reps'], 0, reason: 're-anchoring is not a completion');
      }
      if (local == 119) {
        expect(result['completed_reps'], rep, reason: 'the first incomplete rep must not be backfilled');
        if (rep > 0) expect(result['row']['phase'], 'SEEK');
      }
    }
  });

  test('pausing mid-return does not discard a seated rep that then returns fully', () {
    final session = PecFlySession.createSession(actionConfig('seated_chest_press'), view: 'front');
    for (var i = 0; i < 220; i++) {
      final reach = i < 60 ? 70.0
          : i < 90 ? 70 + 100 * (i - 60) / 30
          : i < 130 ? 170 - 50 * (i - 90) / 40
          : i < 160 ? 120.0
          : i < 195 ? 120 - 50 * (i - 160) / 35
          : 70.0;
      final result = session.update(frame(i, reach, reach, angle: 100 + .7 * (reach - 70)));
      if (i == 159) {
        expect(result['completed_reps'], 0);
        expect(result['row']['phase'], 'RETURNING');
      }
      if (i == 219) expect(result['completed_reps'], 1);
    }
  });

  test('all three camera configurations share one cycle, at 10/15/30fps', () {
    for (final id in ['seated_chest_press', 'flat_chest_press', 'incline_chest_press']) {
      for (final fps in [10.0, 15.0, 30.0]) {
        final rows = projectedReplay(actionConfig(id), fps: fps);
        expect(rows.last['completed_reps'], 2, reason: '$id $fps');
        expect(
          rows
              .expand((r) => r['events'] as List)
              .where((e) => (e['status'] as String).startsWith('complete_')),
          hasLength(2),
        );
      }
    }
  });

  test('incline classifies return span without counting the top hold or issuing a cue', () {
    final config = actionConfig('incline_chest_press');
    final fast = projectedReplay(config, topHold: 1.0, returnDuration: .32, stopAt: 5.4);
    final fastTempo = lastComplete(fast)['rules']['tempo'] as Map;
    expect(fastTempo['metric'], 'return_phase_span_sec');
    expect(fastTempo['threshold'], .60);
    expect(fastTempo['result'], 'FAIL');
    expect(fastTempo['value'] as num, lessThan(.60));
    final slow = projectedReplay(config, returnDuration: 1.1, stopAt: 5.4);
    expect(lastComplete(slow)['rules']['tempo']['result'], 'PASS');
    expect(fast.expand((r) => r['errors'] as List).map((e) => e['code']), isNot(contains('tempo')));
  });

  test('incline classifies the exact return limit as fast and rejects missing limits', () {
    final config = actionConfig('incline_chest_press');
    final tempo = config['rules']['rules']['tempo'] as Map;
    final initial = lastComplete(projectedReplay(config, stopAt: 5.4))['rules']['tempo'];
    expect(initial['value'], isA<double>());
    tempo['threshold_sec'] = initial['value'];
    expect(lastComplete(projectedReplay(config, stopAt: 5.4))['rules']['tempo']['result'], 'FAIL');
    tempo.remove('threshold_sec');
    expect(() => PecFlySession.validateConfig(config), throwsArgumentError);
  });

  test('incline does not score a return that ends in an observation gap', () {
    final rows = projectedReplay(
      actionConfig('incline_chest_press'),
      gapAt: 3.15,
      stopAt: 3.55,
    );
    final verdicts = [
      for (final row in rows)
        for (final rep in row['events'] as List) rep['rules']['tempo']['result'],
    ];
    expect(verdicts, isNotEmpty);
    expect(verdicts, everyElement('UNKNOWN'));
  });

  test('incline wrist rise below .31 on one side is a silent failure with the rep counted', () {
    final config = actionConfig('incline_chest_press');
    config['profile']['motion_reference']['left']['effort'] = .3125;
    final rows = projectedReplay(config, stopAt: 5.4);
    final rep = lastComplete(rows);
    final push = rep['rules']['push_short'] as Map;
    expect(push['threshold'], .31);
    expect(push['result'], 'FAIL');
    expect(push['sides']['left']['value'] as num, closeTo(.25, .015));
    expect(push['sides']['right']['result'], 'PASS');
    expect(rep['completed_reps'], 1);
    expect(rows.expand((r) => r['errors'] as List).map((e) => e['code']), isNot(contains('push_short')));
  });

  test('static, one moving side and sparse observations cannot fabricate bilateral cycles', () {
    expect(
      projectedReplay(actionConfig('flat_chest_press'), stationary: true).last['completed_reps'],
      0,
    );
    expect(
      projectedReplay(actionConfig('flat_chest_press'), oneSide: true).last['completed_reps'],
      0,
    );
    expect(projectedReplay(actionConfig('flat_chest_press'), fps: 5).last['completed_reps'], 0);
  });

  test('gap discards its cycle; truncated effort does not count; reset uses frozen config', () {
    expect(projectedReplay(actionConfig('flat_chest_press'), gapAt: 2.1).last['completed_reps'], 1);
    expect(
      projectedReplay(actionConfig('flat_chest_press'), stopAt: 2.6).last['completed_reps'],
      0,
    );
    final config = actionConfig('flat_chest_press');
    final session = PecFlySession.createSession(config, view: 'front');
    config['action']['motion_feature']['left']['axis'][0] = 999;
    expect(session.reset, returnsNormally);
    expect(() => PecFlySession.validateConfig(config), throwsArgumentError);
  });

  test('a new ID can reuse implemented projection; invalid axes, views and modes are rejected', () {
    final config = actionConfig('flat_chest_press');
    for (final section in ['action', 'profile', 'rules']) {
      config[section][section == 'action' ? 'action_id' : 'exercise'] = 'new_projected_exercise';
    }
    expect(projectedReplay(config).last['completed_reps'], 2);
    for (final change in <void Function(Map<String, dynamic>)>[
      (c) => c['action']['motion_feature']['left']['axis'] = [0, 0],
      (c) => c['action']['motion_feature']['mode'] = 'alternating',
      (c) => c['rules']['cycle_counting']['mode'] = 'left',
      (c) => c['profile']['motion_reference']['view'] = 'side',
      (c) => c['profile']['motion_reference']['left']['effort'] = .12,
      (c) => c['rules']['cycle_counting']['maximum_sample_interval_sec'] = -1,
    ]) {
      final invalid = actionConfig('flat_chest_press');
      change(invalid);
      expect(() => PecFlySession.validateConfig(invalid), throwsArgumentError);
    }
  });

  test('new action validates without retired angle rule and shoulder rules use full_rep', () {
    final c = chestConfig();
    PecFlySession.validateConfig(c);
    expect((c['rules']['rules'] as Map).containsKey('push_extension'), false);
    for (final name in ['shoulder_shrug', 'shoulder_tilt']) {
      expect(c['rules']['rules'][name]['evaluation_mode'], 'full_rep');
    }
    expect(c['rules']['rules']['bilateral_sync']['evaluation_mode'], 'full_push');
  });

  test('full pipeline counts retract-push-retract and synchronous push passes', () {
    final results = runCycle();
    final event = lastComplete(results);
    expect(event['rep_cycle'], 'return_effort_return');
    expect(event['rules'].containsKey('push_extension'), false);
    expect(event['rules']['bilateral_sync']['result'], 'PASS');
    expect(results.any((r) => r['row']['phase'] == 'PUSHING'), isTrue);
    expect(results.any((r) => r['row']['phase'] == 'RETURNING'), isTrue);
    expect(results.last['completed_reps'], 1);
  });

  test('full-push lag detects .4 sec and threshold change applies to new session', () {
    final event = lastComplete(runCycle(lag: .4));
    final sync = event['rules']['bilateral_sync'];
    expect(sync['result'], 'FAIL');
    expect(sync['value'] as num, closeTo(.4, .05));
    expect(
      lastComplete(runCycle(lag: .4, syncThreshold: .5))['rules']['bilateral_sync']['result'],
      'PASS',
    );
  });

  test('start-only and arrival-only differences are both measured across the full push', () {
    final startOnly = lastComplete(runCycle(lag: .4, rightDuration: .6))['rules']['bilateral_sync'];
    expect(startOnly['result'], 'FAIL');
    expect(startOnly['start_lag_sec'] as num, greaterThan(.3));
    final endOnly = lastComplete(runCycle(rightDuration: 1.4))['rules']['bilateral_sync'];
    expect(endOnly['result'], 'FAIL');
    expect(endOnly['end_lag_sec'] as num, greaterThan(.3));
    final value = lastComplete(runCycle(lag: .3))['rules']['bilateral_sync']['value'] as num;
    expect(
      lastComplete(
        runCycle(lag: .3, syncThreshold: value.toDouble()),
      )['rules']['bilateral_sync']['result'],
      'PASS',
    );
  });

  test('stationary trainee does not fabricate a repetition or motion verdict', () {
    final results = runCycle(still: true);
    expect(results.last['completed_reps'], 0);
    expect(results.expand((r) => r['events'] as List), isEmpty);
  });

  test('push_short still observes insufficient extension without changing counts or errors', () {
    expect(lastComplete(runCycle())['rules']['push_short']['result'], 'PASS');
    expect(lastComplete(runCycle(angle: 140))['rules']['push_short']['result'], 'PASS');
    final results = runCycle(angle: 130);
    expect(lastComplete(results)['rules']['push_short']['result'], 'FAIL');
    expect(results.last['completed_reps'], 1);
    expect(results.expand((r) => r['errors'] as List)
      .any((e) => e['code'] == 'push_short'), false);
  });

  test('return-stage shrug and tilt fail and survive into final result', () {
    for (final (kind, rule) in [('shrug', 'shoulder_shrug'), ('tilt', 'shoulder_tilt')]) {
      // shoulder_shrug (pixel) is disabled by default now; re-enable it here so this test keeps
      // covering the legacy pixel rule. The default configs use shrug_ratio instead.
      final cfg = chestConfig();
      (cfg['rules']['rules']['shoulder_shrug'] as Map)['enabled'] = true;
      (cfg['rules']['rules']['shoulder_shrug'] as Map)['feedback_enabled'] = true;
      final results = runCycle(configuration: cfg, shoulderError: kind);
      expect(
        results.any(
          (r) =>
              r['row']['phase'] == 'RETURNING' &&
              (r['errors'] as List).any((e) => e['code'] == rule),
        ),
        isTrue,
        reason: rule,
      );
      expect(lastComplete(results)['rules'][rule]['result'], 'FAIL', reason: rule);
    }
  });

  test('early shoulder tilt before phase confirmation is replayed, not skipped', () {
    final cfg = chestConfig();
    // Keep this short pulse eligible so the test isolates causal replay, not the default duration.
    cfg['rules']['rules']['shoulder_tilt']['fast_trigger']['duration_sec'] = .12;
    final event = lastComplete(runCycle(configuration: cfg, shoulderError: 'early_tilt'));
    expect(event['rules']['shoulder_tilt']['result'], 'FAIL');
  });

  test('missing push evidence cannot pass synchronization', () {
    final event = lastComplete(runCycle(hidden: true));
    expect(event['rules']['bilateral_sync']['result'], 'UNKNOWN');
  });

  test('SDK rejects mismatched action, negative time and unsupported chest rules', () {
    final c = chestConfig();
    c['rules']['rules']['bilateral_sync']['threshold_sec'] = -.1;
    expect(() => PecFlySession.validateConfig(c), throwsArgumentError);
    final mismatch = chestConfig();
    mismatch['action']['feature_extractor'] = 'pec_fly_front_v1';
    expect(() => PecFlySession.validateConfig(mismatch), throwsArgumentError);
  });

  test('pec fly opening angle preserves independent reliable sides after retirement', () {
    final ev = TypedPecFlyEvaluator(PecFlyConfig.fromSession(loadConfig()), view: 'front');
    for (var i = 0; i < 21; i++) {
      final row = HistoryRow(frameIndex: i, timestampSec: i * .02, trackId: 1);
      row.openingAnglesDeg = {'left': 159, 'right': null};
      ev.history.add(row);
    }
    final ep = Endpoint(
      frameIndex: 10,
      timestampSec: .2,
      seen: 21,
      good: 21,
      sampleValid: true,
      kind: 'open',
      dFiltered: 1.1,
      q: 1,
      observed: true,
      confirmedReversal: true,
      windowSamples: 5,
      openingPose: null,
      openingPoseObserved: false,
    );
    expect(
      ev.openingAngleSummary(ep, 'complete_reversal_confirmed', 1)['result'],
      'FAIL',
    );
    for (final row in ev.history.items) {
      row.openingAnglesDeg = {'left': 160, 'right': null};
    }
    expect(
      ev.openingAngleSummary(ep, 'complete_reversal_confirmed', 1)['result'],
      'UNKNOWN',
    );
  });
}
