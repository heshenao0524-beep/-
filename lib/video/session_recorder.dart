import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ultralytics_yolo/ultralytics_yolo.dart';

import '../app/app_session.dart';
import '../fitness/pose_frame.dart';
import '../memory/memory_provider.dart';
import '../utils/lina_log.dart';
import 'pose_track.dart';
import 'training_video_store.dart';

/// 一组（或强制暂停后的一段）录像的目标信息。
class _RecordTarget {
  const _RecordTarget({
    required this.sessionId,
    required this.planTitle,
    required this.exerciseCode,
    required this.exerciseName,
    required this.setIndex,
    required this.attempt,
    required this.errors,
  });

  final String sessionId;
  final String? planTitle;
  final String exerciseCode;
  final String exerciseName;
  final int setIndex;
  final int attempt;
  final Map<String, List<int>> Function() errors;
}

/// 训练录像器：guiding 期间录 mp4 + 同名关键点轨迹 JSON，离开 guiding 收尾。
///
/// 隐私红线：video_consent 未开启时 [arm]/[onPoseFrame] 全部空转，
/// 绝不触碰 startRecording。录像失败不影响识别、计数与教练。
///
/// 接线：流程页在进入 guiding 时 [arm]、离开时 [stop]；训练页把相机控制器
/// [attachCamera] 进来，并逐帧喂 [onPoseFrame]。录像在首个姿态帧到达
/// （相机通道已挂载）时真正开始，时间戳用相机采集时钟对齐视频。
class SessionRecorder {
  SessionRecorder({required this.store, bool Function()? videoConsent})
    : _consent = videoConsent ?? (() => MemoryProvider.settings.videoConsent);

  final TrainingVideoStore store;
  final bool Function() _consent;

  _RecordTarget? _target;
  YOLOViewController? _camera;
  StreamSubscription<Map<String, dynamic>>? _cameraSub;
  bool _disposed = false;

  bool _recording = false;
  final _ownerId = AppSession.current?.id ?? '';
  Future<void>? _starting;
  Future<void>? _finishing;
  bool get _allowed => _consent() && _ownerId == (AppSession.current?.id ?? '');
  int _segment = 0;
  String? _videoPath;
  String? _trackPath;
  int? _originNs;
  final List<PoseTrackFrame> _frames = [];

  /// 轨迹抽稀间隔：约 15fps，足够复盘画骨骼，文件不至于过大。
  static const _minFrameIntervalSec = 1.0 / 15;

  /// 是否正在录制（测试与状态提示用）。
  bool get isRecording => _recording;

  /// 进入 guiding：先记目标；授权读取可能在途，首帧与启动前再次检查才允许录像。
  void arm({
    required String sessionId,
    String? planTitle,
    required String exerciseCode,
    required String exerciseName,
    required int setIndex,
    required int attempt,
    required Map<String, List<int>> Function() errors,
  }) {
    if (_disposed) return;
    _target = _RecordTarget(
      sessionId: sessionId,
      planTitle: planTitle,
      exerciseCode: exerciseCode,
      exerciseName: exerciseName,
      setIndex: setIndex,
      attempt: attempt,
      errors: errors,
    );
  }

  /// 训练页挂载相机控制器（每组重建训练页时换新的）。
  void attachCamera(YOLOViewController camera) {
    if (_disposed || identical(_camera, camera)) return;
    final prior = _camera;
    if (prior != null) detachCamera(prior);
    _camera = camera;
    _cameraSub = camera.recordingStoppedEvents.listen(_onNativeStopped);
  }

  /// 训练页销毁：解绑相机。若录像还在进行（异常路径），就地收尾。
  void detachCamera(YOLOViewController camera) {
    if (!identical(_camera, camera)) return;
    _cameraSub?.cancel();
    _cameraSub = null;
    _camera = null;
    if (_recording) {
      _recording = false;
      _finish(camera, stopNative: true);
    }
  }

  /// 逐帧喂姿态。录像未开始时尝试启动（相机通道就绪 + consent 通过才录）；
  /// 录制中把选中训练者的关键点写入轨迹。
  void onPoseFrame(PoseFrame frame, PosePerson? person) {
    if (_disposed) return;
    if (!_allowed) {
      if (_recording) unawaited(stop());
      return;
    }
    if (!_recording) {
      final camera = _camera;
      if (_target != null &&
          _starting == null &&
          _finishing == null &&
          camera != null &&
          camera.isInitialized) {
        _starting = _begin(camera).whenComplete(() => _starting = null);
      }
      return;
    }
    if (person == null) return;
    _originNs ??= frame.captureNs;
    final tSec = (frame.captureNs - _originNs!) / 1e9;
    if (tSec < 0) return;
    if (_frames.isNotEmpty && tSec - _frames.last.tSec < _minFrameIntervalSec) {
      return;
    }
    _frames.add(
      PoseTrackFrame(
        tSec: tSec,
        width: frame.width,
        height: frame.height,
        points: List.of(person.points),
      ),
    );
  }

