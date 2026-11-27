// Pure-Dart port of the algorithm cases in example/test/reference_count_test.dart: the live 150-degree
// shoulder-elbow opening-angle path, counting, references and quality gating. The one Flutter-bound
// case there (FitnessAction.list() asset loading + FitnessWorker isolate) is intentionally not ported
// here — it belongs to the mobile adapter, not the SDK, and is covered by the example's flutter test.
import 'dart:convert';
import 'dart:math' as math;

import 'package:pec_fly_sdk/pec_fly_sdk.dart';
import 'package:pec_fly_sdk/src/evaluator/config.dart';
import 'package:test/test.dart';

import 'support/fixtures.dart';

Map<String, dynamic> angleCheck({
  double? first,
  double second = 180,
  double secondConfidence = .99,
  double personConfidence = .99,
  bool future = true,
  double fps = 30,
}) {
  first ??= (loadConfig()['rules']['rules']['open_range']['threshold'] as num).toDouble();
  final session = PecFlySession.createSession(loadConfig(), view: 'front');
  for (var i = 0; i <= (fps * (future ? .4 : .2)).round(); i++) {
    final x = List<double>.filled(17, 640);
    final y = List<double>.filled(17, 300);
    final c = List<double>.filled(17, .99);
    x[5] = 720;
    x[6] = 560;
    x[7] = 720 + 100 * math.cos((180 - first) * math.pi / 180);
    y[7] = 300 + 100 * math.sin((180 - first) * math.pi / 180);
    x[8] = 560 - 100 * math.cos((180 - second) * math.pi / 180);
    y[8] = 300 + 100 * math.sin((180 - second) * math.pi / 180);
    x[9] = 900;
    x[10] = 380;
    y[9] = y[10] = 350;
    c[8] = secondConfidence;
    session.update({
            'frame_index': i,
            'timestamp_sec': i / fps,
            'image_shape': [720, 1280],
            'people': [
              {
                'track_id': 1,
                'confidence': personConfidence,
                'box': {'x1': 250, 'y1': 200, 'x2': 1030, 'y2': 700},
                'keypoints': {'x': x, 'y': y, 'visible': c},
              },
            ],
          });
  }
  // Oracle endpoint isolates angle quality from segmentation, exactly as task label validation does.
  return session.debugOpeningAngleAt(.2, 'complete_reversal_confirmed', 1);
}

List<Map<String, dynamic>> motion({
  double fps = 30,
  double shortfall = 0,
  double gapAt = -1,
  double preparationMotion = 0,
  bool neverMove = false,
  double scaleChangeAt = -1,
  double openingAngle = 160,
  double? otherOpeningAngle,
  double? closingElbowAngle,
  double angle = -3.5,
  double closingSeconds = .7,
  bool hipsVisible = true,
  bool openingOnly = false,
  int repeats = 1,
  double tiltStartProgress = 0,
}) {
  final session = PecFlySession.createSession(loadConfig(), view: 'front');
  final frames = <Map<String, dynamic>>[];
  final cycle = closingSeconds + 1.4;
  final count = ((1.4 + repeats * cycle) * fps).ceil();
  for (var i = 0; i < count; i++) {
    final t = i / fps;
    final elapsed = t - 1.2;
    final within = elapsed < 0 ? -1.0 : elapsed % cycle;
    final closing = within >= 0 && within < closingSeconds;
    final gap = neverMove || within < 0
        ? 4.0 + (t < .4 ? preparationMotion * math.sin(t * 12) : 0)
        : closing
        ? (elapsed < cycle ? 4 : 4 - shortfall * 3) -
              (elapsed < cycle ? 3 : 3 - shortfall * 3) *
                  within /
                  closingSeconds
        : 1 +
              (3 - shortfall * 3) *
                  ((within - closingSeconds) / 1.0).clamp(0, 1);
    final tilt =
        (openingOnly
            ? !closing && within >= 0
            : closing && within / closingSeconds >= tiltStartProgress)
        ? angle
        : 0.0;
    final a = tilt * math.pi / 180;
    final x = List<double>.filled(17, 640);
    final y = List<double>.filled(17, 300);
    final confidence = List<double>.filled(17, .99);
    x[5] = 640 + 80 * math.cos(a);
    x[6] = 640 - 80 * math.cos(a);
    y[5] = 300 - 80 * math.sin(a);
    y[6] = 300 + 80 * math.sin(a);
    double atGap(double opened) => closingElbowAngle == null
        ? opened
        : closingElbowAngle +
              (opened - closingElbowAngle) * ((gap - 1) / 3).clamp(0, 1);
    final left = (180 - atGap(openingAngle)) * math.pi / 180;
    final right =
        (180 - atGap(otherOpeningAngle ?? openingAngle)) * math.pi / 180;
    x[7] = x[5] + 100 * math.cos(left);
    y[7] = y[5] + 100 * math.sin(left);
    x[8] = x[6] - 100 * math.cos(right);
    y[8] = y[6] + 100 * math.sin(right);
    x[9] = 640 + gap * 80;
    x[10] = 640 - gap * 80;
    y[9] = y[10] = 360;
    x[11] = 680;
    x[12] = 600;
    y[11] = y[12] = 500;
    if (!hipsVisible) confidence[11] = confidence[12] = .1;
    if (scaleChangeAt >= 0 && t >= scaleChangeAt) {
      for (var k = 0; k < 17; k++) {
        x[k] = 640 + (x[k] - 640) * 1.5;
        y[k] = 300 + (y[k] - 300) * 1.5;
      }
    }
    frames.add(
      session.update({
        'frame_index': i,
        'timestamp_sec': t,
        'image_shape': [720, 1280],
        'people': gapAt >= 0 && t >= gapAt && t < gapAt + .35
            ? []
            : [
                {
                  'track_id': 1,
                  'confidence': .99,
                  'box': {'x1': 250, 'y1': 200, 'x2': 1030, 'y2': 700},
                  'keypoints': {'x': x, 'y': y, 'visible': confidence},
                },
              ],
      }),
    );
  }
  return frames;
}

