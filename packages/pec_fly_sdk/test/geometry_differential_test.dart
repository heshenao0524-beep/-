// Differential check: feed the SAME real keypoints the baseline evaluator processed (from the replay
// corpus) into the typed geometry functions, and assert they reproduce the legacy-computed
// `opening_angles_deg` and `elbow_height_geometry` recorded in the baseline golden, to 1e-9.
// This pins the typed leaf geometry to the shipping behavior before it replaces the legacy path.
import 'dart:convert';
import 'dart:io';

import 'package:pec_fly_sdk/src/evaluator/geometry.dart';
import 'package:test/test.dart';

const _tol = 1e-9;

String _dir(String rel) {
  for (final base in ['../../_parity', '../_parity', '_parity']) {
    if (Directory('$base/$rel').existsSync()) return '$base/$rel';
  }
  // _parity lives at the work-root; resolve relative to this package.
  final root = Directory.current.path.replaceAll('\\', '/');
  for (final up in ['../../_parity', '../../../_parity']) {
    final p = '$root/$up/$rel';
    if (Directory(p).existsSync() || File(p).existsSync()) return p;
  }
  return '../../_parity/$rel';
}

List<Map<String, dynamic>> _load(String path) =>
    File(path).readAsLinesSync().where((l) => l.trim().isNotEmpty).map((l) => jsonDecode(l) as Map<String, dynamic>).toList();

Keypoints _kp(Map<String, dynamic> person) {
  final k = person['keypoints'] as Map;
  return Keypoints(
    (k['x'] as List).map((e) => (e as num).toDouble()).toList(),
    (k['y'] as List).map((e) => (e as num).toDouble()).toList(),
    (k['visible'] as List).map((e) => (e as num).toDouble()).toList(),
    (person['confidence'] as num).toDouble(),
  );
}

void main() {
  // Angle-metric fixtures exercise the live opening-angle geometry and elbow-height geometry.
  const cases = [
    'angle_normal',
    'angle_open_fail_both',
    'angle_open_fail_one',
    'angle_shoulder_tilt',
    'angle_closing_elbow',
  ];

  test('typed opening-angle geometry reproduces baseline opening_angles_deg', () {
    var compared = 0;
    for (final c in cases) {
      final inputs = _load(_dir('inputs/$c.jsonl'));
      final golden = _load(_dir('baseline_golden/$c.golden.jsonl'));
      final frames = inputs.where((r) => r['type'] == 'frame').toList();
      final rows = golden.where((r) => r['type'] == 'frame').toList();
      expect(frames.length, rows.length, reason: '$c frame/row count');
      for (var i = 0; i < frames.length; i++) {
        final row = (rows[i]['result'] as Map)['row'] as Map;
        final expected = row['opening_angles_deg'];
        if (expected == null) continue; // open-range metric path only populates on valid frames
        final people = (frames[i]['input'] as Map)['people'] as List;
        final shape = (frames[i]['input'] as Map)['image_shape'] as List;
        final kp = people.isEmpty ? null : _kp(people.first as Map<String, dynamic>);
        // open_range rule: triplets [[6,5,7],[5,6,8]], confidence_min .5, min segment 12px.
        final got = elbowAngles(
          kp,
          (shape[0] as num).toInt(),
          (shape[1] as num).toInt(),
          personConfMin: 0.5,
          confidenceMin: 0.5,
          minimumSegmentLengthPx: 12.0,
          triplets: const [
            ('left', [6, 5, 7]),
            ('right', [5, 6, 8]),
          ],
        );
        for (final side in ['left', 'right']) {
          final e = (expected as Map)[side];
          final g = got[side];
          if (e == null) {
            expect(g, isNull, reason: '$c[$i].$side expected null');
          } else {
            expect(g, isNotNull, reason: '$c[$i].$side expected $e got null');
            expect(g!, closeTo((e as num).toDouble(), _tol), reason: '$c[$i].$side');
            compared++;
          }
        }
      }
    }
    expect(compared, greaterThan(100), reason: 'should have compared many real angles');
  });

  test('typed elbow-height geometry reproduces baseline elbow_height_geometry', () {
    var compared = 0;
    for (final c in cases) {
      final inputs = _load(_dir('inputs/$c.jsonl'));
      final golden = _load(_dir('baseline_golden/$c.golden.jsonl'));
      final frames = inputs.where((r) => r['type'] == 'frame').toList();
      final rows = golden.where((r) => r['type'] == 'frame').toList();
      for (var i = 0; i < frames.length; i++) {
        final row = (rows[i]['result'] as Map)['row'] as Map;
        final expected = row['elbow_height_geometry'];
        if (expected == null) continue;
        final people = (frames[i]['input'] as Map)['people'] as List;
        final shape = (frames[i]['input'] as Map)['image_shape'] as List;
        final kp = people.isEmpty ? null : _kp(people.first as Map<String, dynamic>);
        // elbow_height_open rule: confidence_min .5, min shoulder 40px, min arm 40px.
        final got = elbowHeightGeometry(
          kp,
          (shape[0] as num).toInt(),
          (shape[1] as num).toInt(),
          personConfMin: 0.5,
          confidenceMin: 0.5,
          minimumShoulderWidthPx: 40.0,
          minimumArmLengthPx: 40.0,
        );
        for (final side in ['left', 'right']) {
          final e = (expected as Map)[side];
          final g = got[side];
          if (e == null) {
            expect(g, isNull, reason: '$c[$i].$side expected null');
          } else {
            expect(g, isNotNull, reason: '$c[$i].$side expected $e got null');
            expect(g!.offsetPx, closeTo((e['offset_px'] as num).toDouble(), _tol), reason: '$c[$i].$side offset');
            expect(g.lengthPx, closeTo((e['length_px'] as num).toDouble(), _tol), reason: '$c[$i].$side length');
            compared++;
          }
        }
      }
    }
    expect(compared, greaterThan(50));
  });
}
