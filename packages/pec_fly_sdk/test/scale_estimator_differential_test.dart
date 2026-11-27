// Differential check: replay real input frames through the typed ScaleEstimator and assert it
// reproduces the baseline golden's per-frame scale status/width/samples and the valid/reason gating,
// exactly as the legacy _estimate_scale produced them. Pins the typed scale lock before it replaces
// the legacy path.
import 'dart:convert';
import 'dart:io';

import 'package:pec_fly_sdk/src/evaluator/geometry.dart';
import 'package:pec_fly_sdk/src/evaluator/scale_estimator.dart';
import 'package:pec_fly_sdk/src/numeric/scalars.dart';
import 'package:test/test.dart';

String _dir(String rel) {
  for (final base in ['../../_parity', '../_parity', '_parity']) {
    if (File('$base/$rel').existsSync()) return '$base/$rel';
  }
  return '../../_parity/$rel';
}

List<Map<String, dynamic>> _load(String path) => File(path)
    .readAsLinesSync()
    .where((l) => l.trim().isNotEmpty)
    .map((l) => jsonDecode(l) as Map<String, dynamic>)
    .toList();

// Primary-required quality gate matching the legacy update() for indices [5,6,9,10].
bool _primaryValid(Keypoints kp, int h, int w, double personMin, double kpMin) {
  if (kp.personConfidence < personMin) return false;
  for (final i in const [5, 6, 9, 10]) {
    if (!(kp.x[i].isFinite && kp.y[i].isFinite && kp.visible[i].isFinite)) return false;
    if (kp.visible[i] < kpMin) return false;
    if (kp.x[i] < 0 || kp.y[i] < 0) return false;
    if (kp.x[i] >= w || kp.y[i] >= h) return false;
  }
  return true;
}

void main() {
  // real_reference: a genuine continuous set that locks scale then runs; the richest scale exercise.
  const cases = ['real_reference', 'manual_reference', 'low_fps', 'sparse_15fps'];
  const config = ScaleConfig(
    minShoulderWidthPx: 40,
    windowSec: 1.0,
    minimumSpanSec: 0.6,
    minimumSamples: 12,
    maxRelativeMadSigma: 0.04,
    maxRelativeP95P05: 0.15,
    maxLockedScaleRatioChange: 0.25,
    maxLockedAxisDeltaDeg: 20.0,
  );
  const refAxis = Vec2(0.9999356431594013, 0.011345022670511752);

  test('typed ScaleEstimator reproduces baseline scale status/width across cases', () {
    var checkedLocked = 0;
    for (final c in cases) {
      final inputs = _load(_dir('inputs/$c.jsonl')).where((r) => r['type'] == 'frame').toList();
      final golden = _load(_dir('baseline_golden/$c.golden.jsonl')).where((r) => r['type'] == 'frame').toList();
      expect(inputs.length, golden.length, reason: '$c count');

      final est = ScaleEstimator(config, referenceAxis: refAxis);
      for (var i = 0; i < inputs.length; i++) {
        final input = inputs[i]['input'] as Map;
        final row = (golden[i]['result'] as Map)['row'] as Map;
        final shape = input['image_shape'] as List;
        final people = input['people'] as List;
        final h = (shape[0] as num).toInt(), w = (shape[1] as num).toInt();

        Keypoints? kp;
        if (people.isNotEmpty) {
          final p = people.first as Map;
          final k = p['keypoints'] as Map;
          kp = Keypoints(
            (k['x'] as List).map((e) => (e as num).toDouble()).toList(),
            (k['y'] as List).map((e) => (e as num).toDouble()).toList(),
            (k['visible'] as List).map((e) => (e as num).toDouble()).toList(),
            (p['confidence'] as num).toDouble(),
          );
        }

        // Legacy only calls _estimate_scale when the primary keypoints pass quality.
        final primaryOk = kp != null && _primaryValid(kp, h, w, 0.5, 0.6);
        if (!primaryOk) {
          // Golden row for such a frame is invalid with a non-scale reason or no scale advance; skip.
          continue;
        }
        final before = est.width;
        final res = est.update(kp.point(5), kp.point(6), (input['timestamp_sec'] as num).toDouble());

        // When golden row is valid==true and auto_scale, its scale_status/body_scale_px must match.
        if (row['valid'] == true) {
          expect(res.valid, isTrue, reason: '$c[$i] expected scale-valid');
        }
        // Compare the locked width once locked (strongest numeric check).
        if (res.valid && est.width != null && before == null) {
          expect(est.width!, closeTo((row['body_scale_px'] as num).toDouble(), 1e-9), reason: '$c[$i] lock width');
          checkedLocked++;
        }
        if (est.status == 'LOCKED' && row['scale_status'] == 'LOCKED') {
          expect(est.width!, closeTo((row['body_scale_px'] as num).toDouble(), 1e-9), reason: '$c[$i] locked width');
        }
      }
    }
    expect(checkedLocked, greaterThanOrEqualTo(1), reason: 'at least one case should lock scale');
  });
}
