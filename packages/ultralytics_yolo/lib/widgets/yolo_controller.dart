// Ultralytics 🚀 AGPL-3.0 License - https://ultralytics.com/license

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:ultralytics_yolo/core/yolo_model_resolver.dart';
import 'package:ultralytics_yolo/models/yolo_task.dart';
import 'package:ultralytics_yolo/utils/logger.dart';
import 'package:ultralytics_yolo/yolo_streaming_config.dart';

/// Describes a discoverable camera lens (e.g. ultra-wide, wide, telephoto).
class LensInfo {
  const LensInfo({required this.zoomFactor, required this.label});

  /// Zoom factor used to engage this lens (e.g. `0.5`, `1.0`, `2.0`).
  final double zoomFactor;

  /// Human-readable label such as `Ultra wide camera` or `Telephoto camera`.
  final String label;

  /// Builds a [LensInfo] from the native method-channel response map.
  factory LensInfo.fromMap(Map<dynamic, dynamic> map) {
    final factor = (map['zoomFactor'] as num?)?.toDouble() ?? 1.0;
    final label = (map['label'] as String?) ?? '';
    return LensInfo(zoomFactor: factor, label: label);
  }

  @override
  String toString() => 'LensInfo(zoomFactor: $zoomFactor, label: $label)';
}

/// Controls a [YOLOView] imperatively: thresholds, camera, zoom, streaming.
class YOLOViewController {
  MethodChannel? _methodChannel;
  int? _viewId;
  double _confidenceThreshold = 0.25;
  double _iouThreshold = 0.7;
  int _numItemsThreshold = 30;
  bool _torchEnabled = false;
  // 与原生端默认一致：骨骼线/预测overlay默认关闭（Guiding 禁骨骼线），
  // 复盘页通过 setShowOverlays(true) 显式开启；init 时会把该状态同步到原生端。
  bool _showOverlays = false;
  // 训练录像状态缓存：start/stop 调用与原生 recordingStopped 事件共同维护，
  // 保证同步 getter [isRecording] 在原生安全停止录像后也能及时归位。
  bool _isRecording = false;
  final StreamController<Map<String, dynamic>> _recordingStoppedController =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<Map<String, dynamic>> _wristController =
      StreamController<Map<String, dynamic>>.broadcast();

  final StreamController<double> _zoomController =
      StreamController<double>.broadcast();
  final StreamController<String> _lensController =
      StreamController<String>.broadcast();
  final StreamController<Offset> _focusController =
      StreamController<Offset>.broadcast();

  double get confidenceThreshold => _confidenceThreshold;
  double get iouThreshold => _iouThreshold;
  int get numItemsThreshold => _numItemsThreshold;
  bool get isInitialized => _methodChannel != null && _viewId != null;

  /// Whether the torch (flashlight) is currently enabled, per the last [setTorchMode]/[toggleTorch] call.
  bool get isTorchEnabled => _torchEnabled;

  /// Whether native prediction overlays are shown, per the last [setShowOverlays] call.
  bool get showOverlays => _showOverlays;

  /// 是否正在录制训练视频（仅视频、无音频；麦克风归语音 SDK，插件绝不占用）。
  ///
  /// 同步缓存值：由 [startRecording]/[stopRecording] 及原生 `recordingStopped` 事件维护。
  bool get isRecording => _isRecording;

  /// 录像被原生安全停止/异常中断时的事件流（切摄像头、暂停、出错等）。
  /// 事件字段：`path`（已录文件路径，可能为空）、`reason`（如 `camera_switched`/`camera_paused`/`error`）。
  Stream<Map<String, dynamic>> get recordingStoppedEvents =>
      _recordingStoppedController.stream;

  /// Emits the native zoom factor whenever it changes (e.g. via pinch).
  Stream<double> get zoomEvents => _zoomController.stream;

