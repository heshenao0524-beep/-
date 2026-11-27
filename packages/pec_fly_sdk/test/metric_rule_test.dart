import 'dart:math' as math;

import 'package:pec_fly_sdk/pec_fly_sdk.dart';
import 'package:pec_fly_sdk/src/evaluator/config.dart';
import 'package:pec_fly_sdk/src/evaluator/geometry.dart';
import 'package:pec_fly_sdk/src/evaluator/metric_rule.dart';
import 'package:pec_fly_sdk/src/evaluator/metrics.dart';
import 'package:test/test.dart';

import 'support/fixtures.dart';
import 'chest_press_test.dart' as chest;

const _views = ['front', 'left_oblique', 'right_oblique'];

Keypoints _pose({
  double elbowY = 700,
  double wristY = 600,
  double conf = 0.9,
  double leftElbowConf = 0.9,
}) {
  final x = List<double>.filled(17, 500);
  final y = List<double>.filled(17, 500);
  final v = List<double>.filled(17, conf);
  void set(int i, double px, double py) {
    x[i] = px;
    y[i] = py;
  }

  set(5, 400, 600); // left shoulder
  set(6, 600, 600); // right shoulder
  set(7, 380, elbowY); // left elbow
  set(8, 620, elbowY); // right elbow
  set(9, 380, wristY); // left wrist
  set(10, 620, wristY); // right wrist
  set(11, 420, 1000); // left hip
  set(12, 580, 1000); // right hip
  v[7] = leftElbowConf;
  return Keypoints(x, y, v, 0.95);
}

Map<String, dynamic> _rule({Map<String, dynamic>? over}) => {
  'type': 'metric_threshold',
  'enabled': true,
  'feedback_enabled': true,
  'metric': 'elbow_rise_over_torso',
  'phase': 'full_rep',
  'aggregate': 'max',
  'operator': '<=',
  'threshold': 0.2,
  'supported_views': _views,
  'feedback': '{side}手肘别抬太高',
  ...?over,
};

List<MetricSample> _samples(double? left, double? right, {int n = 12, String phase = 'PUSHING'}) => [
  for (var i = 0; i < n; i++) MetricSample(i * 0.05, left, right, phase),
];

Map<String, Object?> _eval(
  Map<String, dynamic> rule,
  List<MetricSample> samples, {
  String view = 'front',
  bool complete = true,
}) => evaluateMetricRule(
  MetricRule.parse('r', rule),
  samples,
  view: view,
  effortPhase: 'PUSHING',
  returnPhase: 'RETURNING',
  complete: complete,
);

