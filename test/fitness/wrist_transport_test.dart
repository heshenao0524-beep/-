import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:ultralytics_yolo/widgets/yolo_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'routes wrist samples and status separately from pose/native zoom',
    () async {
      final controller = YOLOViewController();
      final received = <Map<String, dynamic>>[];
      final subscription = controller.wristEvents.listen(received.add);
      final event = <dynamic, dynamic>{
        'type': 'wristInference',
        'sessionToken': 4,
        'captureTimestampNs': 1000000000,
        'analysisInputFrameIndex': 7,
        'detectionIndex': 2,
        'modelId': 'p1p2_bn_frozen_seed123_75_fp32',
        'left': [.05, .9, .05],
        'right': null,
        'reason': 'right_missing',
        'processingMs': 17.2,
      };
      controller.onNativeEvent(event);
      controller.onNativeEvent({'type': 'zoom', 'value': 2.0});
      controller.onNativeEvent({
        'type': 'wristInferenceStatus',
        'sessionToken': 4,
        'status': 'unavailable',
      });
      await Future<void>.delayed(Duration.zero);
      expect(received, [
        event,
        {
          'type': 'wristInferenceStatus',
          'sessionToken': 4,
          'status': 'unavailable',
        },
      ]);
      await subscription.cancel();
      controller.dispose();
      expect(() => controller.onNativeEvent(event), returnsNormally);
    },
  );

  test(
    'sends wrist configuration with session and model without altering pose control',
    () async {
      const channel = MethodChannel('wrist_transport_test');
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return null;
          });
      final controller = YOLOViewController();
      controller.init(channel, 1);
      await controller.setWristInference(
        enabled: true,
        sessionToken: 8,
        modelPath: 'assets/models/wrist/model.tflite',
      );
      await Future<void>.delayed(Duration.zero);
      await controller.setWristInference(
        enabled: false,
        sessionToken: 9,
        modelPath: 'assets/models/wrist/model.tflite',
      );
      expect(
        calls
            .where((call) => call.method == 'setWristInference')
            .map((call) => call.arguments),
        [
          {
            'enabled': true,
            'sessionToken': 8,
            'modelPath': 'assets/models/wrist/model.tflite',
          },
          {
            'enabled': false,
            'sessionToken': 9,
            'modelPath': 'assets/models/wrist/model.tflite',
          },
        ],
      );
      controller.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    },
  );
  test(
    'enabling without an attached camera fails instead of silently enabling',
    () async {
      final controller = YOLOViewController();
      await expectLater(
        controller.setWristInference(
          enabled: true,
          sessionToken: 8,
          modelPath: 'assets/models/wrist/model.tflite',
        ),
        throwsStateError,
      );
      await controller.setWristInference(
        enabled: false,
        sessionToken: 9,
        modelPath: 'assets/models/wrist/model.tflite',
      );
      controller.dispose();
    },
  );

  test(
    'native wrist failures reach the caller without stopping the pose controller',
    () async {
      const channel = MethodChannel('wrist_transport_failure_test');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'setWristInference') {
              throw PlatformException(code: 'unavailable');
            }
            return null;
          });
      final controller = YOLOViewController()..init(channel, 1);
      await expectLater(
        controller.setWristInference(
          enabled: true,
          sessionToken: 8,
          modelPath: 'assets/models/wrist/model.tflite',
        ),
        throwsA(isA<PlatformException>()),
      );
      expect(controller.isInitialized, isTrue);
      await controller.setConfidenceThreshold(.5);
      controller.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    },
  );
}