  /// Emits the label of the currently selected lens whenever it changes.
  Stream<String> get lensEvents => _lensController.stream;

  /// Emits the normalized (0..1) view-relative tap-to-focus point.
  Stream<Offset> get focusEvents => _focusController.stream;

  /// Independent wrist inference and availability events; never pose frames.
  Stream<Map<String, dynamic>> get wristEvents => _wristController.stream;

  YOLOViewController();

  void init(MethodChannel methodChannel, int viewId) {
    _methodChannel = methodChannel;
    _viewId = viewId;
    _invoke('setThresholds', {
      'confidenceThreshold': _confidenceThreshold,
      'iouThreshold': _iouThreshold,
      'numItemsThreshold': _numItemsThreshold,
    });
    // Re-apply state set before the platform view attached, which would otherwise be silently dropped.
    if (!_showOverlays) {
      _invoke('setShowOverlays', {'visible': false});
    }
  }

  Future<T?> _invoke<T>(String method, [Map<String, dynamic>? args]) async {
    final channel = _methodChannel;
    if (channel == null) return null;
    try {
      return await channel.invokeMethod<T>(method, args);
    } catch (e) {
      logInfo('YOLOViewController.$method failed: $e');
      return null;
    }
  }

  Future<void> setConfidenceThreshold(double threshold) async {
    _confidenceThreshold = threshold.clamp(0.0, 1.0);
    await _invoke('setConfidenceThreshold', {
      'threshold': _confidenceThreshold,
    });
  }

  Future<void> setIoUThreshold(double threshold) async {
    _iouThreshold = threshold.clamp(0.0, 1.0);
    await _invoke('setIoUThreshold', {'threshold': _iouThreshold});
  }

  Future<void> setNumItemsThreshold(int numItems) async {
    _numItemsThreshold = numItems.clamp(1, 100);
    await _invoke('setNumItemsThreshold', {'numItems': _numItemsThreshold});
  }

  Future<void> setThresholds({
    double? confidenceThreshold,
    double? iouThreshold,
    int? numItemsThreshold,
  }) async {
    if (confidenceThreshold != null) {
      _confidenceThreshold = confidenceThreshold.clamp(0.0, 1.0);
    }
    if (iouThreshold != null) {
      _iouThreshold = iouThreshold.clamp(0.0, 1.0);
    }
    if (numItemsThreshold != null) {
      _numItemsThreshold = numItemsThreshold.clamp(1, 100);
    }
    await _invoke('setThresholds', {
      'confidenceThreshold': _confidenceThreshold,
      'iouThreshold': _iouThreshold,
      'numItemsThreshold': _numItemsThreshold,
    });
  }

  /// Enables only the independent wrist branch, scoped to the current training set.
  /// Failures propagate so the caller can mark wrist feedback unavailable.
  /// Disabling before attachment is safe; enabling needs an attached view.
  Future<void> setWristInference({
    required bool enabled,
    required int sessionToken,
    required String modelPath,
  }) async {
    final channel = _methodChannel;
    if (channel == null) {
      if (enabled) {
        throw StateError('Wrist inference requires an attached YOLOView');
      }
      return;
    }
    final configuration = <String, dynamic>{
      'enabled': enabled,
      'sessionToken': sessionToken,
      'modelPath': modelPath,
    };
    await channel.invokeMethod<void>('setWristInference', configuration);
  }

  Future<void> switchCamera() => _invoke('switchCamera');

  /// Turns the active camera's torch (flashlight) on or off. The platform returns the actual resulting torch state,
  /// which is cached in [isTorchEnabled] — so the cache stays correct even when the call fails or the active camera
  /// has no torch (e.g. most front cameras). On a swallowed platform error the cached state is left unchanged.
  Future<void> setTorchMode(bool enabled) async {
    final result = await _invoke<bool>('setTorchMode', {'enabled': enabled});
    if (result != null) _torchEnabled = result;
  }

