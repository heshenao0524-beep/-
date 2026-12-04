import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_lina/fitness/pose_frame.dart';
import 'package:flutter_lina/video/pose_track.dart';
import 'package:flutter_lina/video/session_recorder.dart';
import 'package:flutter_lina/video/training_video_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ultralytics_yolo/ultralytics_yolo.dart';

/// 假相机控制器：不碰平台通道，startRecording 真的落一个占位文件。
class _FakeCamera extends YOLOViewController {
  final List<String> startedPaths = [];
  int stopCalls = 0;
  Completer<void>? stopGate;
  bool _rec = false;
  final _stopped = StreamController<Map<String, dynamic>>.broadcast();

  @override
  bool get isInitialized => true;

  @override
  bool get isRecording => _rec;

  @override
  Future<bool> startRecording(String filePath) async {
    startedPaths.add(filePath);
    await File(filePath).writeAsBytes([1, 2, 3]);
    _rec = true;
    return true;
  }

  @override
  Future<String?> stopRecording() async {
    stopCalls++;
    await stopGate?.future;
    _rec = false;
    return startedPaths.isEmpty ? null : startedPaths.last;
  }

  @override
  Stream<Map<String, dynamic>> get recordingStoppedEvents => _stopped.stream;

  void emitNativeStopped() {
    _rec = false;
    _stopped.add({
      'path': startedPaths.isEmpty ? '' : startedPaths.last,
      'reason': 'camera_paused',
    });
  }

  Future<void> close() => _stopped.close();
}

PoseFrame _pose(int captureNs, {bool withPerson = true}) => PoseFrame(
  0,
  captureNs,
  captureNs / 1e9,
  480,
  360,
  withPerson
      ? [
          PosePerson(
            const [0, 0, 100, 200],
            List.generate(51, (i) => (i % 3 == 2) ? 0.9 : i.toDouble()),
            0.9,
          ),
        ]
      : const [],
);

/// 等录像器内部的异步启动/收尾跑完。
Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 20));