void main() {
  test('session does not bridge missing elbows using visible shoulders and wrists', () {
    final c = chest.chestConfig();
    c['rules']['rules']['elbow_rise']['evidence'] =
        {'min_samples': 1, 'min_coverage': 0.1, 'max_interval_sec': .1};
    final session = PecFlySession.createSession(c, view: 'front');
    final events = <Map>[];
    for (var i = 0; i <= 280; i++) {
      final t = i * .02;
      final d = t < 1.6 ? 70.0 : t < 2.6 ? 70 + 150 * (t - 1.6)
          : t < 3.2 ? 220.0 : (220 - (t - 3.2) * 100).clamp(70.0, 220.0);
      final f = chest.frame(i, d, d, angle: 100 + 78 * (d - 70) / 150);
      if (i >= 110 && i < 118) {
        f['people'][0]['keypoints']['visible'][7] = 0.0;
        f['people'][0]['keypoints']['visible'][8] = 0.0;
      }
      events.addAll((session.update(f)['events'] as List).cast<Map>());
    }
    final completed = events.lastWhere((e) => (e['status'] as String).startsWith('complete_'));
    expect(completed['rules']['elbow_rise']['reason'], 'insufficient_sample_continuity');
  });

  test('aggregate continuity uses valid metric samples', () {
    final sparse = [for (var i = 0; i < 5; i++) MetricSample(i * .2, .9, .9, 'PUSHING')];
    expect(_eval(_rule(), sparse)['reason'], 'insufficient_sample_continuity');
  });
  test('unfinished duration stays unknown unless failure is already confirmed', () {
    final rule = _rule(over: {'aggregate': 'duration_over', 'threshold': .2,
      'recovery': .1, 'min_duration_sec': .3});
    expect(_eval(rule, _samples(0, 0, n: 8), complete: false)['reason'], 'phase_in_progress');
    expect(_eval(rule, _samples(.5, .5, n: 8), complete: false)['result'], 'FAIL');
  });
  test('phase median describes full phase and endpoint alias is rejected', () {
    final samples = [for (var i = 0; i < 20; i++)
      MetricSample(i * .05, i < 15 ? .8 : 1.0, i < 15 ? .8 : 1.0, 'PUSHING')];
    expect(_eval(_rule(over: {'aggregate': 'phase_median'}), samples)['value'], .8);
    expect(() => MetricRule.parse('r', _rule(over: {'aggregate': 'endpoint_median'})), throwsArgumentError);
  });

  group('metric library', () {
    const scales = MetricScales(shoulderWidth: 200, torsoLength: 400);

    test('arm straightness is 1 for a straight arm and drops when bent', () {
      final fn = metricLibrary['arm_straightness']!.compute;
      // Shoulder, elbow and wrist on one vertical line: a straight arm in the image.
      final line = _pose();
      line.x[7] = 400;
      line.y[7] = 700;
      line.x[9] = 400;
      line.y[9] = 800;
      final straight = fn(line, scales, .5);
      expect(straight.left, closeTo(1.0, 1e-9));
      final bent = fn(_pose(elbowY: 700, wristY: 600), scales, .5);
      expect(bent.left, lessThan(0.7));
    });

    test('rise metrics are divided by torso length and positive above the shoulder', () {
      final elbow = metricLibrary['elbow_rise_over_torso']!.compute(_pose(elbowY: 500), scales, .5);
      expect(elbow.left, closeTo((600 - 500) / 400, 1e-12));
      final wrist = metricLibrary['wrist_rise_over_torso']!.compute(_pose(wristY: 800), scales, .5);
      expect(wrist.right, closeTo((600 - 800) / 400, 1e-12));
    });

    test('unobserved keypoints give null, never zero', () {
      final fn = metricLibrary['elbow_rise_over_torso']!.compute;
      final v = fn(_pose(leftElbowConf: 0.1), scales, .5);
      expect(v.left, isNull);
      expect(v.right, isNotNull);
      expect(fn(_pose(), const MetricScales(), .5).left, isNull);
    });

    test('wrist gap uses shoulder width and shoulder elevation uses torso length', () {
      final gap = metricLibrary['wrist_gap_over_shoulder_width']!.compute(_pose(), scales, .5);
      expect(gap.left, closeTo(240 / 200, 1e-12));
      final lift = metricLibrary['shoulder_elevation_over_torso']!.compute(_pose(), scales, .5);
      expect(lift.left, closeTo((1000 - 600) / 400, 1e-12));
    });

    test('upper arm length uses shoulder width and shrinks when the elbow moves along the view', () {
      final fn = metricLibrary['upper_arm_over_shoulder_width']!.compute;
      // Left shoulder (400,600), left elbow (380,700): sqrt(20^2 + 100^2) / 200.
      expect(fn(_pose(), scales, .5).left, closeTo(math.sqrt(10400) / 200, 1e-12));
      expect(fn(_pose(elbowY: 620), scales, .5).left, lessThan(fn(_pose(), scales, .5).left!));
      expect(fn(_pose(leftElbowConf: 0.1), scales, .5).left, isNull);
      expect(fn(_pose(), const MetricScales(), .5).right, isNull);
    });

    test('torso length needs both shoulders and both hips', () {
      expect(torsoLengthPx(_pose(), .5), closeTo(400, 1e-12));
      expect(torsoLengthPx(_pose(conf: 0.1), .5), isNull);
    });
  });

  group('rule validation', () {
    void rejects(Map<String, dynamic> over, Pattern message) {
      expect(
        () => MetricRule.parse('r', _rule(over: over)),
        throwsA(isA<MetricRuleError>().having((e) => e.message.toString(), 'message', contains(message))),
      );
    }

    test('accepts a complete rule', () => expect(() => MetricRule.parse('r', _rule()), returnsNormally));
    test('rejects unknown metric', () => rejects({'metric': 'nope'}, 'metric library'));
    test('rejects unknown field', () => rejects({'thershold': 1}, 'unknown field'));
    test('rejects bad phase/aggregate/operator', () {
      rejects({'phase': 'x'}, 'phase');
      rejects({'aggregate': 'avg'}, 'aggregate');
      rejects({'operator': '=='}, 'operator');
    });
    test('rejects non-finite threshold', () => rejects({'threshold': double.nan}, 'threshold'));
    test('rejects empty or duplicate views', () {
      rejects({'supported_views': <String>[]}, 'supported_views');
      rejects({'supported_views': ['front', 'front']}, 'supported_views');
    });
    test('duration_over needs hysteresis on the safe side', () {
      rejects({'aggregate': 'duration_over'}, 'recovery');
      rejects({
        'aggregate': 'duration_over', 'recovery': 0.3, 'min_duration_sec': 0.1,
      }, 'hysteresis');
      expect(
        () => MetricRule.parse('r', _rule(over: {
          'aggregate': 'duration_over', 'recovery': 0.1, 'min_duration_sec': 0.1,
        })),
        returnsNormally,
      );
    });
    test('view_offset keys must be supported views', () => rejects({'view_offset': {'side': 0.1}}, 'view_offset'));
  });

  group('rule evaluation', () {
    test('PASS at or below the limit, FAIL above it', () {
      expect(_eval(_rule(), _samples(0.2, 0.1))['result'], 'PASS');
      final fail = _eval(_rule(), _samples(0.31, 0.1));
      expect(fail['result'], 'FAIL');
      expect(fail['direction'], 'left');
      expect(fail['message'], '左侧手肘别抬太高');
    });

    test('any_fail reports FAIL when one side fails; both_required needs both', () {
      expect(_eval(_rule(), _samples(0.1, 0.5))['result'], 'FAIL');
      expect(_eval(_rule(over: {'sides': 'both_required'}), _samples(0.1, 0.5))['result'], isNot('FAIL'));
      expect(_eval(_rule(over: {'sides': 'both_required'}), _samples(0.5, 0.5))['result'], 'FAIL');
    });

    test('a side that cannot be seen is UNKNOWN, not PASS', () {
      final r = _eval(_rule(), _samples(0.1, null));
      expect(r['result'], 'UNKNOWN');
      expect(r['reason'], 'insufficient_visibility');
    });

    test('a failing side still fails when the other side is unobserved', () {
      expect(_eval(_rule(), _samples(0.9, null))['result'], 'FAIL');
    });

    test('too few samples or low coverage is UNKNOWN', () {
      expect(_eval(_rule(), _samples(0.1, 0.1, n: 3))['reason'], 'insufficient_visibility');
      final sparse = [
        for (var i = 0; i < 20; i++) MetricSample(i * .05, i < 8 ? 0.1 : null, i < 8 ? 0.1 : null, 'PUSHING'),
      ];
      expect(_eval(_rule(), sparse)['reason'], 'insufficient_observation_coverage');
    });

    test('unsupported view is UNKNOWN with the standard reason', () {
      final r = _eval(_rule(over: {'supported_views': ['front']}), _samples(0.9, 0.9), view: 'left_oblique');
      expect(r['result'], 'UNKNOWN');
      expect(r['reason'], 'unsupported_or_unconfirmed_view');
    });

    test('phase window only uses that phase; an absent phase is UNKNOWN', () {
      final mixed = [..._samples(0.9, 0.9, phase: 'RETURNING'), ..._samples(0.1, 0.1)];
      expect(_eval(_rule(over: {'phase': 'effort'}), mixed)['result'], 'PASS');
      expect(_eval(_rule(over: {'phase': 'return'}), mixed)['result'], 'FAIL');
      expect(_eval(_rule(over: {'phase': 'return'}), _samples(0.1, 0.1))['reason'], 'phase_not_observed');
    });

    test('an in-progress repetition is not judged by aggregate rules', () {
      expect(_eval(_rule(), _samples(0.9, 0.9), complete: false)['reason'], 'phase_in_progress');
    });

    test('view_offset shifts the threshold for that view only', () {
      final rule = _rule(over: {'view_offset': {'left_oblique': 0.5}});
      expect(_eval(rule, _samples(0.4, 0.4))['result'], 'FAIL');
      expect(_eval(rule, _samples(0.4, 0.4), view: 'left_oblique')['result'], 'PASS');
    });

    test('min and median aggregates', () {
      final rule = _rule(over: {'aggregate': 'min', 'operator': '>=', 'threshold': 0.5});
      expect(_eval(rule, _samples(0.4, 0.9))['result'], 'FAIL');
      final median = _rule(over: {'aggregate': 'phase_median', 'threshold': 0.5});
      expect(_eval(median, _samples(0.4, 0.4))['result'], 'PASS');
    });

    test('duration_over fires only after the breach is held long enough', () {
      final rule = _rule(over: {
        'aggregate': 'duration_over', 'threshold': 0.2, 'recovery': 0.1, 'min_duration_sec': 0.3,
      });
      final brief = [
        for (var i = 0; i < 12; i++) MetricSample(i * .05, i >= 4 && i < 6 ? 0.5 : 0.0, 0.0, 'PUSHING'),
      ];
      expect(_eval(rule, brief)['result'], 'PASS');
      final held = [
        for (var i = 0; i < 12; i++) MetricSample(i * .05, i >= 2 && i < 10 ? 0.5 : 0.0, 0.0, 'PUSHING'),
      ];
      expect(_eval(rule, held)['result'], 'FAIL');
    });

    for (final (operator, recovery, expected) in [
      ('<', 0.1, 'FAIL'),
      ('<=', 0.1, 'PASS'),
      ('>', 0.3, 'FAIL'),
      ('>=', 0.3, 'PASS'),
    ]) {
      test('duration_over respects equality for $operator', () {
        final rule = _rule(over: {
          'aggregate': 'duration_over', 'operator': operator,
          'threshold': 0.2, 'recovery': recovery, 'min_duration_sec': 0.3,
        });
        expect(_eval(rule, _samples(0.2, 0.2))['result'], expected);
      });
    }

    test('duration_over resets the hold across a valid-sample gap', () {
      final rule = _rule(over: {
        'aggregate': 'duration_over', 'operator': '<',
        'threshold': 0.2, 'recovery': 0.1, 'min_duration_sec': 0.3,
      });
      final interrupted = [
        for (final t in [0.0, .05, .1, .15, .4, .45, .5, .55])
          MetricSample(t, .2, .2, 'PUSHING'),
      ];
      expect(_eval(rule, interrupted)['result'], 'PASS');
      expect(_eval(rule, [...interrupted,
        for (final t in [.6, .65, .7]) MetricSample(t, .2, .2, 'PUSHING'),
      ])['result'], 'FAIL');
    });
  });

  group('integration with the session', () {
    Map<String, dynamic> config() => {
      'action': readAsset('actions/incline_chest_press.json'),
      'profile': readAsset('profiles/incline_chest_press/front_session_scale.json'),
      'rules': readAsset('rules/incline_chest_press.rules.json'),
    };
    Map pushShort(Map<String, dynamic> c) =>
        ((c['rules'] as Map)['rules'] as Map)['push_short'] as Map;

    for (final name in [
      'bilateral_sync', 'open_range', 'close_range', 'return_range', 'tempo',
      'shoulder_tilt', 'shoulder_shrug', 'elbow_height_open', 'elbow_flexion_compensation',
    ]) {
      for (final enabled in [true, false]) {
        test('rejects reserved metric_threshold ID $name (enabled=$enabled) early', () {
          final c = config();
          (c['rules']['rules'] as Map)[name] = _rule(over: {'enabled': enabled});
          expect(() => PecFlySession.createSession(c, view: 'front'),
            throwsA(isA<ConfigError>().having((e) => e.message.toString(),
              'message', contains('reserved'))));
        });
      }
    }

    test('retired push_extension rejects an enabled metric_threshold', () {
      final c = config();
      (c['rules']['rules'] as Map)['push_extension'] = _rule();
      expect(() => PecFlySession.createSession(c, view: 'front'), throwsA(isA<ConfigError>()));
    });

    test('retired disabled placeholder ignores obsolete metric_threshold fields', () {
      final c = chest.chestConfig();
      (c['rules']['rules'] as Map)['push_extension'] = {
        'type': 'metric_threshold', 'enabled': false, 'metric': 'obsolete',
      };
      final completed = chest.lastComplete(chest.runCycle(configuration: c));
      expect(completed['rules']['push_extension']['result'], 'DISABLED');
    });

    test('the shipped chest configs validate for all three views', () {
      for (final view in _views) {
        expect(() => PecFlySession.createSession(config(), view: view), returnsNormally);
      }
    });

    test('a view outside action.supported_views is rejected', () {
      expect(() => PecFlySession.createSession(config(), view: 'side'), throwsArgumentError);
    });

    test('a rule listing a view the action does not support is rejected', () {
      final c = config();
      pushShort(c)['supported_views'] = ['front', 'side'];
      expect(() => PecFlySession.validateConfig(c), throwsArgumentError);
    });

    test('a misspelled metric in a shipped rule is rejected at creation', () {
      final c = config();
      pushShort(c)['metric'] = 'wrist_rise';
      expect(() => PecFlySession.createSession(c, view: 'front'), throwsArgumentError);
    });

    test('a torso-scaled metric_threshold on a non-projected action is rejected', () {
      final c = loadConfig();
      // elbow_rise_over_torso needs the torso-length estimator the projected pipeline provides.
      ((c['rules'] as Map)['rules'] as Map)['elbow_rise'] = _rule();
      expect(() => PecFlySession.validateConfig(c), throwsArgumentError);
    });

    test('a shoulder-width metric_threshold is accepted on a non-projected action', () {
      // wrist_gap_over_shoulder_width only needs the shoulder-width scale pec-fly already locks, so
      // a legacy (open_close_open) action can carry it — e.g. reverse fly reusing the gap metric.
      final c = loadConfig();
      ((c['rules'] as Map)['rules'] as Map)['open_gap'] = _rule(over: {
        'metric': 'wrist_gap_over_shoulder_width',
        'operator': '>=',
        'threshold': 2.5,
        'supported_views': ['front'],
      });
      expect(() => PecFlySession.validateConfig(c), returnsNormally);
    });

    test('legacy single required_view still works when supported_views is absent', () {
      final c = config();
      (c['action'] as Map).remove('supported_views');
      // With no action.supported_views the only allowed view is required_view (front), so every
      // metric rule must narrow to front too.
      for (final r in ((c['rules'] as Map)['rules'] as Map).values) {
        if (r is Map && r['type'] == 'metric_threshold') r['supported_views'] = ['front'];
      }
      expect(() => PecFlySession.createSession(c, view: 'front'), returnsNormally);
      expect(() => PecFlySession.createSession(c, view: 'left_oblique'), throwsArgumentError);
    });
  });
}
