import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_lina/video/pose_track.dart';

PoseTrackFrame _frame(double t) => PoseTrackFrame(
  tSec: t,
  width: 480,
  height: 360,
  points: List.generate(51, (i) => i.toDouble()),
);

void main() {
  group('PoseTrack 序列化', () {
    test('toJson/fromJson 往返一致', () {
      final track = PoseTrack(
        exerciseCode: 'pec_fly',
        exerciseName: '蝴蝶机夹胸',
        setIndex: 2,
        frames: [_frame(0), _frame(0.1), _frame(0.2)],
      );
      final decoded = PoseTrack.fromJson(
        jsonDecode(jsonEncode(track.toJson())),
      );
      expect(decoded, isNotNull);
      expect(decoded!.exerciseCode, 'pec_fly');
      expect(decoded.exerciseName, '蝴蝶机夹胸');
      expect(decoded.setIndex, 2);
      expect(decoded.frames.length, 3);
      expect(decoded.frames[1].tSec, 0.1);
      expect(decoded.frames[1].width, 480);
      expect(decoded.frames[1].height, 360);
      expect(decoded.frames[1].points, track.frames[1].points);
    });

    test('损坏的 JSON 返回 null，不抛异常', () {
      expect(PoseTrack.fromJson(null), isNull);
      expect(PoseTrack.fromJson({'frames': []}), isNull);
      expect(
        PoseTrack.fromJson({'exercise_code': 'x', 'frames': 'oops'}),
        isNull,
      );
      expect(PoseTrackFrame.fromJson({'t': 0, 'w': 0, 'h': 360, 'p': []}), isNull);
    });

    test('坏帧被跳过，好帧保留', () {
      final json = {
        'exercise_code': 'x',
        'frames': [
          _frame(0).toJson(),
          {'t': 'bad'},
          _frame(0.2).toJson(),
        ],
      };
      final track = PoseTrack.fromJson(jsonDecode(jsonEncode(json)));
      expect(track!.frames.length, 2);
    });
  });

  group('PoseTrack.frameAt 按播放进度取帧', () {
    final track = PoseTrack(
      exerciseCode: 'x',
      exerciseName: '',
      setIndex: 0,
      frames: [_frame(0.5), _frame(1.0), _frame(1.5), _frame(2.0)],
    );

    test('空轨迹返回 null', () {
      const empty = PoseTrack(
        exerciseCode: 'x',
        exerciseName: '',
        setIndex: 0,
        frames: [],
      );
      expect(empty.frameAt(1), isNull);
    });

    test('取不晚于播放位置的最近一帧', () {
      expect(track.frameAt(1.2)!.tSec, 1.0);
      expect(track.frameAt(1.5)!.tSec, 1.5);
      expect(track.frameAt(2.0)!.tSec, 2.0);
    });

    test('首帧之前取首帧；超出末帧容差后不画', () {
      expect(track.frameAt(0.1)!.tSec, 0.5);
      expect(track.frameAt(2.5)!.tSec, 2.0);
      expect(track.frameAt(3.5), isNull);
    });
  });

  group('错误关节高亮选择', () {
    test('中文错误说法映射到规则关节（耸肩）', () {
      final joints = jointsForRecordedErrors(['耸肩']);
      expect(
        joints,
        containsAll([
          'left_shoulder',
          'right_shoulder',
          'left_hip',
          'right_hip',
          'left_ear',
          'right_ear',
        ]),
      );
      expect(joints.contains('left_wrist'), isFalse);
    });

    test('双肩不平只亮肩髋，不带耳', () {
      final joints = jointsForRecordedErrors(['双肩不平']);
      expect(joints, {'left_shoulder', 'right_shoulder', 'left_hip', 'right_hip'});
    });

    test('塌腕来自腕部模型，亮双腕', () {
      expect(jointsForRecordedErrors(['塌腕']), {'left_wrist', 'right_wrist'});
    });

    test('规则 ID 直通（tempo → 双腕）', () {
      expect(jointsForRecordedErrors(['tempo']), {'left_wrist', 'right_wrist'});
    });

    test('多条错误取并集', () {
      final joints = jointsForRecordedErrors(['节奏太快', '手肘高度不对']);
      expect(
        joints,
        containsAll(['left_wrist', 'right_wrist', 'left_elbow', 'right_elbow']),
      );
    });

    test('未知错误不臆造关节', () {
      expect(jointsForRecordedErrors(['随便什么错误']), isEmpty);
    });

    test('外部覆盖映射优先', () {
      final joints = jointsForRecordedErrors(
        ['custom_rule'],
        overrides: {
          'custom_rule': ['nose'],
        },
      );
      expect(joints, {'nose'});
    });
  });

  test('骨骼连线的关节名都在 COCO-17 里', () {
    for (final (a, b) in kSkeletonEdges) {
      expect(kCocoJointIndex.containsKey(a), isTrue, reason: a);
      expect(kCocoJointIndex.containsKey(b), isTrue, reason: b);
    }
    expect(kCocoJointNames.length, 17);
  });
}