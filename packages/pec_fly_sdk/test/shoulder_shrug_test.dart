import 'package:pec_fly_sdk/pec_fly_sdk.dart';
import 'package:pec_fly_sdk/src/evaluator/geometry.dart';
import 'package:pec_fly_sdk/src/evaluator/shoulder_shrug.dart';
import 'package:pec_fly_sdk/src/numeric/scalars.dart';
import 'package:test/test.dart';

import 'support/fixtures.dart';

Map<String, dynamic> ruleMap({String mode = 'phase_windows'}) {
  final m = Map<String, dynamic>.from(
    loadConfig()['rules']['rules']['shoulder_shrug'] as Map,
  );
  m['enabled'] = true;
  m['evaluation_mode'] = mode;
  if (mode == 'full_rep') m['windows'] = <Object>[];
  return m;
}

ShoulderShrug engine({String mode = 'phase_windows'}) =>
    ShoulderShrug(ShrugConfig.fromMap(ruleMap(mode: mode)));

List<ShrugFrame> samples({
  double left = 1.5,
  double right = 1.5,
  String phase = 'CLOSING',
  double progress = .5,
  int count = 7,
  double start = 0,
  double step = .02,
}) => [
  for (var i = 0; i < count; i++)
    ShrugFrame(
      ShrugObservation(start + i * step, left, right, ''),
      phase,
      progress,
    ),
];

Keypoints pose({
  double left = 0,
  double right = 0,
  double shift = 0,
  bool hips = true,
  bool ears = true,
  double headDown = 0,
}) {
  final x = List<double>.filled(17, 640);
  final y = List<double>.filled(17, 250 + shift + headDown);
  final v = List<double>.filled(17, .99);
  x[5] = 720;
  x[6] = 560;
  y[5] = 300 + shift - left;
  y[6] = 300 + shift - right;
  x[11] = 680;
  x[12] = 600;
  y[11] = y[12] = 500 + shift;
  if (!hips) v[11] = v[12] = .1;
  if (!ears) v[3] = v[4] = .1;
  return Keypoints(x, y, v, .99);
}

ShrugObservation observe(
  ShoulderShrug e,
  double t,
  Keypoints p, {
  bool setup = false,
}) => e.observe(
  p,
  t,
  up: const Vec2(0, -1),
  scale: 160,
  frameValid: true,
  captureAllowed: setup,
  view: 'front',
  imageHeight: 720,
  imageWidth: 1280,
);

void calibrate(ShoulderShrug e, {bool ears = true}) {
  for (var i = 0; i <= 25; i++) {
    observe(e, i * .02, pose(ears: ears), setup: true);
  }
}

// Real session integration, including causal reversal, final summaries and serialized feedback.
List<Map<String, dynamic>> motion({
  bool openingOnly = false,
  bool lateOnly = false,
  bool full = false,
  bool feedback = true,
  bool hips = true,
  int repeats = 1,
}) {
  final cfg = loadConfig();
  cfg['rules']['rules']['shoulder_shrug'] = ruleMap(
    mode: full ? 'full_rep' : 'phase_windows',
  );
  cfg['rules']['rules']['shoulder_shrug']['feedback_enabled'] = feedback;
  final session = PecFlySession.createSession(cfg, view: 'front');
  final output = <Map<String, dynamic>>[];
  for (var i = 0; i < (1.4 + repeats * 2.4) * 60; i++) {
    final t = i / 60;
    final within = t < 1.4 ? -1.0 : (t - 1.4) % 2.4;
    final closing = within >= 0 && within < 1;
    final opening = within >= 1 && within < 2;
    final progress = closing
        ? within
        : opening
        ? within - 1
        : 0.0;
    final gap = within < 0
        ? 4.0
        : closing
        ? 4 - 3 * progress
        : opening
        ? 1 + 3 * progress
        : 4.0;
    final elevate =
        (openingOnly ? opening : closing) && (!lateOnly || progress >= .85);
    final kp = pose(left: elevate ? 4 : 0, right: elevate ? 4 : 0, hips: hips);
    kp.x[7] = 800;
    kp.x[8] = 480;
    kp.y[7] = kp.y[8] = 350;
    kp.x[9] = 640 + gap * 80;
    kp.x[10] = 640 - gap * 80;
    kp.y[9] = kp.y[10] = 360;
    output.add(
      session.update({
        'frame_index': i,
        'timestamp_sec': t,
        'image_shape': [720, 1280],
        'people': [
          {
            'track_id': 1,
            'confidence': .99,
            'box': {'x1': 250, 'y1': 200, 'x2': 1030, 'y2': 700},
            'keypoints': {'x': kp.x, 'y': kp.y, 'visible': kp.visible},
          },
        ],
      }),
    );
  }
  return output;
}

