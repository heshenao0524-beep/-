import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_lina/fitness/pose_frame.dart';
import 'package:flutter_lina/fitness/wrist_frame_matcher.dart';

PoseFrame pose(int index, {int detectionIndex = 2, int? ns, int people = 1}) =>
    PoseFrame(index, ns ?? index * 200000000, index * .2, 640, 480, [
      for (var i = 0; i < people; i++)
        PosePerson(
          [0, 0, 100, 200],
          [],
          .9,
          detectionIndex: detectionIndex + i,
        ),
    ]);
Map<String, dynamic> wrist(
  int index, {
  int token = 7,
  int detectionIndex = 2,
  int? ns,
}) => {
  'type': 'wristInference',
  'sessionToken': token,
  'captureTimestampNs': ns ?? index * 200000000,
  'analysisInputFrameIndex': index,
  'detectionIndex': detectionIndex,
  'modelId': 'p1p2_bn_frozen_seed123_75_fp32',
  'left': [.05, .9, .05],
  'right': [.8, .1, .1],
  'processingMs': 12.5,
};

void main() {
  late Duration now;
  late WristFrameMatcher matcher;
  setUp(() {
    now = Duration.zero;
    matcher = WristFrameMatcher(now: () => now)..reset(7);
  });
  test('matches pose-first using the original detection index', () {
    final frame = pose(1);
    expect(matcher.addPose(frame, frame.people.single), isNull);
    final match = matcher.addWrist(wrist(1));
    expect(match?.frame, same(frame));
    expect(match?.person, same(frame.people.single));
    expect(match?.left, [.05, .9, .05]);
    expect(match?.right, [.8, .1, .1]);
    expect(match?.processingMs, 12.5);
  });
  test('matches wrist-first without borrowing latest pose', () {
    expect(matcher.addWrist(wrist(1)), isNull);
    final frame = pose(1);
    expect(matcher.addPose(frame, frame.people.single)?.frame, same(frame));
  });
  test(
    'only matches the selected person among candidates from the same frame',
    () {
      final frame = pose(1, people: 2);
      final selected = frame.people.last;
      matcher.addPose(frame, selected);
      expect(matcher.addWrist(wrist(1)), isNull);
      final match = matcher.addWrist(wrist(1, detectionIndex: 3));
      expect(match?.frame, same(frame));
      expect(match?.person, same(selected));
      expect(matcher.addWrist(wrist(1, detectionIndex: 3)), isNull);
    },
  );
  test('buffers same-frame candidates before the selected pose arrives', () {
    final frame = pose(1, people: 2);
    expect(matcher.addWrist(wrist(1, detectionIndex: 3)), isNull);
    expect(matcher.addWrist(wrist(1)), isNull);
    expect(
      matcher.addPose(frame, frame.people.first)?.person,
      same(frame.people.first),
    );
  });
  test('rejects different capture time, frame index, or detection index', () {
    for (final bad in [
      wrist(1, ns: 200000001),
      wrist(2),
      wrist(1, detectionIndex: 1),
    ]) {
      final local = WristFrameMatcher(now: () => now)..reset(7);
      final frame = pose(1);
      local.addPose(frame, frame.people.single);
      expect(local.addWrist(bad), isNull);
    }
  });
  test('rejects duplicate poses and wrist samples after consumption', () {
    final frame = pose(1);
    matcher.addPose(frame, frame.people.single);
    expect(matcher.addWrist(wrist(1)), isNotNull);
    expect(matcher.addWrist(wrist(1)), isNull);
    expect(matcher.addPose(frame, frame.people.single), isNull);
  });
  test('rejects backward results even if an older pose was buffered', () {
    final first = pose(1), second = pose(2);
    matcher.addPose(first, first.people.single);
    matcher.addPose(second, second.people.single);
    expect(matcher.addWrist(wrist(2)), isNotNull);
    expect(matcher.addWrist(wrist(1)), isNull);
  });
  test('expires either arrival order after 300ms app monotonic wait', () {
    final frame = pose(1);
    matcher.addPose(frame, frame.people.single);
    now = const Duration(milliseconds: 301);
    expect(matcher.addWrist(wrist(1)), isNull);
    matcher.reset(7);
    matcher.addWrist(wrist(2));
    now = const Duration(milliseconds: 602);
    final second = pose(2);
    expect(matcher.addPose(second, second.people.single), isNull);
  });
  test(
    'accepts exact 300ms wait without comparing sensor timestamp to app clock',
    () {
      final frame = pose(1, ns: 9999999999999);
      matcher.addPose(frame, frame.people.single);
      now = const Duration(milliseconds: 300);
      expect(matcher.addWrist(wrist(1, ns: frame.captureNs)), isNotNull);
    },
  );
  test('evicts oldest entries at fixed capacity in both arrival orders', () {
    final local = WristFrameMatcher(now: () => now, capacity: 2)..reset(7);
    for (var i = 1; i <= 3; i++) {
      final frame = pose(i);
      local.addPose(frame, frame.people.single);
    }
    expect(local.addWrist(wrist(1)), isNull);
    expect(local.addWrist(wrist(3)), isNotNull);
    local.reset(8);
    for (var i = 1; i <= 3; i++) {
      local.addWrist(wrist(i, token: 8));
    }
    final first = pose(1), third = pose(3);
    expect(local.addPose(first, first.people.single), isNull);
    expect(local.addPose(third, third.people.single), isNotNull);
  });
  test(
    'reset rejects late results and clears pending samples and watermarks',
    () {
      final frame = pose(1);
      matcher.addPose(frame, frame.people.single);
      matcher.reset(8);
      expect(matcher.addWrist(wrist(1)), isNull);
      matcher.addPose(frame, frame.people.single);
      expect(matcher.addWrist(wrist(1, token: 8)), isNotNull);
      matcher.reset(null);
      expect(matcher.addWrist(wrist(2, token: 8)), isNull);
    },
  );
  test('unselected, foreign, and unknown-index poses cannot match', () {
    for (final frame in [
      pose(1, people: 2),
      pose(1),
      pose(1, detectionIndex: -1),
    ]) {
      final local = WristFrameMatcher(now: () => now)..reset(7);
      local.addWrist(wrist(1));
      final selected = frame.people.length > 1
          ? null
          : frame.people.single.detectionIndex == 2
          ? PosePerson([], [], .9, detectionIndex: 2)
          : frame.people.first;
      expect(local.addPose(frame, selected), isNull);
    }
    final first = pose(1), second = pose(2);
    matcher.addPose(first, first.people.single);
    matcher.addPose(second, null);
    expect(matcher.addWrist(wrist(1)), isNull);
    expect(matcher.addWrist(wrist(2)), isNull);
  });
  test(
    'missing wrist is unavailable, not a manufactured normal observation',
    () {
      final frame = pose(1);
      matcher.addPose(frame, frame.people.single);
      final match = matcher.addWrist(
        wrist(1)
          ..remove('left')
          ..['right'] = null
          ..['reason'] = 'roi_missing',
      );
      expect(match, isNotNull);
      expect(match?.left, isNull);
      expect(match?.right, isNull);
      expect(match?.reason, 'roi_missing');
    },
  );
  test(
    'rejects malformed metadata and probability vectors without throwing',
    () {
      final mutations = <Map<String, dynamic>>[
        {'sessionToken': 99},
        {'sessionToken': 7.0},
        {'modelId': 'e0_seed42_normal_fp32'},
        {'captureTimestampNs': -1},
        {'analysisInputFrameIndex': 1.0},
        {'detectionIndex': -1},
        {
          'left': [0.1, 0.9],
        },
        {
          'left': [0.1, double.nan, 0.9],
        },
        {
          'right': [0.1, double.infinity, 0.9],
        },
        {
          'left': [-.1, 1.0, .1],
        },
        {
          'left': [1.1, 0, 0],
        },
        {'left': 'normal'},
        {
          'left': [.8, .8, .8],
        },
        {'processingMs': double.nan},
        {'processingMs': -1},
        {'reason': 4},
        {'type': 'wristInferenceStatus'},
      ];
      for (final mutation in mutations) {
        final local = WristFrameMatcher(now: () => now)..reset(7);
        final frame = pose(1);
        local.addPose(frame, frame.people.single);
        expect(
          local.addWrist({...wrist(1), ...mutation}),
          isNull,
          reason: '$mutation',
        );
      }
    },
  );
  test(
    'snapshots score lists so a reused native payload cannot mutate a match',
    () {
      final frame = pose(1), event = wrist(1);
      matcher.addWrist(event);
      (event['left'] as List)[1] = 0.0;
      final match = matcher.addPose(frame, frame.people.single)!;
      expect(match.left, [.05, .9, .05]);
    },
  );
}