  /// Toggles the torch (flashlight) between on and off. See [setTorchMode] and [isTorchEnabled].
  Future<void> toggleTorch() => setTorchMode(!_torchEnabled);

  /// Resets the cached torch state to off without a platform call. Use after an operation where the platform drops
  /// the torch on its own (e.g. switching the camera input), so [isTorchEnabled] stays in sync.
  void resetTorchState() => _torchEnabled = false;

  Future<void> zoomIn() => _invoke('zoomIn');

  Future<void> zoomOut() => _invoke('zoomOut');

  Future<void> setZoomLevel(double zoomLevel) =>
      _invoke('setZoomLevel', {'zoomLevel': zoomLevel});

  /// Returns the lenses the active device exposes (back camera lens cluster).
  Future<List<LensInfo>> getAvailableLenses() async {
    final result = await _invoke<List<dynamic>>('getAvailableLenses');
    if (result == null) return const <LensInfo>[];
    return result
        .whereType<Map>()
        .map(LensInfo.fromMap)
        .toList(growable: false);
  }

  /// Snaps the active camera to the lens whose native zoom factor is [zoomFactor].
  Future<void> setLens(double zoomFactor) =>
      _invoke('setLens', {'zoomFactor': zoomFactor});

  /// Requests focus + exposure at the view-relative point ([x], [y] in 0..1).
  Future<void> tapToFocus(double x, double y) =>
      _invoke('tapToFocus', {'x': x, 'y': y});

  /// Shows or hides native prediction overlays without changing inference callbacks.
  ///
  /// Safe to call before the view attaches: the value is remembered and applied on initialization.
  Future<void> setShowOverlays(bool visible) {
    _showOverlays = visible;
    return _invoke('setShowOverlays', {'visible': visible});
  }

  /// Captures a still photo from the live preview.
  ///
  /// When [withOverlays] is `true`, the returned JPEG includes the rendered bounding-box overlays composited over the
  /// camera frame.
  Future<Uint8List?> capturePhoto({bool withOverlays = true}) =>
      _invoke<Uint8List>('capturePhoto', {'withOverlays': withOverlays});

  Future<void> switchModel(String modelPath, [YOLOTask? task]) async {
    final channel = _methodChannel;
    if (channel == null || _viewId == null) return;
    final resolvedModel = await YOLOModelResolver.resolve(
      modelPath: modelPath,
      task: task,
    );
    // Call the channel directly (not _invoke) so a native setModel failure propagates: the in-place-switch path in
    // YOLOView relies on this throwing to revert the target and route to onModelError, instead of silently
    // committing the new model and firing onModelLoad as if it succeeded.
    try {
      await channel.invokeMethod<void>('setModel', {
        'modelPath': resolvedModel.modelPath,
        'task': resolvedModel.task.name,
      });
    } catch (e) {
      logInfo('YOLOViewController.setModel failed: $e');
      rethrow;
    }
  }

  Future<void> setStreamingConfig(YOLOStreamingConfig config) =>
      _invoke('setStreamingConfig', {
        'includeDetections': config.includeDetections,
        'includeClassifications': config.includeClassifications,
        'includeProcessingTimeMs': config.includeProcessingTimeMs,
        'includeFps': config.includeFps,
        'includeMasks': config.includeMasks,
        'includePoses': config.includePoses,
        'includeOBB': config.includeOBB,
        'includeOriginalImage': config.includeOriginalImage,
        'maxFPS': config.maxFPS,
        'throttleIntervalMs': config.throttleInterval?.inMilliseconds,
        'inferenceFrequency': config.inferenceFrequency,
        'skipFrames': config.skipFrames,
        'analysisWidth': config.analysisResolution?.width.round(),
        'analysisHeight': config.analysisResolution?.height.round(),
      });

  Future<void> stop() => _invoke('stop');

  Future<void> restartCamera() => _invoke('restartCamera');

