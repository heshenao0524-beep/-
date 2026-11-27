// Pure-Dart port of example/test/shoulder_live_test.dart: exercises the SDK session directly with
// synthetic COCO geometry (no device/user poses), runnable under `dart test` without Flutter.
import 'dart:math' as math;

import 'package:pec_fly_sdk/pec_fly_sdk.dart';
import 'package:test/test.dart';

import 'support/fixtures.dart';

List<Map<String, dynamic>> motion({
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
  final count = ((1.4 + repeats * cycle) * 30).ceil();
  for (var i = 0; i < count; i++) {
    final t = i / 30;
    final elapsed = t - 1.2;
    final within = elapsed < 0 ? -1.0 : elapsed % cycle;
    final closing = within >= 0 && within < closingSeconds;
    final gap = within < 0
        ? 4.0
        : closing
        ? 4 - 3 * within / closingSeconds
        : 1 + 3 * ((within - closingSeconds) / 1.0).clamp(0, 1);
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
    x[7] = 800;
    x[8] = 480;
    y[7] = y[8] = 350;
    x[9] = 640 + gap * 80;
    x[10] = 640 - gap * 80;
    y[9] = y[10] = 360;
    x[11] = 680;
    x[12] = 600;
    y[11] = y[12] = 500;
    if (!hipsVisible) confidence[11] = confidence[12] = .1;
    frames.add(
      session.update({
        'frame_index': i,
        'timestamp_sec': t,
        'image_shape': [720, 1280],
        'people': [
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

List<Map> shoulderErrors(List<Map<String, dynamic>> frames) => [
  for (final frame in frames)
    for (final Map error in frame['errors'] as List)
      if (error['code'] == 'shoulder_tilt') error,
];

void main() {
  test(
    '3.5 degree boundary publishes while closing, before endpoint reversal',
    () {
      final frames = motion();
      final errors = shoulderErrors(frames);
      expect(errors, isNotEmpty);
      expect(errors.first['phase'], 'CLOSING');
      expect(errors.first['side'], 'right');
      final first = frames.firstWhere(
        (f) => (f['errors'] as List).any((e) => e['code'] == 'shoulder_tilt'),
      );
      expect(first['completed_reps'], 0);
      final p = first['row']['shoulder_tilt_progress'] as num;
      expect(p, inInclusiveRange(.3, .7));
      final finals = [for (final f in frames) ...f['events'] as List];
      final check = (finals.first as Map)['rules']['shoulder_tilt'] as Map;
      expect(check['result'], 'FAIL');
      expect(check['main']['trigger_tier'], 'fast');
      expect(check['main']['valid_samples'], greaterThanOrEqualTo(5));
      expect(
        check['main']['longest_span_sec']['right'],
        greaterThanOrEqualTo(.12),
      );
      expect(
        check['evidence_time_sec'],
        lessThan(finals.first['close']['timestamp_sec']),
      );
      expect(errors.map((e) => e['eventId']).toSet(), hasLength(1));
    },
  );

  test('opposite sign maps to the other anatomical shoulder', () {
    expect(shoulderErrors(motion(angle: 3.5)).first['side'], 'left');
  });

  test('3.49 degrees cannot use the fast tier', () {
    expect(shoulderErrors(motion(angle: -3.49)), isEmpty);
  });

  test(
    'late strong tilt uses recent samples rather than earlier normal angles',
    () {
      final errors = shoulderErrors(
        motion(angle: -4, closingSeconds: 3, tiltStartProgress: .45),
      );
      expect(errors, isNotEmpty);
      expect(errors.first['phase'], 'CLOSING');
      expect(errors.first['emittedAtSec'], lessThan(1.2 + 3 * .7));
    },
  );

  test('mild tilt still requires the original .30 second evidence', () {
    final frames = motion(angle: -2, closingSeconds: 2);
    expect(shoulderErrors(frames), isNotEmpty);
    final check =
        [
              for (final f in frames) ...f['events'] as List,
            ].first['rules']['shoulder_tilt']
            as Map;
    expect(check['main']['trigger_tier'], 'standard');
    expect(
      check['main']['longest_span_sec']['right'],
      greaterThanOrEqualTo(.3),
    );
  });

  test(
    'normal, missing hips, too-short motion and opening-only do not alert',
    () {
      expect(shoulderErrors(motion(angle: 0)), isEmpty);
      expect(shoulderErrors(motion(hipsVisible: false)), isEmpty);
      expect(shoulderErrors(motion(closingSeconds: .2)), isEmpty);
      expect(shoulderErrors(motion(angle: -6, openingOnly: true)), isEmpty);
    },
  );

  test('each subsequent closing can alert with its own stable event ID', () {
    final errors = shoulderErrors(motion(repeats: 3));
    expect(errors.map((e) => e['eventId']).toSet(), hasLength(3));
  });

  test('invalid fast threshold is rejected at initialization', () {
    final c = loadConfig();
    (((c['rules'] as Map)['rules'] as Map)['shoulder_tilt']
        as Map)['fast_trigger']['angle_deg'] = double.nan;
    expect(() => PecFlySession.createSession(c, view: 'front'), throwsArgumentError);
  });
}