  Future<void> _begin(YOLOViewController camera) async {
    final target = _target;
    if (target == null || _disposed) return;
    final segment = _segment++;
    try {
      final paths = await store.prepareClipPaths(
        sessionId: target.sessionId,
        exerciseCode: target.exerciseCode,
        setIndex: target.setIndex,
        attempt: target.attempt,
        segment: segment,
      );
      // 目录准备期间可能已离开 guiding / 换了相机 / 撤了授权：放弃本段。
      if (_disposed ||
          !identical(_target, target) ||
          !identical(_camera, camera) ||
          !_allowed) {
        return;
      }
      final started = await camera.startRecording(paths.videoPath);
      if (!started) return;
      _videoPath = paths.videoPath;
      _trackPath = paths.trackPath;
      if (_disposed ||
          !identical(_target, target) ||
          !identical(_camera, camera) ||
          !_allowed) {
        // 启动和离开 guiding 交错，也要等原生确认写完；保留已获授权的内容。
        await _finalize(camera, stopNative: true, target: target);
        return;
      }
      _originNs = null;
      _frames.clear();
      _recording = true;
      linaLog('video', '开始录像：${target.exerciseCode} 第${target.setIndex + 1}组');
    } catch (e) {
      // 设备不支持 / 相机未就绪等：不录像，训练照常。
      linaLog('video', '录像启动失败（不影响训练）：$e');
    }
  }

  /// 原生安全停止（切摄像头 / 相机暂停 / 出错）：收尾当前片段；
  /// 仍在 guiding 时下一帧姿态会自动开新片段。
  void _onNativeStopped(Map<String, dynamic> event) {
    if (!_recording) return;
    final path = event['path'];
    if (path is String && path.isNotEmpty && path != _videoPath) return;
    _recording = false;
    final camera = _camera;
    if (camera != null && path == _videoPath && path != null) {
      _finish(camera, stopNative: false);
    }
  }

  void _finish(
    YOLOViewController camera, {
    required bool stopNative,
    _RecordTarget? target,
  }) {
    _finishing = _finalize(
      camera,
      stopNative: stopNative,
      target: target,
    ).whenComplete(() => _finishing = null);
  }

  /// 幂等且可以等待：即使相机解绑或上一个 stop 已先触发，仍等最后一段登记。
  Future<void> stop() async {
    final target = _target;
    _target = null;
    if (_recording) {
      _recording = false;
      final camera = _camera;
      if (camera != null) _finish(camera, stopNative: true, target: target);
    }
    await Future.wait<void>([?_starting, ?_finishing]);
  }

  /// 写轨迹 JSON + 登记片段。视频文件不存在或为空时不登记（没录上就不留痕）。
  Future<void> _finalize(
    YOLOViewController camera, {
    required bool stopNative,
    _RecordTarget? target,
  }) async {
    target ??= _target;
    final videoPath = _videoPath;
    final trackPath = _trackPath;
    final frames = List.of(_frames);
    // 错误记录在任何 await 之前同步快照：流程页收尾后马上会清空组内错误。
    final errors = <String, List<int>>{};
    try {
      for (final e in (target?.errors() ?? const {}).entries) {
        errors[e.key] = List.of(e.value);
      }
    } catch (_) {}
    _videoPath = null;
    _trackPath = null;
    _originNs = null;
    _frames.clear();
    if (videoPath == null || trackPath == null) return;
    try {
      String? actualPath;
      if (stopNative) {
        try {
          actualPath = await camera.stopRecording();
        } catch (_) {
          // 没有收到原生落盘确认，勿将可能不完整的文件登记/上传。
        }
      }
      if (stopNative && (actualPath == null || actualPath.isEmpty)) return;
      final file = File(actualPath ?? videoPath);
      if (!await file.exists() || await file.length() == 0) return;
      final track = PoseTrack(
        exerciseCode: target?.exerciseCode ?? '',
        exerciseName: target?.exerciseName ?? '',
        setIndex: target?.setIndex ?? 0,
        frames: frames,
      );
      try {
        await File(
          trackPath,
        ).writeAsString(jsonEncode(track.toJson()), flush: true);
      } catch (_) {
        linaLog('video', '轨迹未保存，仅保留训练画面');
      }
      final now = DateTime.now();
      await store.addClip(
        TrainingClip(
          id: '${now.microsecondsSinceEpoch}_${target?.setIndex ?? 0}_$_segment',
          sessionId: target?.sessionId ?? '',
          planTitle: target?.planTitle,
          ownerId: _ownerId,
          exerciseCode: target?.exerciseCode ?? '',
          exerciseName: target?.exerciseName ?? '',
          setIndex: target?.setIndex ?? 0,
          videoPath: file.path,
          trackPath: trackPath,
          createdAt: now,
          errors: errors,
        ),
      );
      linaLog('video', '录像收尾：${file.path}（${frames.length} 帧轨迹）');
    } catch (e) {
      linaLog('video', '录像收尾失败（不影响训练）：$e');
    }
  }

  /// 页面销毁：停录收尾、解除订阅。
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await stop();
    _cameraSub?.cancel();
    _cameraSub = null;
    _camera = null;
  }
}