List<Map> errors(List<Map<String, dynamic>> rows) => [
  for (final r in rows)
    for (final e in r['errors'] as List)
      if (e['code'] == 'shoulder_shrug') e as Map,
];

void main() {
  for (final mode in ['phase_windows', 'full_rep']) {
    test('$mode streaming summaries preserve evidence across reads', () {
      final e = engine(mode: mode);
      final accumulator = ShrugAccumulator(e.config);
      final frames = [
        ...samples(progress: .2, count: 1),
        ...samples(start: .02, progress: .3),
        ...samples(start: .16, left: .5, right: .5, progress: .7),
        const ShrugFrame(
          ShrugObservation(.30, null, null, 'occluded'),
          'CLOSING',
          .9,
        ),
        ...samples(start: .32, phase: 'OPENING', progress: .3),
        ...samples(
          start: .60,
          phase: 'OPENING',
          progress: .7,
          left: 0,
          right: 0,
        ),
      ];
      for (var i = 0; i < frames.length; i++) {
        accumulator.add(frames[i]);
        for (final complete in [false, true]) {
          final expected = e.evaluate(
            frames.sublist(0, i + 1),
            complete: complete,
          );
          expect(accumulator.result(complete: complete), expected);
          expect(accumulator.result(complete: complete), expected);
        }
      }
      expect(accumulator.result(complete: true)['result'], 'FAIL');
      expect(accumulator.result(complete: true)['current_state'], 'CLEAR');
    });
  }
  test('equal 1.5 px and .12 seconds triggers bilateral; shorter duration does not', () {
    final e = engine();
    expect(e.evaluate(samples(count: 6), complete: false)['result'], 'UNKNOWN');
    final check = e.evaluate(samples(), complete: false);
    expect(check['result'], 'FAIL');
    expect(check['direction'], 'bilateral');
    expect(check['evidence_time_sec'], closeTo(.12, 1e-9));
    expect(
      e.evaluate(samples(left: 1.499, right: 1.499), complete: false)['result'],
      'UNKNOWN',
    );
  });
  test(
    'left/right evidence is independent and sequential sides are not bilateral',
    () {
      final e = engine();
      expect(
        e.evaluate(samples(left: 2, right: -2), complete: false)['direction'],
        'left',
      );
      final check = e.evaluate([
        ...samples(left: 2, right: 0),
        ...samples(left: 0, right: 2, start: .14),
      ], complete: false);
      expect(check['direction'], 'alternating');
      expect(check['bilateral_confirmed'], false);
    },
  );
  test('invalid samples and long intervals break evidence', () {
    final e = engine();
    final invalid = ShrugFrame(
      const ShrugObservation(.06, null, null, 'occluded'),
      'CLOSING',
      .5,
    );
    expect(
      e.evaluate([
        ...samples(count: 3),
        invalid,
        ...samples(count: 3, start: .08),
      ], complete: false)['result'],
      'UNKNOWN',
    );
    expect(
      e.evaluate([
        ...samples(count: 3),
        ...samples(count: 3, start: 1),
      ], complete: false)['result'],
      'UNKNOWN',
    );
  });
  test('window boundaries inclusive; outside does not contribute; opening implemented', () {
    final e = engine();
    for (final p in [.3, .7]) {
      expect(
        e.evaluate(
          samples(progress: p, phase: 'OPENING'),
          complete: false,
        )['result'],
        'FAIL',
      );
    }
    for (final p in [.299, .701]) {
      expect(
        e.evaluate(samples(progress: p), complete: false)['result'],
        'UNKNOWN',
      );
    }
    expect(
      e.evaluate([
        ...samples(count: 4),
        ...samples(count: 4, phase: 'OPENING', start: .08),
      ], complete: false)['result'],
      'UNKNOWN',
    );
  });
  test('full_rep works without progress and continues across stage/hold transitions', () {
    final e = engine(mode: 'full_rep');
    final frames = [
      for (var i = 0; i < 7; i++)
        ShrugFrame(
          ShrugObservation(i * .02, 1.5, 1.5, ''),
          i < 3 ? 'PUSH' : 'HOLD',
          null,
        ),
    ];
    expect(e.evaluate(frames, complete: false)['result'], 'FAIL');
    expect(
      e.evaluate(samples(progress: .9), complete: false)['result'],
      'FAIL',
    );
  });
  test(
    'recovery equality clears live state after duration but retains failure',
    () {
      final e = engine();
      final still = e.evaluate([
        ...samples(),
        ...samples(left: .5, right: .5, start: .14, count: 6),
      ], complete: false);
      expect(still['current_state'], 'ELEVATED');
      final recovered = e.evaluate([
        ...samples(),
        ...samples(left: .5, right: .5, start: .14),
      ], complete: true);
      expect(recovered['current_state'], 'CLEAR');
      expect(recovered['result'], 'FAIL');
      expect(
        e.evaluate([
          ...samples(),
          ...samples(left: .501, right: .501, start: .14),
        ], complete: false)['current_state'],
        'ELEVATED',
      );
    },
  );
  test('PASS requires complete scope; unobserved other window is UNKNOWN', () {
    final e = engine();
    final frames = [
      for (final phase in ['CLOSING', 'OPENING'])
        for (var i = 0; i <= 20; i++)
          ShrugFrame(
            ShrugObservation((phase == 'CLOSING' ? 0 : 1) + i * .05, 0, 0, ''),
            phase,
            i / 20,
          ),
    ];
    expect(e.evaluate(frames, complete: true)['result'], 'PASS');
    expect(e.evaluate(frames, complete: false)['result'], 'UNKNOWN');
    expect(
      e.evaluate(frames.take(21).toList(), complete: true)['result'],
      'UNKNOWN',
    );
    expect(
      e.evaluate(frames, complete: true, historyComplete: false)['result'],
      'UNKNOWN',
    );
  });
  test('translation cancels; ears auxiliary; head motion is not shrug; reset clears baseline', () {
    final e = engine();
    calibrate(e);
    var o = observe(e, .52, pose(shift: -20, headDown: 8));
    expect(o.left, closeTo(0, 1e-9));
    expect(o.leftEarReduction, closeTo(8, 1e-9));
    for (var i = 0; i < 5; i++) {
      o = observe(e, .54 + i * .02, pose(left: 2, right: 2, ears: false));
    }
    expect(o.left, closeTo(2, 1e-9));
    expect(o.leftEarReduction, isNull);
    expect(observe(e, .66, pose(hips: false)).valid, false);
    e.reset();
    expect(observe(e, 1, pose()).reason, 'reference_not_ready');
  });
  test(
    'stable reference freezes; missing ears at setup do not block main metric',
    () {
      final e = engine();
      calibrate(e, ears: false);
      for (var i = 0; i < 30; i++) {
        observe(e, .52 + i * .02, pose(left: 3, right: 3), setup: true);
      }
      expect(observe(e, 1.12, pose(left: 3, right: 3)).left, closeTo(3, 1e-9));
    },
  );
  test('configuration rejects invalid units, durations, ranges and recovery thresholds', () {
    for (final pair in [
      ('unit', 'B0'),
      ('trigger_duration_sec', 0),
      ('evaluation_mode', 'all'),
      ('maximum_sample_interval_sec', .2),
    ]) {
      final m = ruleMap();
      m[pair.$1] = pair.$2;
      expect(() => ShrugConfig.fromMap(m), throwsArgumentError);
    }
    final m = ruleMap();
    m['sides']['left']['recovery_px'] = 1.5;
    expect(() => ShrugConfig.fromMap(m), throwsArgumentError);
  });
  test('session: closing and opening trigger, persisted final result, once per rep', () {
    for (final opening in [false, true]) {
      final rows = motion(openingOnly: opening);
      final feedback = errors(rows);
      expect(feedback, hasLength(1));
      expect(feedback.single['phase'], opening ? 'OPENING' : 'CLOSING');
      final finalEvents = [for (final r in rows) ...r['events'] as List];
      expect(finalEvents, isNotEmpty);
      expect(finalEvents.first['rules']['shoulder_shrug']['result'], 'FAIL');
    }
    expect(errors(motion(repeats: 2)), hasLength(2));
  });
  test('session: feedback switch and missing hips; full_rep evaluates excluded endpoint', () {
    expect(errors(motion(feedback: false)), isEmpty);
    expect(errors(motion(hips: false)), isEmpty);
    expect(errors(motion(lateOnly: true)), isEmpty);
    expect(errors(motion(lateOnly: true, full: true)), isNotEmpty);
  });
}
