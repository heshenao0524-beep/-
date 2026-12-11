import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kDebugMode;
import 'package:flutter/material.dart';

import '../../app/lumi_design.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:ultralytics_yolo/ultralytics_yolo.dart';

import '../../app/app_session.dart';
import '../../coach/coach_context.dart';
import '../../coach/coach_link.dart';
import '../../utils/lina_log.dart';
import '../../coach/coach_runtime.dart';
import '../../coach/rep_counter_offset.dart';
import '../../coach/training_state.dart';
import '../../coach/training_state_machine.dart';
import '../../fitness/fitness_action.dart';
import '../../fitness/fitness_worker.dart';
import '../../fitness/pose_frame.dart';
import '../../fitness/rep_feedback.dart';
import '../../fitness/wrist_feedback_gate.dart';
import '../../fitness/wrist_frame_matcher.dart';
import '../../memory/memory_models.dart';
import '../../memory/memory_provider.dart';
import '../../memory/memory_service.dart';
import '../../models/exercise.dart';
import '../../video/session_recorder.dart';
import 'rule_tuning_dialog.dart';

/// 本地姿态模型；规则中的像素量使用原生正立分析图像坐标。
const String kPoseModel640 = 'assets/models/yolo26n-pose-640.tflite';
const _wristPilot = bool.fromEnvironment(
  'WRIST_FEEDBACK_PILOT',
  defaultValue: true,
);
const _wristPilotActions = {
  'seated_chest_press',
  'incline_chest_press',
  'flat_chest_press',
  'seated_shoulder_press',
};
const _wristModelPath = 'assets/models/wrist/seed123-75.tflite';

/// 流程页对训练页的遥控：暂停和恢复识别。
///
/// 暂停时停止向识别器喂帧，已经数到的次数保留；恢复后，暂停瞬间正在做的那一次
/// 动作作废（它是不完整的），从下一次开始数，次数在原来的基础上累加。
class EmbeddedSetController {
  void Function()? _pause;
  void Function()? _resume;
  void Function(String reason)? _stop;
  bool Function()? _isPaused;

  /// 训练页把自己的暂停、恢复、停止挂上来。
  void attach({
    required void Function() pause,
    required void Function() resume,
    required void Function(String reason) stop,
    required bool Function() isPaused,
  }) {
    _pause = pause;
    _resume = resume;
    _stop = stop;
    _isPaused = isPaused;
  }

  bool get isPaused => _isPaused?.call() ?? false;
  void pause() => _pause?.call();
  void resume() => _resume?.call();

  /// 主动停止这一组（用户结束本组等），原因会回报给流程页。
  void stop(String reason) => _stop?.call(reason);
}

/// 流程页传给训练页的嵌入参数。
class EmbeddedSet {
  const EmbeddedSet({
    required this.runtime,
    required this.onCount,
    required this.onSetStopped,
    required this.onStatus,
    this.onStarted,
    this.onAway,
    this.onAwayTooLong,
    this.autoStart = true,
    this.targetReps = 12,
    this.startFromRep = 0,
    this.controller,
    this.recorder,
  });

  /// 从第几次接着数。强制暂停后“再试”会从暂停的次数继续，而不是从 0。
  final int startFromRep;

  /// 流程页用它暂停、恢复识别。没有就不能暂停。
  final EmbeddedSetController? controller;

  /// 流程页持有的训练录像器：这里只交出相机控制器和姿态帧，
  /// 录不录、何时录由录像器按 consent 与流程状态决定。
  final SessionRecorder? recorder;

  /// 流程页持有的教练运行时；训练页只往里喂帧，不创建不销毁。
  final CoachRuntime? Function() runtime;

  /// 次数变化。
  final void Function(int reps) onCount;

  /// 一组被停止（用户点结束、做不动、丢失训练者等），带原因。
  final void Function(String reason, int reps) onSetStopped;

  /// 状态文字（“未检测到人”等），用于流程页的状态条。
  final void Function(String status, bool ok) onStatus;

  /// 这一组真的开始数了（识别器已启动）。
  final void Function()? onStarted;

  /// 他离开画面（true）或回来了（false）。这一组不结束。
  final void Function(bool away)? onAway;

  /// 离开太久（15 秒）：页面强制暂停这一组，等他回来点“再试”继续。
  final void Function()? onAwayTooLong;

  /// 选定训练者后自动开始：倒计时结束进入 guiding 后，认出人就开数，不需要点按钮。
  final bool autoStart;
  final int targetReps;
}

enum _SetPhase { idle, preparing, running, stopping }

/// 动作计数页：相机实时识别姿态，SDK 逐帧评价，实时反馈 + 计数。
/// 已从旧的角度滞回状态机切换到 pec_fly_sdk 完整规则引擎。
class ExerciseCounterScreen extends StatefulWidget {
  const ExerciseCounterScreen({
    super.key,
    required this.exercise,
    this.modelPath = kPoseModel640,
    this.startWorker = FitnessWorker.start,
    this.startCoach = CoachRuntime.start,
    this.embedded,
  });

  final Exercise exercise;
  final String modelPath;

  /// 创建教练运行时。默认连真实服务和麦克风；页面测试传入空实现，
  /// 避免在没有原生插件的环境里碰录音和网络。返回 null 表示教练不可用。
  final CoachStarter startCoach;

  /// 嵌入模式：由 AI 实时训练流程页承载。页面自己的顶栏、底栏和信息面板隐藏，
  /// 开始、结束、教练会话都由流程页控制，识别与计数逻辑不变。null 为独立使用。
  final EmbeddedSet? embedded;
  final Future<FitnessWorker> Function(Map<String, dynamic>) startWorker;

  @override
  State<ExerciseCounterScreen> createState() => _ExerciseCounterScreenState();
}