// File flush/rename can exceed 20ms under a parallel full-suite build. Wait for
// the actual registered clip (bounded); keep the exact count/path assertions.
Future<void> _waitUntil(FutureOr<bool> Function() done) async {
  final elapsed = Stopwatch()..start();
  while (!await done()) {
    if (elapsed.elapsed > const Duration(seconds: 3)) fail('录像状态未在时限内到达');
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

void main() {
  late Directory temp;
  late TrainingVideoStore store;
  late _FakeCamera camera;
  late Map<String, List<int>> errors;
  bool consent = false;
  late SessionRecorder recorder;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('lina_recorder_test');
    store = TrainingVideoStore(rootDirectory: () async => temp);
    camera = _FakeCamera();
    errors = {};
    consent = false;
    recorder = SessionRecorder(store: store, videoConsent: () => consent);
  });

  tearDown(() async {
    await recorder.dispose();
    await camera.close();
    await temp.delete(recursive: true);
  });

  void arm() => recorder.arm(
    sessionId: 's1',
    exerciseCode: 'pec_fly',
    exerciseName: '蝴蝶机夹胸',
    setIndex: 0,
    attempt: 0,
    errors: () => errors,
  );

  group('consent 闸门', () {
    test('未同意时绝不启动录像，也不留任何登记', () async {
      consent = false;
      arm();
      recorder.attachCamera(camera);
      recorder.onPoseFrame(_pose(1000000000), _pose(1000000000).people.first);
      await _settle();
      expect(camera.startedPaths, isEmpty);
      expect(recorder.isRecording, isFalse);
      await recorder.stop();
      expect(await store.loadClips(), isEmpty);
    });

    test('同意后启动录像，轨迹与视频同名落盘并登记', () async {
      consent = true;
      errors['耸肩'] = [3, 5];
      arm();
      recorder.attachCamera(camera);
      recorder.onPoseFrame(_pose(1000000000), _pose(1000000000).people.first);
      await _settle();
      expect(camera.startedPaths.length, 1);
      expect(recorder.isRecording, isTrue);

      // 喂三帧：0ms / 30ms（抽稀跳过）/ 100ms。
      final person = _pose(0).people.first;
      recorder.onPoseFrame(_pose(1000000000), person);
      recorder.onPoseFrame(_pose(1030000000), person);
      recorder.onPoseFrame(_pose(1100000000), person);
      await recorder.stop();
      expect(camera.stopCalls, 1);

      final clips = await store.loadClips();
      expect(clips.length, 1);
      final clip = clips.single;
      expect(clip.exerciseCode, 'pec_fly');
      expect(clip.setIndex, 0);
      expect(clip.uploaded, isFalse);
      expect(clip.errors, {
        '耸肩': [3, 5],
      });
      expect(clip.videoPath, endsWith('.mp4'));
      expect(clip.videoPath, contains('s1/pec_fly/'));
      expect(await File(clip.videoPath).exists(), isTrue);

      final track = PoseTrack.fromJson(
        jsonDecode(await File(clip.trackPath).readAsString()),
      );
      expect(track, isNotNull);
      expect(track!.frames.length, 2);
      expect(track.frames.first.tSec, 0);
      expect(track.frames.last.tSec, closeTo(0.1, 1e-9));
      expect(clip.trackPath, clip.videoPath.replaceAll('.mp4', '.json'));
    });

    test('错误记录在收尾后清空也不影响已登记片段（同步快照）', () async {
      consent = true;
      errors['双肩不平'] = [2];
      arm();
      recorder.attachCamera(camera);
      recorder.onPoseFrame(_pose(1000000000), _pose(0).people.first);
      await _settle();
      final pending = recorder.stop();
      errors.clear(); // 流程页收尾后立刻清空组内错误。
      await pending;
      final clips = await store.loadClips();
      expect(clips.single.errors, {
        '双肩不平': [2],
      });
    });

    test('录制中撤下授权：已开的这段正常收尾，不再开新段', () async {
      consent = true;
      arm();
      recorder.attachCamera(camera);
      recorder.onPoseFrame(_pose(1000000000), _pose(0).people.first);
      await _settle();
      expect(recorder.isRecording, isTrue);
      consent = false;
      await recorder.stop();
      recorder.onPoseFrame(_pose(2000000000), _pose(0).people.first);
      await _settle();
      expect(camera.startedPaths.length, 1);
    });
  });

  group('生命周期', () {
    test('没 arm 时喂帧不录像', () async {
      consent = true;
      recorder.attachCamera(camera);
      recorder.onPoseFrame(_pose(1000000000), _pose(0).people.first);
      await _settle();
      expect(camera.startedPaths, isEmpty);
    });

    test('无人帧不写轨迹，但录像照常进行', () async {
      consent = true;
      arm();
      recorder.attachCamera(camera);
      recorder.onPoseFrame(_pose(1000000000), null);
      await _settle();
      expect(recorder.isRecording, isTrue);
      recorder.onPoseFrame(_pose(1100000000), null);
      await recorder.stop();
      final clip = (await store.loadClips()).single;
      final track = PoseTrack.fromJson(
        jsonDecode(await File(clip.trackPath).readAsString()),
      );
      expect(track!.frames, isEmpty);
    });

    test('原生安全停止：当前片段收尾，仍在 guiding 时下一帧开新片段', () async {
      consent = true;
      arm();
      recorder.attachCamera(camera);
      recorder.onPoseFrame(_pose(1000000000), _pose(0).people.first);
      await _waitUntil(() => recorder.isRecording);
      camera.emitNativeStopped();
      await _waitUntil(() async => (await store.loadClips()).isNotEmpty);
      expect(recorder.isRecording, isFalse);
      expect((await store.loadClips()).length, 1);

      recorder.onPoseFrame(_pose(3000000000), _pose(0).people.first);
      await _waitUntil(() => recorder.isRecording);
      expect(camera.startedPaths.length, 2);
      expect(camera.startedPaths[0], isNot(camera.startedPaths[1]));
      await recorder.stop();
      expect((await store.loadClips()).length, 2);
    });

    test('最后一段解绑与完成交错，完成等待落盘；同一组重新进入不会覆盖', () async {
      consent = true;
      arm();
      recorder.attachCamera(camera);
      recorder.onPoseFrame(_pose(0), null);
      await _settle();
      camera.stopGate = Completer<void>();
      recorder.detachCamera(camera);
      var flushed = false;
      final finished = recorder.stop().then((_) => flushed = true);
      await _settle();
      expect(flushed, isFalse);
      camera.stopGate!.complete();
      await finished;
      arm();
      recorder.attachCamera(camera);
      recorder.onPoseFrame(_pose(10), null);
      await _settle();
      await recorder.stop();
      final plan = TrainingVideoPlan.group(await store.loadClips()).single;
      expect(plan.clips.map((c) => c.videoPath).toSet().length, 2);
    });

    test('stop 幂等：没在录像时为空操作', () async {
      await recorder.stop();
      await recorder.stop();
      expect(camera.stopCalls, 0);
      expect(await store.loadClips(), isEmpty);
    });
  });
}
