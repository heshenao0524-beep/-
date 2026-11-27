import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_lina/fitness/pose_frame.dart';

void main() {
  test(
    'retains original detection index when earlier candidates are filtered',
    () {
      final valid = {
        'classIndex': 0,
        'confidence': .9,
        'boundingBox': {'left': 0, 'top': 0, 'right': 100, 'bottom': 200},
        'keypoints': [
          for (var i = 0; i < 17; i++) ...[10, 20, .9],
        ],
      };
      final frame = PoseFrameAdapter().fromEvent({
        'captureTimestampNs': 1000000,
        'analysisInputFrameIndex': 1,
        'imageWidth': 640,
        'imageHeight': 480,
        'detections': [
          null,
          {...valid, 'classIndex': 1},
          valid,
        ],
      });
      expect(frame.people.single.detectionIndex, 2);
      expect(PosePerson([], [], .9).detectionIndex, -1);
      expect(frame.toMessage(frame.people.single)['people'], [
        {
          'track_id': 1,
          'confidence': .9,
          'box': {'x1': 0.0, 'y1': 0.0, 'x2': 100.0, 'y2': 200.0},
          'keypoints': {
            'x': List.filled(17, 10.0),
            'y': List.filled(17, 20.0),
            'visible': List.filled(17, .9),
          },
        },
      ]);
    },
  );
}