  /// Pause the preview. On iOS this snapshots the next frame into the native share-image cache before stopping the
  /// session (so [capturePhoto] after pause returns the frozen frame); on Android it unbinds the camera use-cases
  /// while keeping the predictor alive.
  Future<void> pause() => _invoke('pause');

  /// Resume after [pause]. iOS clears the cached share frame and restarts the session; Android aliases to
  /// `restartCamera()`.
  Future<void> resume() => _invoke('resume');

  Future<Uint8List?> captureFrame() => _invoke<Uint8List>('captureFrame');

  /// 开始录制训练视频到 [filePath]（mp4，仅视频、不录音频——麦克风被语音 SDK 占用）。
  ///
  /// 成功返回 `true`；已在录制中返回 `false`。失败以 [PlatformException] 抛出，
  /// 错误码明确可判：`recording_not_supported`（设备不支持三路 use case，已自动降级回
  /// 识别管线）、`camera_not_ready`、`recording_failed` 等——不会崩溃、不影响识别/计数。
  /// 视图未挂载时抛 [StateError]。录制中切换摄像头/暂停会被原生安全停止并通过
  /// [recordingStoppedEvents] 回报已录文件路径。
  Future<bool> startRecording(String filePath) async {
    final channel = _methodChannel;
    if (channel == null) {
      throw StateError('Recording requires an attached YOLOView');
    }
    if (_isRecording) return false;
    final started = await channel.invokeMethod<bool>('startRecording', {
      'filePath': filePath,
    });
    _isRecording = started == true;
    return _isRecording;
  }

  /// 停止录制，返回实际落盘的文件路径；未在录制或收尾出错时返回 `null`。
  Future<String?> stopRecording() async {
    final channel = _methodChannel;
    if (channel == null) {
      _isRecording = false;
      return null;
    }
    try {
      return await channel.invokeMethod<String>('stopRecording');
    } finally {
      _isRecording = false;
    }
  }

  /// Routes a typed native event (`zoom`/`lens`/`focus`) to the matching stream.
  ///
  /// Called by `YOLOView` from its event-channel listener; safe to invoke from other native bridges that surface the
  /// same typed events.
  void onNativeEvent(Map<dynamic, dynamic> event) {
    final type = event['type'];
    if (type is! String) return;
    switch (type) {
      case 'wristInference':
      case 'wristInferenceStatus':
        if (!_wristController.isClosed) {
          _wristController.add(
            Map<String, dynamic>.fromEntries(
              event.entries
                  .where((entry) => entry.key is String)
                  .map((entry) => MapEntry(entry.key as String, entry.value)),
            ),
          );
        }
        break;
      case 'zoom':
        final value = (event['value'] as num?)?.toDouble();
        if (value != null && !_zoomController.isClosed) {
          _zoomController.add(value);
        }
        break;
      case 'lens':
        final label = event['label'];
        if (label is String && !_lensController.isClosed) {
          _lensController.add(label);
        }
        break;
      case 'focus':
        final x = (event['x'] as num?)?.toDouble();
        final y = (event['y'] as num?)?.toDouble();
        if (x != null && y != null && !_focusController.isClosed) {
          _focusController.add(Offset(x, y));
        }
        break;
      case 'recordingStopped':
        // 原生安全停止录像（切摄像头/暂停/出错）：同步缓存并转发给业务层。
        _isRecording = false;
        if (!_recordingStoppedController.isClosed) {
          _recordingStoppedController.add(
            Map<String, dynamic>.fromEntries(
              event.entries
                  .where((entry) => entry.key is String)
                  .map((entry) => MapEntry(entry.key as String, entry.value)),
            ),
          );
        }
        break;
    }
  }

  /// Releases the broadcast stream controllers owned by this controller.
  void dispose() {
    _zoomController.close();
    _lensController.close();
    _focusController.close();
    _wristController.close();
    _recordingStoppedController.close();
  }
}
