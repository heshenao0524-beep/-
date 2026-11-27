import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_lina/fitness/pose_frame.dart';

void main() {
  test(
    'uses capture time, rejects missing or reversed timestamps, resets per set',
    () {
      Map<String, dynamic> event(int ns) => {
        'captureTimestampNs': ns,
        'analysisInputFrameIndex': 3,
        'timestamp': 1,
        'imageWidth': 640,
        'imageHeight': 480,
        'detections': <Map<String, dynamic>>[],
      };
      final adapter = PoseFrameAdapter();
      expect(adapter.fromEvent(event(1000000000)).timestamp, 0);
      final second = adapter.fromEvent(event(1100000000));
      expect(second.timestamp, closeTo(.1, 1e-9));
      expect(second.toMessage(null)['capture_timestamp_ns'], 1100000000);
      expect(() => adapter.fromEvent(event(1100000000)), throwsFormatException);
      expect(() => adapter.fromEvent(event(1090000000)), throwsFormatException);
      expect(
        () =>
            adapter.fromEvent(event(1200000000)..remove('captureTimestampNs')),
        throwsFormatException,
      );
      expect(PoseFrameAdapter().fromEvent(event(1200000000)).timestamp, 0);
    },
  );
}
