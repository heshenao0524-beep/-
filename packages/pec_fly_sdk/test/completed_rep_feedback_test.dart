import 'package:pec_fly_sdk/pec_fly_sdk.dart';
import 'package:test/test.dart';

import 'chest_press_test.dart' show actionConfig, frame;
import 'support/fixtures.dart';

const complete = 'complete_reversal_confirmed';

Map<String, dynamic> snapshot(
  Map<String, dynamic> config,
  Map<String, dynamic> checks, {
  String status = complete,
}) {
  final session = PecFlySession.createSession(config, view: 'front');
  final rep = {'rep_id': 1, 'status': status, 'rules': checks};
  return session.debugSnapshot(
    {'timestamp_sec': 2.0, 'valid': true, 'phase': 'PUSHING'},
    [rep],
    lastRep: rep,
  );
}

void main() {
  test(
    'final corrections include confirmed observations but not live errors or non-failures',
    () {
      final config = actionConfig('seated_chest_press');
      final rules = config['rules']['rules'];
      rules['elbow_rise'].remove('feedback_enabled');
      rules['tempo']['feedback_enabled'] = false;
      final checks = {
        'push_short': {'result': 'FAIL', 'message': '左侧向前推直'},
        'elbow_rise': {'result': 'FAIL', 'message': '右侧手肘放低'},
        'shrug_ratio': {'result': 'UNKNOWN', 'message': '缺少基线'},
        'tempo': {'result': 'FAIL', 'message': '节奏偏快'},
        'shoulder_shrug': {'result': 'DISABLED', 'message': '不适用'},
        'shoulder_tilt': {
          'result': 'UNKNOWN',
          'aux_feedback_ready': true,
          'message': '过程中提醒',
        },
        'bilateral_sync': {'result': 'FAIL', 'message': ''},
      };
      final result = snapshot(config, checks);
      expect(result['events'].single['completed_rep_corrections'], {
        'push_short': '左侧向前推直',
        'elbow_rise': '右侧手肘放低',
        'bilateral_sync': rules['bilateral_sync']['feedback'],
      });
      // elbow_rise is a display-only metric without formal feedback opt-in.
      expect(result['events'].single['coach_rule_results'], {
        'bilateral_sync': 'FAIL',
      });
      final pass = snapshot(config, {
        'bilateral_sync': {'result': 'PASS'},
      });
      expect(pass['events'].single['coach_rule_results'], {
        'bilateral_sync': 'PASS',
      });
      expect(result['events'].single['rules'], checks);
      expect(
        (result['errors'] as List).map((e) => e['code']),
        contains('shoulder_tilt'),
      );
      expect(
        (result['errors'] as List).map((e) => e['code']),
        isNot(contains('push_short')),
      );
      expect(
        (result['errors'] as List).map((e) => e['code']),
        isNot(contains('elbow_rise')),
      );
      expect(
        snapshot(config, checks, status: 'observation_gap')['events'].single,
        isNot(contains('completed_rep_corrections')),
      );
    },
  );

  test(
    'the action master switch gates observations independently of live feedback readiness',
    () {
      final config = actionConfig('seated_chest_press');
      final rules = config['rules']['rules'] as Map;
      for (final entry in rules.entries) {
        if (entry.key != 'push_short') entry.value['enabled'] = false;
      }
      final checks = {
        'push_short': {'result': 'FAIL', 'message': '再推到位'},
      };
      final onlyObservation = snapshot(config, checks)['events'].single;
      expect(onlyObservation['production_error_feedback_enabled'], false);
      expect(onlyObservation['completed_rep_corrections'], {
        'push_short': '再推到位',
      });
      config['rules']['production_error_feedback_enabled'] = false;
      expect(
        snapshot(config, checks)['events'].single['completed_rep_corrections'],
        isEmpty,
      );
    },
  );

  test(
    'formal opt-in rules omitted from live feedback are not re-enabled in the final',
    () {
      final config = actionConfig('seated_chest_press');
      final rules = config['rules']['rules'];
      rules['shoulder_tilt'].remove('feedback_enabled');
      rules['bilateral_sync'].remove('feedback_enabled');
      final result = snapshot(config, {
        'shoulder_tilt': {'result': 'FAIL', 'message': '双肩放平'},
        'bilateral_sync': {'result': 'FAIL', 'message': '双手同步'},
      });
      expect(result['events'].single['completed_rep_corrections'], isEmpty);
      expect(result['errors'], isEmpty);
    },
  );

  test(
    'a confirmed observation without configured wording is still inspectable',
    () {
      final config = actionConfig('seated_chest_press');
      config['rules']['rules']['push_short'].remove('feedback');
      final result = snapshot(config, {
        'push_short': {'result': 'FAIL', 'message': ''},
      });
      expect(result['events'].single['completed_rep_corrections'], {
        'push_short': 'push_short 未达标',
      });
    },
  );

  test(
    'classic range feedback still defaults on; explicitly silenced rules stay off',
    () {
      final config = loadConfig();
      final rules = config['rules']['rules'];
      rules['open_range']['feedback_enabled'] = false;
      final result = snapshot(config, {
        'close_range': {'result': 'FAIL'},
        'open_range': {'result': 'FAIL'},
      });
      expect(result['events'].single['completed_rep_corrections'], {
        'close_range': rules['close_range']['feedback'],
      });
    },
  );

  test(
    'live row retains setup block after the one-shot prompt, then clears when upright',
    () {
      final session = PecFlySession.createSession(
        actionConfig('seated_chest_press'),
        view: 'front',
      );
      final rows = [
        for (var i = 0; i < 200; i++)
          session.update(frame(i, 70, 70, tilt: i < 130 ? 35.0 : 0.0)),
      ];
      final prompts = rows.where(
        (r) => (r['errors'] as List).any((e) => e['code'] == 'setup'),
      );
      expect(prompts, hasLength(1));
      expect(rows[129]['row']['shoulder_setup_blocked'], true);
      expect(rows.last['row'].containsKey('shoulder_setup_blocked'), false);
    },
  );
}