class _ExerciseCounterScreenState extends State<ExerciseCounterScreen>
    with WidgetsBindingObserver {
  // ─── SDK worker & 状态 ─────────────────────────────────────────────
  FitnessWorker? _worker;
  FitnessAction? _action;
  PoseFrameAdapter _adapter = PoseFrameAdapter();
  PoseFrame? _latestFrame;
  PosePerson? _selectedPerson;
  TrainerLock? _lock;
  Map<String, dynamic>? _result; // SDK 最新帧结果
  Future<void>? _inflight; // 正在处理的帧
  bool _trialRules = false;
  bool _front = true;
  IOSink? _sink;
  File? _log;
  String? _logError;
  int _elapsedSeconds = 0;

  _SetPhase _phase = _SetPhase.idle;
  bool get _running => _phase == _SetPhase.running;
  bool get _starting => _phase == _SetPhase.preparing;
  bool get _stopping => _phase == _SetPhase.stopping;
  bool _exitRequested = false;
  int _generation = 0; // 用于取消过期的异步操作
  PosePerson? _candidate; // 上一帧的自动选定候选（框最大者），用于帧间防抖
  int _candidateStableFrames = 0; // 候选连续保持为同一人的帧数

  String _status = '正在加载配置…';
  int _received = 0; // 收到的帧数
  int _processed = 0; // SDK 处理完的帧数
  int _dropped = 0; // worker 忙时丢弃的帧数

  /// 识别进程连续超时的帧数。识别状态（计数、参照）都在 worker 里，重建会丢掉这一组，
  /// 所以不做静默重启：连续超时达到 [maxWorkerTimeouts] 就把这一组按故障结束并告诉用户。
  int _workerTimeouts = 0;
  static const maxWorkerTimeouts = 3;

  // ─── UI 状态 ───────────────────────────────────────────────────────
  final YOLOViewController _controller = YOLOViewController();
  final ValueNotifier<int> _countVN = ValueNotifier<int>(0);
  final ValueNotifier<double> _fpsVN = ValueNotifier<double>(0);
  final ValueNotifier<int> _gaugeVN = ValueNotifier<int>(0);
  final ValueNotifier<int> _tickVN = ValueNotifier<int>(0);
  final _correction = ValueNotifier<RepCorrection>(const RepCorrection());
  late final _repFeedback = RepFeedback(
    _publishRepCorrection,
    onWristSample: (sample) => _coach?.onWristObservation(sample) ?? false,
  );
  final ScrollController _informationScrollController = ScrollController();

  Timer? _ticker;
  DateTime _startTime = DateTime.now();
  int _lastResultMs = 0;
  int _lastFpsPublishMs = 0;
  double _fpsEmaMs = 0;
  int _lastPaint = 0;
  final _wristMatcher = WristFrameMatcher();
  final _wristGate = WristFeedbackGate();

  /// AI 教练运行时；创建失败时为 null，计数和纠错照常。
  CoachRuntime? _ownCoach;

  /// 暂停识别：true 时不向识别器喂帧，也不触发“丢失训练者”。
  bool _recognitionPaused = false;

  /// 暂停、恢复、续做的计数换算。独立使用时起始为 0，行为与原来一致。
  RepCounterOffset _counter = RepCounterOffset();
  Future<void>? _coachStarting;
  bool _disposed = false;

  /// 嵌入时用流程页持有的运行时；独立使用时用自己创建的。
  CoachRuntime? get _coach => widget.embedded?.runtime() ?? _ownCoach;
  final ValueNotifier<CoachLink> _coachLink = ValueNotifier(CoachLink.idle);
  static const _defaultTargetReps = 12;
  static const _defaultTotalSets = 3;
  final _wristStatus = ValueNotifier<String>('');
  StreamSubscription<Map<String, dynamic>>? _wristSubscription;
  Timer? _wristExpiry;
  int _nextWristToken = 0;
  int? _wristToken;
  bool _wristUnavailable = false;
  WristFeedbackUpdate? _wristUpdate;

  bool get _supportsWristPilot =>
      _wristPilot &&
      defaultTargetPlatform == TargetPlatform.android &&
      _wristPilotActions.contains(_action?.id);

  /// 提示用的机位名；后飞鸟是背面机位，其余动作为正面。
  String get _viewHint =>
      _action?.action['required_view'] == 'back' ? '背面' : '正面';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final emb = widget.embedded;
    if (emb != null) {
      _counter = RepCounterOffset(startFrom: emb.startFromRep);
      emb.controller?.attach(
        pause: _pauseRecognition,
        resume: _resumeRecognition,
        stop: (r) {
          if (_running) unawaited(_stop(r));
        },
        isPaused: () => _recognitionPaused,
      );
    }
    if (_wristPilot && defaultTargetPlatform == TargetPlatform.android) {
      _wristSubscription = _controller.wristEvents.listen(_onWristEvent);
    }
    _startTime = DateTime.now();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_running) {
        _elapsedSeconds = DateTime.now().difference(_startTime).inSeconds;
      }
      _tickVN.value++;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // 实时指导禁止渲染骨骼线/预测 overlay（工程文档 §3.2）。显式关闭，
      // 平台视图 attach 时控制器会再同步一次，这里先设好保证任何时机都不画。
      _controller.setShowOverlays(false);
      _controller.setNumItemsThreshold(5);
      // 录像器接管相机控制器（consent 未开启时录像器不会碰录像接口）。
      widget.embedded?.recorder?.attachCamera(_controller);
      unawaited(_loadAction());
    });
  }

  /// 根据 exercise.code 加载对应动作配置，未登记动作禁止开始评价。
  Future<void> _loadAction() async {
    try {
      // exercise.code → SDK action_id 映射（后台规则已下线，全走本地三件套）
      final actionId = await FitnessAction.idForExerciseCode(
        widget.exercise.code,
      );
      if (!mounted || _exitRequested) return;
      if (actionId == null) {
        setState(() => _status = '暂不支持此动作的评价（编码：${widget.exercise.code}）');
        return;
      }
      final action = await FitnessAction.load(actionId);
      if (!mounted || _exitRequested) return;
      setState(() {
        _action = action;
        _status = '站进画面里，我会自动认出是你';
      });
    } catch (e) {
      if (!mounted || _exitRequested) return;
      setState(() => _status = '配置加载失败：$e');
    }
  }

  /// 边界框面积（框越大通常越靠近相机，就是当前要训练的人）。
  static double _boxArea(PosePerson p) =>
      (p.box[2] - p.box[0]).abs() * (p.box[3] - p.box[1]).abs();

  /// 从一帧里挑出要自动锁定的候选训练者：边界框面积最大的人。
  /// 单人时就是那个人；多人时取框最大者（最靠近相机的主训练者）。
  /// 画面无人时返回 null。
  static PosePerson? _largestPerson(PoseFrame frame) {
    if (frame.people.isEmpty) return null;
    var best = frame.people.first;
    var bestArea = _boxArea(best);
    for (final p in frame.people.skip(1)) {
      final area = _boxArea(p);
      if (area > bestArea) {
        best = p;
        bestArea = area;
      }
    }
    return best;
  }

  /// YOLOView 的 onStreamingData 回调：原始事件（含 captureTimestampNs）
  void _onStreamingData(Map<String, dynamic> event) {
    if (_exitRequested || _action == null || event['detections'] == null) {
      return;
    }

    // ── 帧适配 + FPS 计算 ──────────────────────────────────────────
    PoseFrame frame;
    try {
      frame = _adapter.fromEvent(event);
    } catch (e) {
      if (_running) unawaited(_stop('invalid_capture_metadata'));
      if (mounted && !_status.startsWith('帧数据不可用')) {
        setState(() => _status = '帧数据不可用：$e');
      }
      return;
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (_lastResultMs != 0) {
      final dt = nowMs - _lastResultMs;
      if (dt > 0 && dt < 2000) {
        _fpsEmaMs = _fpsEmaMs == 0 ? dt.toDouble() : _fpsEmaMs * 0.8 + dt * 0.2;
        if (nowMs - _lastFpsPublishMs >= 500) {
          _lastFpsPublishMs = nowMs;
          _fpsVN.value = 1000 / _fpsEmaMs;
        }
      }
    }
    _lastResultMs = nowMs;
    _latestFrame = frame;
    _rawDetections = (event['detections'] as List).length;

    // ── 训练中：选人 + 喂 SDK ──────────────────────────────────────
    if (_running && _recognitionPaused) {
      // 暂停：不喂识别器，不判定训练者丢失。画面仍在显示。
    } else if (_running && _lock!.lost) {
      // 人不在画面里：不结束这一组，等他回来。计数停着，不喂识别器。
      _whileAway(frame, nowMs);
    } else if (_running) {
      final selected = _lock!.match(frame);
      _selectedPerson = selected;

      if (selected != null) {
        _received++;
        final input = frame.toMessage(selected);
        if (_inflight == null) {
          final generation = _generation;
          _inflight = _processFrame(input, generation);
        } else {
          _dropped++;
          _write({
            'type': 'dropped_frame',
            'reason': 'worker_busy',
            'input': input,
          });
        }
      }
      // 遮挡或候选待确认时不给 SDK 喂帧；恢复时保留真实的采集时间，
      // 让 SDK 按观察间隔丢弃遮挡前未完成的动作。
      if (_lock!.lost) _leftFrame(nowMs);
    }

    // ── 未训练：自动选定训练者（选框最大者 + 连续 3 帧防抖）──────────
    // 多人时取边界框面积最大的人（最靠近相机的主训练者），不再要求"画面
    // 只有一人"。候选需连续 3 帧保持是同一人（用框重叠判定稳定）才锁定，
    // 避免检测抖动时在多人之间来回切换。无人时清空并提示。
    if (_phase == _SetPhase.idle) {
      final candidate = _largestPerson(frame);
      if (candidate == null) {
        // 无人：清空候选与已选。
        _candidateStableFrames = 0;
        _candidate = null;
        if (_selectedPerson != null) {
          linaLog('counter', '画面里认不出人了（检测到 $_rawDetections 个目标，没有一个能当人用）');
          setState(() {
            _selectedPerson = null;
            _status = '我没看到你，站进画面里吧';
          });
        } else if (nowMs - _lastNoPersonLogMs > 5000) {
          // 一直认不出人时每 5 秒记一次，看是没有检测还是检测了但不合格。
          _lastNoPersonLogMs = nowMs;
          linaLog('counter', '还没认出人（检测到 $_rawDetections 个目标，没有一个能当人用）');
        }
      } else {
        // 候选是否和上一帧同一人（框重叠度高）→ 累计稳定帧数。
        if (_candidate != null && _sameTarget(_candidate!, candidate)) {
          _candidateStableFrames++;
        } else {
          _candidateStableFrames = 1;
        }
        _candidate = candidate;
        // 连续 3 帧稳定后锁定框最大者。注意：即便已选定的是同一人，也要把
        // 最新框写回 _selectedPerson —— 同一人靠近相机时框会变大/移动，若只
        // 在"换人"时更新，_selectedPerson 会一直停留在旧小框，导致开始训练的
        // 匹配因框尺寸变化超限而失败（提示"未能确认已选定的训练者"）。持续
        // 跟随最新框即可，身份稳定性由上面的 _sameTarget 防抖保证。
        if (_candidateStableFrames >= 3) {
          final isNewTarget =
              _selectedPerson == null ||
              !_sameTarget(_selectedPerson!, candidate);
          // 始终跟随最新框；仅"换人/首次选定"需要刷新 UI 文案，同一人持续靠近
          // 只静默更新存框，避免待开始态每帧空转重建整页。
          _selectedPerson = candidate;
          if (isNewTarget) {
            if (_wristToken != null && !_wristUnavailable) {
              _wristMatcher.reset(_wristToken);
              _wristGate.reset();
              _invalidateWristEvidence();
            }
            setState(() {
              _status = frame.people.length > 1
                  ? '已自动选定最靠近的训练者，点击"开始"'
                  : '已自动选定训练者，点击"开始"';
            });
            linaLog(
              'counter',
              '认出训练者（置信度 ${candidate.confidence.toStringAsFixed(2)}，'
                  '画面里 ${frame.people.length} 个人）',
            );
            if (widget.embedded?.autoStart == true) {
              // 倒计时已结束、进入 guiding：认出人就自动开始这一组，不再等“开始”按钮。
              widget.embedded?.onStatus('已识别到你 · 开始这一组', true);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && widget.embedded?.autoStart == true) {
                  unawaited(_start());
                }
              });
            }
          } else if (widget.embedded?.autoStart == true &&
              _phase == _SetPhase.idle) {
            // 摄像头在准备阶段（问准备好了吗、倒计时）就开着，人早就选定了：
            // 进入 guiding 后 autoStart 才变 true，这时不是「新目标」，也要开始。
            widget.embedded?.onStatus('已识别到你 · 开始这一组', true);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && widget.embedded?.autoStart == true) {
                unawaited(_start());
              }
            });
          }
        }
      }
    }

    _observeWristPose(frame);

    // 录像轨迹：把本帧姿态交给录像器（未录制/未授权时内部空转）。
    widget.embedded?.recorder?.onPoseFrame(frame, _selectedPerson);

    // ── UI 刷新 ────────────────────────────────────────────────────
    // 仅训练中需要逐帧刷新进度仪表；待开始/停止态仪表不显示，稳定后无需重绘，
    // 避免空转整页重建。
    if (_running && nowMs - _lastPaint >= 200 && mounted) {
      _lastPaint = nowMs;
      _gaugeVN.value++;
    }
  }

  /// 两个检测框是否指向同一个人：中心距离小于较大框宽的一半即视为同一目标。
  /// 用于自动选定时的帧间防抖，不追求 IoU 精度，够稳即可。
  static bool _sameTarget(PosePerson a, PosePerson b) {
    final acx = (a.box[0] + a.box[2]) / 2, acy = (a.box[1] + a.box[3]) / 2;
    final bcx = (b.box[0] + b.box[2]) / 2, bcy = (b.box[1] + b.box[3]) / 2;
    final dx = acx - bcx, dy = acy - bcy;
    final dist = dx * dx + dy * dy;
    final aw = (a.box[2] - a.box[0]).abs();
    final bw = (b.box[2] - b.box[0]).abs();
    final tol = (aw > bw ? aw : bw) / 2;
    return dist <= tol * tol;
  }

  /// 处理一帧：调 worker.command('frame', ...) + 更新 UI 状态
  Future<void> _processFrame(Map<String, dynamic> frame, int generation) async {
    try {
      final result = await _worker!.command('frame', frame);
      if (!mounted || generation != _generation) return;

      _write({'type': 'frame', 'input': frame, 'result': result});
      _processed++;
      _workerTimeouts = 0;
      _result = result;
      final row = result['row'] as Map;
      final completedReps = result['completed_reps'] as int;

      // ── 计数 ────────────────────────────────────────────────────
      _counter.onSdkReps(completedReps);
      final shown = _counter.shown;
      _countVN.value = shown;
      widget.embedded?.onCount(shown);
      _maybeFinishAtTarget(shown);
      // 教练只读结果，不改变计数；失败也不影响训练。
      try {
        _coach?.onFrame(result);
      } catch (_) {
        // 教练出错不能停掉计数。
      }

      for (final event in (result['events'] as List).cast<Map>()) {
        _repFeedback.finish(
          event,
          waitForWrist: _running && _wristToken != null && !_wristUnavailable,
        );
      }
      final pendingWristRep = _repFeedback.pendingRepId;
      if (_repFeedback.isWaiting && pendingWristRep != null) {
        try {
          _coach?.deferForPendingWrist(pendingWristRep);
        } catch (_) {}
      }

      // ── 状态文字 ────────────────────────────────────────────────
      _status = _lock?.lost == true
          ? '训练者丢失，将自动重新选定'
          : row['valid'] != true
          ? '暂不能评价：${_reasonLabel(row['reason'])}'
          : row['shoulder_setup_blocked'] == true
          ? '先坐正，双肩放平，再开始动作'
          : const [
              'WAITING_FOR_STABLE_OPEN',
              'WAITING_FOR_OBSERVED_OPEN',
            ].contains(row['automatic_reference_status'])
          ? '准备中：先把动作充分打开，稳住，我记好参照后再开始'
          : '连续评价中';
    } catch (e) {
      if (mounted && generation == _generation) {
        if (e is TimeoutException && ++_workerTimeouts < maxWorkerTimeouts) {
          // 偶发卡顿：这一帧作废，状态里告诉用户，不静默丢帧。
          linaLog('counter', '识别进程超时 $_workerTimeouts 次');
          setState(() => _status = '识别有些卡顿，正在重试…');
        } else if (e is TimeoutException) {
          setState(() => _status = '识别进程无响应，已结束这一组，请重新开始');
          unawaited(_stop('worker_timeout'));
        } else {
          setState(() => _status = '评价停止：$e');
          unawaited(_stop('processing_error'));
        }
      }
    } finally {
      _inflight = null;
    }
  }

  String _reasonLabel(dynamic reason) {
    if (reason == null) return '未知';
    const labels = {
      'no_person': '画面中没有人',
      'confidence_below_threshold': '关键点置信度不足',
      'insufficient_observation': '观测不足',
    };
    return labels[reason] ?? reason.toString();
  }

  void _publishRepCorrection(RepCorrection correction) {
    _correction.value = correction;
    // 塌腕来自腕部模型，不在 SDK 的规则里，要单独交给教练。
    final wrist = correction.wrist;
    final repId = correction.repId;
    if (repId != null) {
      if (wrist != null || correction.wristNormalObserved) {
        try {
          _coach?.onWristAlert(
            repId: repId,
            left: wrist?.left,
            right: wrist?.right,
            normalObserved: correction.wristNormalObserved,
            alreadyObserved: correction.wristAlreadyObserved,
          );
        } catch (_) {
          // 教练出错不能影响纠错显示和计数。
        }
      }
      try {
        _coach?.onWristSettled(repId);
      } catch (_) {}
    }
    if (correction.details.isNotEmpty) _scrollToLatestCorrection();
  }

  void _clearRepCorrection() {
    _repFeedback.reset();
    _correction.value = const RepCorrection();
  }

  void _scrollToLatestCorrection() {
    if (_informationScrollController.hasClients) {
      _informationScrollController.jumpTo(0);
    }
  }

  // ── 人离开画面 ────────────────────────────────────────
  //
  // 真机：跟踪的人 0.25 秒没对上就判丢失，原来直接结束这一组、进复盘，
  // 挪一下手机、坐上器械都会触发，三组没一组做成。现在：
  // - 离开时只停计数，提示回到镜头前（教练也会说）。
  // - 回来就接着数，次数不清零。
  // - 离开超过 [awayPauseAfter] 才暂停这一组（不是结束、不进复盘），回来说“继续”接着做。

  static const awayPauseAfter = Duration(seconds: 15);

  int? _awaySinceMs;
  bool _awayPaused = false;
  int _rawDetections = 0;
  int _lastNoPersonLogMs = 0;

  void _leftFrame(int nowMs) {
    if (_awaySinceMs != null) return;
    _awaySinceMs = nowMs;
    _awayPaused = false;
    // 离开期间不喂识别器，屏幕次数和暂停一样冻结，回来时再对齐。
    _counter.pause();
    widget.embedded?.onAway?.call(true);
    widget.embedded?.onStatus('看不到你了，回到镜头前就接着数', false);
  }

  void _whileAway(PoseFrame frame, int nowMs) {
    final back = _lock!.reacquire(frame);
    if (back != null) {
      _selectedPerson = back;
      final wasPaused = _awayPaused;
      _awaySinceMs = null;
      _awayPaused = false;
      // 中间断了一段：识别器从下一次动作重新对齐，不把半截动作算进来。
      widget.embedded?.onAway?.call(false);
      if (wasPaused) {
        widget.embedded?.onStatus('已回到画面 · 说“继续”或点继续', true);
      } else {
        // 和暂停恢复同一套：离开前没做完的那一次作废，屏幕和教练的次数同时对齐。
        _counter.resume();
        _repFeedback.reset();
        _coach?.onRecognitionResumed();
        widget.embedded?.onStatus('', true);
      }
      return;
    }
    final since = _awaySinceMs ?? nowMs;
    if (!_awayPaused && nowMs - since >= awayPauseAfter.inMilliseconds) {
      _awayPaused = true;
      widget.embedded?.onAwayTooLong?.call();
    }
  }

  /// 开始训练：启动 worker + 锁定选人
  Future<void> _start() async {
    if (_exitRequested ||
        widget.embedded?.autoStart == false ||
        _phase != _SetPhase.idle ||
        _selectedPerson == null ||
        _action == null) {
      return;
    }
    final selectedPerson = _selectedPerson!;
    setState(() {
      _phase = _SetPhase.preparing;
      _status = '正在准备…';
    });
    final generation = ++_generation;
    FitnessWorker? pendingWorker;
    try {
      final action = _trialRules
          ? _action!
          : await FitnessAction.load(_action!.id);
      if (!mounted || generation != _generation) return;
      final directory = await getApplicationDocumentsDirectory();
      if (!mounted || generation != _generation) return;
      pendingWorker = await widget.startWorker(action.toMessage());
      if (!mounted || generation != _generation) return;
      final latest = _latestFrame;
      final selected = latest == null
          ? null
          : TrainerLock(selectedPerson, latest.timestamp).match(latest);
      if (selected == null) {
        throw StateError('我没能确认是你，再站进画面重新认一下');
      }
      final log = File(
        '${directory.path}/fitness_${DateTime.now().microsecondsSinceEpoch}.jsonl',
      );
      _log = log;
      _logError = null;
      final sink = log.openWrite(mode: FileMode.append);
      _sink = sink;
      unawaited(
        sink.done.catchError((Object error) {
          if (!mounted || !identical(_sink, sink)) return;
          _logError = '$error';
          setState(() => _status = '训练日志写入失败：$error');
          if (_running) unawaited(_stop('logging_error'));
        }),
      );
      _write({
        'type': 'session',
        'view': action.action['required_view'] ?? 'front',
        'config': action.toMessage(),
        'trial_rules': _trialRules,
        'model_path': widget.modelPath,
        'use_gpu_requested': true,
        'lens_facing': _front ? 'front' : 'back',
        'coordinate_system':
            'upright analysis image pixels, unmirrored, COCO anatomical sides',
        'timestamp_source':
            'ImageInfo.timestamp nanoseconds relative to first frame of this set',
        'analysis_resolution_request': [480, 360],
      });
      _selectedPerson = selected;
      _lock = TrainerLock(selected, 0);
      _adapter = PoseFrameAdapter();
      _received = 0;
      _processed = 0;
      _dropped = 0;
      _workerTimeouts = 0;
      _startTime = DateTime.now();
      _elapsedSeconds = 0;
      _clearRepCorrection();
      _wristMatcher.reset(_wristToken);
      _wristGate.reset();
      _targetHandled = false;
      _counter.reset(startFrom: widget.embedded?.startFromRep ?? 0);
      _countVN.value = _counter.shown;
      _recognitionPaused = false;
      _result = null;
      _action = action;
      _worker = pendingWorker;
      pendingWorker = null;
      setState(() {
        _phase = _SetPhase.running;
        _status = '训练中…';
      });
      linaLog('counter', '这一组开始数了');
      widget.embedded?.onStarted?.call();
      unawaited(_startCoachForSet(action));
    } catch (e) {
      if (!mounted || generation != _generation) return;
      final sink = _sink;
      _sink = null;
      try {
        await sink?.close();
      } catch (_) {
        /* Startup error is reported below. */
      }
      if (mounted && generation == _generation) {
        setState(() {
          _phase = _SetPhase.idle;
          _status = 'SDK 启动失败：$e';
        });
      }
    } finally {
      pendingWorker?.dispose();
    }
  }

  /// 第一次开始时建立教练会话（常驻到离开页面），之后每组只通知开始。
  /// 教练不可用时静默跳过，不影响计数；状态通过 [_coachLink] 显示。
  Future<void> _startCoachForSet(FitnessAction action) async {
    try {
      final emb = widget.embedded;
      if (emb == null &&
          _ownCoach == null &&
          _coachLink.value != CoachLink.unavailable) {
        _coachStarting ??= () async {
          // 单独打开识别页也是同一个 Lumi：和训练页一样读他的档案和记忆。
          final (:memory, :context) = await _standaloneContext();
          if (_disposed || !mounted) return;
          final created = await widget.startCoach(
            action: action.action,
            link: _coachLink,
            prompt: context.prompt,
            facts: context.facts,
            // 独立计数页没有流程页：直接以 guiding 起步，认出人就开数、报数。
            machine: TrainingStateMachine(initial: TrainingState.guiding),
          );
          if (_disposed || !mounted) {
            await created?.dispose();
            return;
          }
          if (created != null) {
            final s = created.session;
            s.isRecognitionPaused = () => _recognitionPaused;
            s.onPauseRequested = () {
              if (!_running || _recognitionPaused) return false;
              _pauseRecognition();
              return created.machine.pause();
            };
            s.onResumeRequested = () {
              if (!_running || !_recognitionPaused) return false;
              final ok =
                  created.machine.state == TrainingState.guiding ||
                  created.machine.resume();
              if (ok) _resumeRecognition();
              return ok;
            };
            s.onFinishRequested = (_) {
              if (mounted && !_exitRequested) _requestExit();
            };
            s.onExerciseHistoryRequested = memory.exerciseHistory;
            s.onMemoryRequested = (kind, text) async {
              try {
                if (kind == 'preference') {
                  await memory.addPreference(
                    text,
                    source: MemorySource.training,
                  );
                } else {
                  await memory.addBodyStatus(
                    text,
                    source: MemorySource.training,
                  );
                }
                return true;
              } catch (_) {
                return false;
              }
            };
          }
          _ownCoach = created;
        }();
        await _coachStarting;
      }
      if (_disposed || !mounted || !_running) return;
      _coach?.onSetStarted(
        emb?.targetReps ?? _defaultTargetReps,
        startFrom: emb?.startFromRep ?? 0,
      );
    } catch (_) {
      // 教练失败不影响训练。
      if (!_disposed && mounted) _coachLink.value = CoachLink.unavailable;
    }
  }

  /// 单独使用时的教练上下文：和训练页走同一个 [CoachContextLoader]、同一份记忆库。
  /// 没有登录会话（预览或测试）时不记忆，训练照常。
  Future<({MemoryService memory, CoachContext context})> _standaloneContext() async {
    MemoryService memory;
    String? nickname;
    try {
      final session = AppSessionScope.of(context);
      memory = MemoryProvider.forUser(session.id);
      nickname = session.name;
    } catch (_) {
      memory = MemoryProvider.forUser('');
    }
    final loaded = await CoachContextLoader(
      memory: memory,
      fallbackNickname: nickname,
    ).load(
      exerciseName: widget.exercise.name,
      exerciseCode: widget.exercise.code,
      // 目前页面只承载单个动作，按当天第一个动作处理。
      firstExerciseOfDay: true,
      targetReps: _defaultTargetReps,
      totalSets: _defaultTotalSets,
    );
    return (memory: memory, context: loaded);
  }

  bool _targetHandled = false;

  /// 嵌入时达到目标次数：自动结束本组，进入组间复盘。
  ///
  /// 等最后一次动作的纠错反馈送出后再停（_stop 会 flush），所以这里在下一个微任务
  /// 里触发，不在帧处理中间直接停。独立使用时保持原来的手动结束。
  void _maybeFinishAtTarget(int shown) {
    final emb = widget.embedded;
    if (emb == null || _targetHandled || _recognitionPaused) return;
    if (shown < emb.targetReps) return;
    _targetHandled = true;
    scheduleMicrotask(() {
      if (mounted && _running) unawaited(_stop('target_reached'));
    });
  }

  /// 暂停识别。只在做组中有效。
  void _pauseRecognition() {
    if (!_running || _recognitionPaused) return;
    _counter.pause();
    _wristGate.reset();
    _wristMatcher.reset(_wristToken);
    setState(() {
      _recognitionPaused = true;
      _status = '已暂停';
    });
  }

  /// 恢复识别：暂停时没做完的那一次作废，次数接着累加。
  void _resumeRecognition() {
    if (!_recognitionPaused) return;
    _recognitionPaused = false;
    _wristGate.reset();
    _wristMatcher.reset(_wristToken);
    _counter.resume();
    _repFeedback.reset();
    _coach?.onRecognitionResumed();
    if (mounted) setState(() => _status = '连续评价中');
  }

  void _cancelStart() {
    if (!_starting) return;
    _generation++;
    setState(() {
      _phase = _SetPhase.idle;
      _status = '已取消准备，可重新开始';
    });
  }

  /// 停止训练：finish + dispose worker
  Future<void> _stop(String reason) async {
    if (!_running) return;
    _disableWrist();
    setState(() {
      _phase = _SetPhase.stopping;
      _elapsedSeconds = DateTime.now().difference(_startTime).inSeconds;
    });
    _repFeedback.flush();
    if (widget.embedded == null) _coach?.onSetStopped();
    try {
      await _inflight;
      final summary = await _worker?.command('finish', {'reason': reason});
      _write({
        'type': 'finish',
        'reason': reason,
        'result': summary,
        'received_frames': _received,
        'processed_frames': _processed,
        'worker_dropped_frames': _dropped,
      });
    } catch (error) {
      // 识别进程已经卡死时，收尾必然也超时；这不是记录失败，别盖掉“无响应”的提示。
      if (reason != 'worker_timeout') _logError = '$error';
    } finally {
      _repFeedback.reset();
      _worker?.dispose();
      _worker = null;
      _lock = null;
      final sink = _sink;
      _sink = null;
      try {
        await sink?.close();
      } catch (error) {
        _logError = '$error';
      }
      // 停止后清空选定，让自动选定逻辑在下一轮重新锁定（可能已换人或丢失）。
      _clearSelection();
      if (mounted) {
        setState(() {
          _phase = _SetPhase.idle;
          _status = _logError == null
              ? (reason == 'worker_timeout'
                    ? '识别进程无响应，已结束这一组，请重新开始'
                    : '本组已结束，可重新选人开始下一组')
              : '训练已停止，记录失败：$_logError';
        });
        if (_exitRequested) _popGuidance();
      }
      if (mounted) widget.embedded?.onSetStopped(reason, _countVN.value);
    }
  }

  void _requestExit() {
    if (_exitRequested) return;
    _exitRequested = true;
    if (_running) {
      unawaited(_stop('right_censored'));
    } else if (!_stopping) {
      // A pending start must not attach a worker after the route is popped.
      if (_starting) _generation++;
      _disableWrist();
      _popGuidance();
    }
  }

  void _popGuidance() {
    if (ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop();
    }
  }

  void _clearSelection() {
    _selectedPerson = null;
    _candidate = null;
    _candidateStableFrames = 0;
  }

  Future<void> _reset() async {
    await _stop('user_reset');
    if (!mounted) return;
    setState(() {
      _clearSelection();
      if (_action != null && _logError == null) {
        _status = '站进画面里，我会自动认出是你';
      }
      _elapsedSeconds = 0;
      _result = null;
      _lastResultMs = 0;
      _fpsEmaMs = 0;
    });
    _countVN.value = 0;
    _fpsVN.value = 0;
    _clearRepCorrection();
  }

  void _write(Map<String, dynamic> record) =>
      _sink?.writeln(jsonEncode(record));

  void _observeWristPose(PoseFrame frame) {
    if (!_supportsWristPilot || _starting || _stopping) return;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    if (_wristToken == null) {
      // First pose proves the native view is streaming and can accept commands.
      if (_controller.isInitialized) unawaited(_enableWrist());
      return;
    }
    if (_wristUnavailable) return;
    final selected = _selectedPerson;
    final match = _wristMatcher.addPose(frame, selected);
    if (!frame.people.any((person) => identical(selected, person))) {
      _invalidateWristEvidence();
    } else if (match != null) {
      _consumeWrist(match);
    }
  }

  Future<void> _enableWrist() async {
    final token = ++_nextWristToken;
    _wristUnavailable = false;
    _wristMatcher.reset(token);
    _wristGate.reset();
    _wristUpdate = null;
    _wristStatus.value = '腕部：正在加载';
    setState(() => _wristToken = token);
    _wristExpiry = Timer(const Duration(milliseconds: 500), () {
      if (mounted && _wristToken == token) _invalidateWristEvidence();
    });
    try {
      await _controller.setWristInference(
        enabled: true,
        sessionToken: token,
        modelPath: _wristModelPath,
      );
    } catch (_) {
      if (mounted && _wristToken == token) _markWristUnavailable();
    }
  }

  void _disableWrist() {
    final token = _wristToken;
    if (token == null) return;
    _wristToken = null;
    _wristMatcher.reset(null);
    _wristGate.reset();
    _wristUpdate = null;
    _wristStatus.value = '';
    _wristExpiry?.cancel();
    _wristExpiry = null;
    unawaited(_stopNativeWrist(token));
  }

  Future<void> _stopNativeWrist(int token) async {
    try {
      await _controller.setWristInference(
        enabled: false,
        sessionToken: token,
        modelPath: _wristModelPath,
      );
    } catch (_) {
      // Camera teardown can remove the channel before the disable is sent.
    }
  }

  void _onWristEvent(Map<String, dynamic> event) {
    final token = _wristToken;
    if (!mounted ||
        _stopping ||
        token == null ||
        _wristUnavailable ||
        event['sessionToken'] != token) {
      return;
    }
    if (event['type'] == 'wristInferenceStatus') {
      if (event['status'] == 'unavailable') {
        _markWristUnavailable();
      } else if (event['status'] == 'ready' && _wristUpdate == null) {
        _wristStatus.value = '腕部：正在评估';
      }
      return;
    }
    final match = _wristMatcher.addWrist(event);
    if (match != null) _consumeWrist(match);
  }

  void _markWristUnavailable() {
    _wristUnavailable = true;
    _invalidateWristEvidence();
    _wristStatus.value = '腕部我看不清，退出后重新进入指导试试';
    _repFeedback.flush();
  }

  void _invalidateWristEvidence() {
    _wristExpiry?.cancel();
    _wristExpiry = null;
    final update = _wristGate.invalidate();
    _publishWrist(update);
    if (_running && !_recognitionPaused) _coach?.onWristObservation(update);
  }

  void _consumeWrist(WristFrameMatch match) {
    final token = _wristToken;
    if (_starting ||
        _stopping ||
        token == null ||
        (_running && _lock?.lost != false) ||
        _selectedPerson == null) {
      return;
    }
    final update = _wristGate.observe(
      captureNs: match.frame.captureNs,
      left: match.left,
      right: match.right,
    );
    _publishWrist(update);
    _wristExpiry?.cancel();
    _wristExpiry = Timer(const Duration(milliseconds: 500), () {
      if (mounted && _wristToken == token) _invalidateWristEvidence();
    });
    _write({
      'type': 'wrist_inference',
      'model_id': 'p1p2_bn_frozen_seed123_75_fp32',
      'frame_index': match.frame.frameIndex,
      'capture_timestamp_ns': match.frame.captureNs,
      'left': update.left.name,
      'right': update.right.name,
      'reason': match.reason,
      'processing_ms': match.processingMs,
      if (update.alert case final alert?) 'confirmed': alert.message,
    });
    if (_running && !_recognitionPaused) _repFeedback.observeWrist(match.frame.timestamp, update);
  }

  void _publishWrist(WristFeedbackUpdate update) {
    _wristUpdate = update;
    String label(WristState state) => switch (state) {
      WristState.normal => '正常',
      WristState.dorsiflexion => '塌腕',
      WristState.unclear => '看不清',
      WristState.unavailable => '不可评估',
    };
    _wristStatus.value = '左：${label(update.left)}　右：${label(update.right)}';
  }

  Future<void> _tuneRules() async {
    final action = await showDialog<FitnessAction>(
      context: context,
      builder: (_) => RuleTuningDialog(action: _action!),
    );
    if (!mounted || action == null) return;
    final wasRunning = _running;
    final selectedPerson = _selectedPerson;
    await _stop('rules_changed');
    if (!mounted) return;
    setState(() {
      _action = action;
      _trialRules = true;
      _result = null;
      _clearRepCorrection();
      _status = '试验参数已应用；请保持$_viewHint机位，选定训练者后开始新一组';
    });
    if (wasRunning && selectedPerson != null) {
      _selectedPerson = selectedPerson;
      await _start();
    }
  }

  Future<void> _exportLog() async {
    final log = _log;
    if (log == null) return;
    try {
      await _stop('export_log');
      if (!mounted) return;
      final box = context.findRenderObject() as RenderBox;
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(log.path)],
          subject: '${_action?.name ?? widget.exercise.name}训练记录',
          sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
        ),
      );
    } catch (error) {
      if (mounted) setState(() => _status = '导出记录失败：$error');
    }
  }

  Future<void> _switchCamera() async {
    await _stop('camera_changed');
    if (!mounted) return;
    _disableWrist();
    setState(() {
      _front = !_front;
      _adapter = PoseFrameAdapter();
      _latestFrame = null;
      _clearSelection();
      _result = null;
      _clearRepCorrection();
      _status = '摄像头已切换，请保持$_viewHint机位并重新选定训练者';
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) return;
    if (_starting) _cancelStart();
    if (_running && widget.embedded != null) {
      // 流程页里：退到后台只暂停识别，回来可以接着做，不丢这一组。
      _pauseRecognition();
    } else if (_running) {
      unawaited(_stop('app_paused'));
    } else if (_wristToken != null) {
      setState(_disableWrist);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    widget.embedded?.recorder?.detachCamera(_controller);
    _generation++;
    _phase = _SetPhase.idle;
    _disableWrist();
    unawaited(_wristSubscription?.cancel() ?? Future<void>.value());
    _wristStatus.dispose();
    _ticker?.cancel();
    _worker?.dispose();
    unawaited(_sink?.close() ?? Future<void>.value());
    _countVN.dispose();
    _fpsVN.dispose();
    _gaugeVN.dispose();
    _tickVN.dispose();
    _repFeedback.reset();
    unawaited(
      Future.wait<void>([
        ?_ownCoach?.dispose(),
        ?_coachStarting,
      ]).whenComplete(_coachLink.dispose),
    );
    _correction.dispose();
    _informationScrollController.dispose();
    _controller.dispose();
    super.dispose();
  }

  /// 嵌入时把状态转给流程页的状态条。只报会影响用户的几种，不转发调试文字。
  void _reportEmbeddedStatus() {
    final emb = widget.embedded;
    if (emb == null) return;
    final s = _status;
    if (s.startsWith('我没看到你') || s.startsWith('训练者丢失')) {
      emb.onStatus('我没看到你，站进画面里吧', false);
    } else if (s.startsWith('先坐正')) {
      emb.onStatus('先坐正，双肩放平', false);
    } else if (s.startsWith('准备中')) {
      emb.onStatus('准备中，先把动作打开，稳住', true);
    } else if (_running && s.startsWith('连续评价中')) {
      emb.onStatus('', true);
    }
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _reportEmbeddedStatus();
    });
    final busy = _starting || _stopping;
    return PopScope(
      canPop: !_running && !busy,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _exitRequested = true;
          _disableWrist();
        } else {
          _requestExit();
        }
      },
      child: Scaffold(
        backgroundColor: Lumi.darkCanvas,
        appBar: widget.embedded != null
            ? null
            : AppBar(
                backgroundColor: Lumi.darkCanvas,
                foregroundColor: Colors.white,
                leading: ModalRoute.of(context)?.impliesAppBarDismissal == true
                    ? BackButton(onPressed: _requestExit)
                    : null,
                title: Text(_action?.name ?? widget.exercise.name),
                actions: [
                  if (kDebugMode)
                    IconButton(
                      tooltip: '现场调参（仅内存）',
                      onPressed: !busy && _action != null ? _tuneRules : null,
                      icon: const Icon(Icons.tune),
                    ),
                  IconButton(
                    tooltip: '导出训练记录',
                    onPressed: !busy && _log != null ? _exportLog : null,
                    icon: const Icon(Icons.ios_share),
                  ),
                  IconButton(
                    tooltip: '切换摄像头',
                    onPressed: busy ? null : _switchCamera,
                    icon: const Icon(Icons.cameraswitch),
                  ),
                ],
              ),
        body: LayoutBuilder(
          builder: (context, bounds) {
            final camera = _action == null
                ? const ColoredBox(color: Colors.black)
                : YOLOView(
                    key: ValueKey('${widget.modelPath}|$_front'),
                    modelPath: widget.modelPath,
                    task: YOLOTask.pose,
                    controller: _controller,
                    androidPreviewResolution: const Size(1440, 1080),
                    confidenceThreshold: 0.30,
                    iouThreshold: 0.65,
                    useGpu: true,
                    lensFacing: _front ? LensFacing.front : LensFacing.back,
                    streamingConfig: const YOLOStreamingConfig.custom(
                      includeDetections: true,
                      includePoses: true,
                      includeClassifications: false,
                      includeProcessingTimeMs: true,
                      includeFps: true,
                      includeOriginalImage: false,
                      analysisResolution: Size(480, 360),
                    ),
                    onStreamingData: _onStreamingData,
                    onModelError: (error, _, _) {
                      if (!mounted) return;
                      setState(() => _status = '模型加载失败：$error');
                      if (_running) {
                        unawaited(_stop('model_error'));
                      } else if (_wristToken != null) {
                        setState(_disableWrist);
                      }
                    },
                  );
            final information = AnimatedBuilder(
              animation: Listenable.merge([
                _countVN,
                _fpsVN,
                _tickVN,
                _gaugeVN,
                _correction,
                _wristStatus,
              ]),
              builder: (context, _) => _information(),
            );
            return Stack(
              fit: StackFit.expand,
              children: [
                camera,
                if (widget.embedded == null)
                  Positioned(
                    top: 12,
                    left: 12,
                    right: 12,
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: 480,
                          maxHeight: (bounds.maxHeight * .4).clamp(0.0, 180.0),
                        ),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: .45),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: .15),
                            ),
                          ),
                          child: information,
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
        bottomNavigationBar: widget.embedded != null
            ? null
            : SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: Row(
                    children: [
                      OutlinedButton(
                        onPressed: busy ? null : _reset,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                        ),
                        child: const Text('重置'),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: switch (_phase) {
                            _SetPhase.idle =>
                              _action != null && _selectedPerson != null
                                  ? _start
                                  : null,
                            _SetPhase.preparing => _cancelStart,
                            _SetPhase.running => () => _stop('user_stop'),
                            _SetPhase.stopping => null,
                          },
                          style: FilledButton.styleFrom(
                            foregroundColor: Colors.white,
                            disabledForegroundColor: Colors.white70,
                            disabledBackgroundColor: Lumi.darkSurface,
                            backgroundColor: _starting || _running
                                ? Lumi.danger
                                : Lumi.accent,
                            minimumSize: const Size.fromHeight(50),
                          ),
                          icon: Icon(
                            _phase == _SetPhase.idle
                                ? Icons.play_arrow
                                : Icons.stop,
                          ),
                          label: Text(switch (_phase) {
                            _SetPhase.idle => '开始新一组',
                            _SetPhase.preparing => '取消准备',
                            _SetPhase.running => '结束本组',
                            _SetPhase.stopping => '正在结束…',
                          }),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  Widget _information() {
    final row = (_result?['row'] as Map?) ?? const {};
    final progress = (row['q'] as num?)?.toDouble();
    final phase =
        const {
          'SEEK': '准备',
          'CLOSING': '合拢',
          'OPENING': '打开',
          'PUSHING': '推出',
          'RETURNING': '回位',
          'UNKNOWN': '观测不足',
        }[row['phase']] ??
        '等待开始';
    final reference = const {
      'CAPTURED': '参照已固定',
      'CAPTURED_OBSERVED_OPEN': '操作参照已恢复',
      'WAITING_FOR_STABLE_OPEN': '等待稳定打开姿态',
      'WAITING_FOR_OBSERVED_OPEN': '等待可靠打开姿态',
      'INVALIDATED_RESTART_SET': '请重新开始一组',
      'DISABLED': '无需打开参照',
    }[row['automatic_reference_status']];
    final correction = _correction.value;
    final wristStatus = _wristStatus.value;

    return SingleChildScrollView(
      controller: _informationScrollController,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (correction.details.isNotEmpty) ...[
            Text(
              correction.summary,
              style: const TextStyle(
                color: Lumi.warm,
                fontWeight: FontWeight.w600,
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: _showCorrectionDetails,
                child: const Text('查看全部'),
              ),
            ),
          ],
          if (wristStatus.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                wristStatus,
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
            ),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '${_countVN.value} 次',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                '${_elapsedSeconds}s',
                style: const TextStyle(color: Colors.white70),
              ),
              Text(
                '${_fpsVN.value.toStringAsFixed(1)} FPS',
                style: const TextStyle(color: Colors.white70),
              ),
              Text(
                phase,
                style: const TextStyle(color: Colors.lightBlueAccent),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            _status,
            style: const TextStyle(color: Colors.white, height: 1.35),
          ),
          ValueListenableBuilder<CoachLink>(
            valueListenable: _coachLink,
            builder: (context, link, _) {
              final label = link.label;
              if (label == null) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      link.isWarning ? Icons.warning_amber_rounded : Icons.mic,
                      size: 14,
                      color: link.isWarning
                          ? Lumi.warm
                          : Colors.lightGreenAccent,
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        label,
                        key: const ValueKey('coach-link'),
                        style: TextStyle(
                          fontSize: 12,
                          color: link.isWarning ? Lumi.warm : Colors.white70,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
          if (_trialRules) ...[
            const SizedBox(height: 4),
            const Text(
              '当前使用内存试验参数',
              style: TextStyle(color: Lumi.warm, fontSize: 12),
            ),
          ],
          if (reference != null) ...[
            const SizedBox(height: 4),
            Text(
              reference,
              style: const TextStyle(color: Colors.white60, fontSize: 12),
            ),
          ],
          if (progress != null) ...[
            const SizedBox(height: 8),
            Text(
              '阶段进度 ${(progress.clamp(0, 1) * 100).toStringAsFixed(0)}%',
              style: const TextStyle(color: Colors.white70),
            ),
            const SizedBox(height: 6),
            LinearProgressIndicator(
              value: progress.clamp(0.0, 1.0),
              minHeight: 4,
              borderRadius: BorderRadius.circular(3),
            ),
          ],
        ],
      ),
    );
  }

  void _showCorrectionDetails() {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('本次动作纠错'),
        scrollable: true,
        content: ValueListenableBuilder<RepCorrection>(
          valueListenable: _correction,
          builder: (_, current, _) => Text(
            current.details.isEmpty
                ? '本次没有已确认的错误'
                : current.details.map((message) => '• $message').join('\n'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }
}