List<Map> complete(List<Map<String, dynamic>> frames) => [
  for (final f in frames)
    for (final Map e in f['events'] as List)
      if ([
        'complete_reversal_confirmed',
        'complete_settled_return',
      ].contains(e['status']))
        e,
];

void main() {
  test('sessions and reset keep their original configuration; new sessions use new thresholds', () {
    final config = loadConfig();
    final originalThreshold = config['rules']['rules']['open_range']['threshold'];
    final first = PecFlySession.createSession(config, view: 'front');
    final second = PecFlySession.createSession(config, view: 'front');
    config['rules']['rules']['open_range']['threshold'] = 170.0;
    final updated = PecFlySession.createSession(config, view: 'front');
    config['rules']['rules']['open_range']['supported_views'][0] = 'side';
    config['profile']['exercise'] = 'changed';
    config['action']['action_id'] = 'changed';
    for (final session in [first, second, updated]) {
      final expected = identical(session, updated) ? 170.0 : originalThreshold;
      for (var i = 0; i < 2; i++) {
        final check = session.debugOpeningAngleAt(.2, 'complete_reversal_confirmed', 1);
        expect(check['threshold'], expected);
        expect(check['reason'], 'incomplete_opening_angle_window');
        session.reset();
      }
    }
  });

  test('configuration maps and nested lists are copied and read-only', () {
    final original = loadConfig();
    final parsed = PecFlyConfig.fromSession(original);
    final rule = parsed.ruleFor('open_range');
    final triplet = (rule['keypoint_triplets'] as List)[0] as List;
    original['rules']['rules']['open_range']['keypoint_triplets'][0][1][0] = 99;
    expect((triplet[1] as List)[0], 6);
    expect(() => parsed.rules['exercise'] = 'other', throwsUnsupportedError);
    expect(() => parsed.calibration['exercise'] = 'other', throwsUnsupportedError);
    expect(() => rule['threshold'] = 170, throwsUnsupportedError);
    expect(() => (triplet[1] as List)[0] = 99, throwsUnsupportedError);
    expect(() => (rule['supported_views'] as List).add('side'), throwsUnsupportedError);
  });

  final invalidConfigs = <String, void Function(Map<String, dynamic>)>{
    'missing action': (c) => c.remove('action'),
    'profile is not an object': (c) => c['profile'] = [],
    'action schema': (c) => c['action']['schema_version'] = '999',
    'profile schema': (c) => c['profile']['schema_version'] = '999',
    'rules schema': (c) => c['rules']['schema_version'] = '999',
    'action id': (c) => c['action']['action_id'] = 'other',
    'profile id': (c) => c['profile']['exercise'] = 'other',
    'rules id': (c) => c['rules']['exercise'] = 'other',
    'extractor': (c) => c['action']['feature_extractor'] = 'unknown',
    'segmenter': (c) => c['action']['rep_segmenter'] = 'unknown',
    'SDK pin': (c) => c['action']['sdkCompatibility'] = '999.0.0',
    'unknown rule': (c) => c['rules']['rules']['unknown'] = {'enabled': true},
    'enabled type': (c) => c['rules']['rules']['tempo']['enabled'] = 'false',
    'missing range rule': (c) => c['rules']['rules'].remove('close_range'),
    'opening metric': (c) => c['rules']['rules']['open_range']['metric'] = 'unknown',
    'closing metric': (c) => c['rules']['rules']['close_range']['metric'] = 'unknown',
    'tempo metric': (c) => c['rules']['rules']['tempo']['metric'] = 'unknown',
    'shoulder metric': (c) => c['rules']['rules']['shoulder_tilt']['metric'] = 'unknown',
    'height metric': (c) => c['rules']['rules']['elbow_height_open']['metric'] = 'unknown',
    'flexion metric': (c) => c['rules']['rules']['elbow_flexion_compensation']['metric'] = 'unknown',
    'opening operator': (c) => c['rules']['rules']['open_range']['operator'] = '<=',
    'closing operator': (c) => c['rules']['rules']['close_range']['operator'] = '>=',
    'ignored shoulder operator': (c) => c['rules']['rules']['shoulder_tilt']['operator'] = '>',
    'tempo reference': (c) => c['rules']['rules']['tempo']['reference_metric'] = 'unknown',
    'tempo equality': (c) => c['rules']['rules']['tempo']['equal_is_pass'] = true,
    'tempo equality type': (c) => c['rules']['rules']['tempo']['equal_is_pass'] = 'false',
    'tempo operator': (c) => c['rules']['rules']['tempo']['operator'] = '<',
    'tempo pauses': (c) => c['rules']['rules']['tempo']['exclude_pauses'] = false,
    'tempo mode': (c) => c['rules']['rules']['tempo']['decision_mode'] = 'unknown',
    'non-finite threshold': (c) => c['rules']['rules']['open_range']['threshold'] = double.nan,
    'non-JSON value': (c) => c['action']['metadata'] = DateTime(2026),
    'invalid angle threshold': (c) => c['rules']['rules']['open_range']['threshold'] = 181,
  };
  for (final entry in invalidConfigs.entries) {
    test('reject ${entry.key} at both SDK entry points before processing frames', () {
      final config = loadConfig();
      entry.value(config);
      expect(() => PecFlySession.validateConfig(config), throwsArgumentError);
      expect(() => PecFlySession.createSession(config), throwsArgumentError);
    });
  }

  test('existing disabled placeholders, optional schema, and supported tempo modes are accepted', () {
    final config = loadConfig();
    config['action']['sdkCompatibility'] = PecFlySession.sdkVersion;
    config['rules']['schema_version'] = '1.0';
    final tempo = config['rules']['rules']['tempo'];
    tempo['equal_is_pass'] = true;
    tempo['operator'] = '>=';
    for (final mode in ['measured_motion', 'uncertainty_bounds']) {
      tempo['decision_mode'] = mode;
      expect(() => PecFlySession.validateConfig(config), returnsNormally);
      expect(() => PecFlySession.createSession(config), returnsNormally);
    }
  });

  test('normal closing angles below 150 never become opening errors', () {
    final frames = motion(angle: 0, closingElbowAngle: 100, repeats: 3);
    expect(complete(frames), hasLength(3));
    expect(
      complete(frames).every((e) => e['rules']['open_range']['result'] == 'PASS'),
      isTrue,
    );
    expect([
      for (final f in frames)
        for (final e in f['errors'])
          if (e['code'] == 'open_range') e,
    ], isEmpty);
  });

  test('configured threshold passes; below it fails without averaging', () {
    final threshold = (loadConfig()['rules']['rules']['open_range']['threshold'] as num).toDouble();
    expect(angleCheck()['result'], 'PASS');
    expect(angleCheck(first: threshold - .00001)['result'], 'FAIL');
    expect(angleCheck(first: 180, second: threshold - 1)['result'], 'FAIL');
    expect(angleCheck(first: 180, second: 180)['result'], 'PASS');
  });

  test('low-confidence side abstains unless another reliable angle already fails', () {
    expect(angleCheck(secondConfidence: .49)['result'], 'UNKNOWN');
    expect(angleCheck(first: 140, secondConfidence: .49)['result'], 'FAIL');
    expect(angleCheck(personConfidence: .49)['result'], 'UNKNOWN');
    expect(
      angleCheck(future: false)['reason'],
      'incomplete_opening_angle_window',
    );
    expect(angleCheck(fps: 5)['result'], 'UNKNOWN');
  });

  test('10, 15, 20 and 30 fps use opening angle instead of wrist shortfall', () {
    for (final fps in [10.0, 15.0, 20.0, 30.0]) {
      final frames = motion(angle: 0, fps: fps, shortfall: .2, repeats: 4);
      final events = complete(frames);
      expect(frames.last['completed_reps'], 3, reason: 'fps=$fps');
      expect(events, hasLength(3));
      expect(
        events.every((e) => e['rules']['open_range']['result'] == 'PASS'),
        isTrue,
      );
      final refs = frames
          .where((f) => f['open_reference'] != null)
          .map((f) => jsonEncode(f['open_reference']))
          .toSet();
      expect(refs, hasLength(1));
      expect(
        events.every(
          (e) =>
              e['rules']['open_range']['metric'] ==
              'shoulder_elbow_open_angle_deg',
        ),
        isTrue,
      );
    }
  });

  test('either angle below 150 alerts once without side; quality never blocks counts', () {
    for (final angles in [
      [140.0, 165.0],
      [165.0, 140.0],
      [140.0, 140.0],
    ]) {
      final frames = motion(
        angle: 0,
        openingAngle: angles[0],
        otherOpeningAngle: angles[1],
        repeats: 4,
      );
      final events = complete(frames);
      expect(frames.last['completed_reps'], 4);
      expect(events, hasLength(4));
      expect(
        events.every((e) => e['rules']['open_range']['result'] == 'FAIL'),
        isTrue,
      );
      final errors = [
        for (final f in frames)
          for (final Map e in f['errors'])
            if (e['code'] == 'open_range') e,
      ];
      expect(errors, isNotEmpty);
      expect(
        errors.every((e) => e['side'] == null && !e['message'].contains('侧')),
        isTrue,
      );
      expect(errors.map((e) => e['eventId']).toSet(), hasLength(4));
    }
  });

  test('a gap interrupts only its cycle; fixed pose and scale never recapture', () {
    final frames = motion(angle: 0, fps: 15, gapAt: 4.7, repeats: 4);
    expect(frames.last['completed_reps'], 3);
    final all = [for (final f in frames) ...f['events'] as List];
    expect(all.where((e) => e['status'] == 'observation_gap'), hasLength(1));
    expect(
      complete(frames).every((e) => e['rules']['open_range']['result'] == 'PASS'),
      isTrue,
    );
    final captured = frames.indexWhere((f) => f['open_reference'] != null);
    expect(captured, greaterThanOrEqualTo(0));
    final after = frames.skip(captured).toList();
    expect(after.map((f) => jsonEncode(f['open_reference'])).toSet(), hasLength(1));
    expect(
      after
          .skipWhile((f) => f['normalization']['status'] != 'LOCKED')
          .map((f) => f['normalization']['shoulder_width_px'])
          .toSet(),
      {160.0},
    );
    expect(after.last['normalization']['status'], 'LOCKED');
  });

  test('movement during preparation does not create a recovered unusable reference', () {
    final frames = motion(angle: 0, preparationMotion: 1, repeats: 3);
    final captured = frames.indexWhere((f) => f['open_reference'] != null);
    expect(captured, greaterThan(0));
    expect(
      frames.take(captured).every(
        (f) => f['completed_reps'] == 0 && f['row']['phase'] != 'CLOSING',
      ),
      isTrue,
    );
    expect(frames[captured]['open_reference']['capture_phase'], 'SEEK');
    expect(frames[captured]['open_reference']['source'], 'automatic_stable_open');
    expect(complete(frames), isNotEmpty);
    expect(
      complete(frames).every(
        (e) =>
            e['rules']['open_range']['reason'] !=
            'reference_not_captured_before_exercise',
      ),
      isTrue,
    );
  });

  test('geometry changes require a new set, never silently replace the fixed pose', () {
    final frames = motion(angle: 0, scaleChangeAt: 4.7, repeats: 4);
    final after = frames
        .where((f) => (f['row']['timestamp_sec'] as num) >= 4.7)
        .toList();
    expect(after.every((f) => f['row']['valid'] == false), isTrue);
    expect(after.map((f) => jsonEncode(f['open_reference'])).toSet(), hasLength(1));
    expect(after.last['open_reference'], isNotNull);
    final active = Map<String, dynamic>.from(after.last['active_rules'] as Map);
    expect((active.remove('shoulder_shrug') as Map)['result'], 'UNKNOWN');
    expect(active, isEmpty);
  });

  test('standing still and insufficient sample rate do not fabricate repetitions', () {
    expect(
      motion(angle: 0, neverMove: true, repeats: 4).last['completed_reps'],
      0,
    );
    final sparse = motion(angle: 0, fps: 5, repeats: 4);
    expect(sparse.last['completed_reps'], 0);
    expect(
      sparse.every(
        (f) => (f['errors'] as List).every((e) => e['code'] != 'open_range'),
      ),
      isTrue,
    );
  });
}
