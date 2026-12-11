import '../utils/lina_log.dart';
import 'dart:async';

import 'package:flutter/foundation.dart' show ValueNotifier, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:record/record.dart';

import '../fitness/wrist_feedback_gate.dart';
import '../voice/omni/omni_coach_bridge.dart';
import '../voice/live/pcm_player_sink.dart';
import '../voice/live/live_bridge.dart';
import '../voice/audio_route.dart';
import 'coach_config.dart';
import 'coach_link.dart';
import 'coach_prompts.dart';
import 'coach_session.dart';
import 'coach_tools.dart';
import 'connection_supervisor.dart';
import 'orchestrator.dart';
import 'action_coverage.dart';
import 'sdk_perception_adapter.dart';
import 'motion_observation.dart';
import 'session_sync.dart';
import 'training_state.dart';
import 'training_state_machine.dart';

/// 开场所需的事实。没有的字段传 null，教练不会被告知，也就不会编。
class OpeningFacts {
  const OpeningFacts({
    required this.exerciseName,
    required this.firstExerciseOfDay,
    required this.targetReps,
    required this.totalSets,
    this.nickname,
    this.partOfDay,
    this.todayBodyPart,
    this.lastTimeNote,
    this.bodyStatusNote,
    this.firstTimeUser = false,
  });

  final String exerciseName;
  final bool firstExerciseOfDay;
  final int targetReps;
  final int totalSets;
  final String? nickname;
  final String? partOfDay;
  final String? todayBodyPart;
  final String? lastTimeNote;
  final String? bodyStatusNote;
  final bool firstTimeUser;
}

/// 麦克风输入。抽出来是为了测试不碰原生录音插件。
abstract interface class MicInput {
  Future<Stream<Uint8List>?> start();
  Future<void> dispose();
}

class RecordMicInput implements MicInput {
  RecordMicInput({this.voiceCommunication = true});

  /// true：语音电话（进系统通话模式，配对 USAGE_VOICE_COMMUNICATION 做双工硬件回声消除）；
  /// false：训练带练（保持系统普通媒体模式 MODE_NORMAL，配对 USAGE_MEDIA 保证不戴耳机时大音量外放，
  ///        且不抢占媒体音频焦点以免被示范视频或系统提示音暂停收音）。
  final bool voiceCommunication;

  final AudioRecorder _rec = AudioRecorder();

  static final config = _config(null, voiceCommunication: true);
  static final mediaConfig = _config(null, voiceCommunication: false);
  static RecordConfig _config(
    int? readBytes, {
    required bool voiceCommunication,
  }) => RecordConfig(
    encoder: AudioEncoder.pcm16bits,
    sampleRate: 16000,
    numChannels: 1,
    streamBufferSize: readBytes,
    // 语音电话走系统通话模式（MODE_IN_COMMUNICATION + USAGE_VOICE_COMMUNICATION）开启硬件 AEC/降噪；
    // 训练带练走普通媒体模式（MODE_NORMAL + USAGE_MEDIA），收音改用标准麦克风源（mic）且不开硬件 VoIP AEC
    //（外放回声由 语音桥的外放回声保护 门控），既避免强挂 Voip_ECNS 污染外放音质，
    // 又避免三星系统唤醒服务（Bixby）抢占 voiceRecognition 总线触发 restoreRecord_l 吞掉用户准备口令。
    echoCancel: voiceCommunication,
    noiseSuppress: voiceCommunication,
    audioInterruption: voiceCommunication
        ? AudioInterruptionMode.pauseResume
        : AudioInterruptionMode.none,
    androidConfig: AndroidRecordConfig(
      audioSource: voiceCommunication
          ? AndroidAudioSource.voiceCommunication
          : AndroidAudioSource.mic,
      audioManagerMode: voiceCommunication
          ? AudioManagerMode.modeInCommunication
          : AudioManagerMode.modeNormal,
      speakerphone: false,
    ),
    iosConfig: const IosRecordConfig(
      categoryOptions: [
        IosAudioCategoryOption.defaultToSpeaker,
        IosAudioCategoryOption.allowBluetooth,
        IosAudioCategoryOption.allowBluetoothA2DP,
      ],
    ),
  );

  @override
  Future<Stream<Uint8List>?> start() async {
    if (!await _rec.hasPermission()) return null;
    if (defaultTargetPlatform == TargetPlatform.android) {
      // record_android normally blocks on twice the hardware minimum before
      // delivering anything to Dart. Use the supported minimum rounded UP
      // to 20ms frames, never a hard-coded sub-minimum buffer.
      int? minimum;
      try {
        minimum = await const MethodChannel('lina/system_settings')
            .invokeMethod<int>('minVoiceInputBytes');
      } on PlatformException {
        // Fall back to the plugin default if the route cannot report a size.
      } on MissingPluginException {
        // Embeddings without our capability channel use the plugin default.
      }
      if (minimum != null && minimum > 0) {
        try {
          return await _rec.startStream(
            _config(
              ((minimum + 639) ~/ 640) * 640,
              voiceCommunication: voiceCommunication,
            ),
          );
        } on Exception {
          // A route change may invalidate the size between query and open.
        }
      }
    }
    // 16kHz 16bit 单声道，逐帧推给实时会话。
    return _rec.startStream(voiceCommunication ? config : mediaConfig);
  }

  @override
  Future<void> dispose() => _rec.dispose();
}

/// 创建教练运行时的函数类型，页面通过它注入，便于测试替换。
typedef CoachStarter =
    Future<CoachRuntime?> Function({
      required Map<String, dynamic> action,
      required TrainingPromptInput prompt,
      required OpeningFacts facts,
      required ValueNotifier<CoachLink> link,
      LiveBridge? bridgeOverride,
      void Function()? tone,
      MicInput? mic,
      TrainingStateMachine? machine,
    });

/// 训练页用的教练运行时：一次创建，包含桥接、麦克风、编排器和适配层。
///
/// 任何一步失败都只让教练不可用，不影响计数和纠错。
class CoachRuntime {
  CoachRuntime._(
    this._prompt, {
    required this.bridge,
    required this.session,
    required this.machine,
    required this.adapter,
    required this.mic,
    required this.link,
    required this.facts,
    required this.config,
  }) {
    _syncRepCountPreference();
    if (bridge is OmniCoachBridge) {
      session.orchestrator.onMotionFact = _onMotionFact;
      machine.addListener(_motionStageChanged);
    }
  }

  /// 重连时重建系统提示词用的输入。页面在训练中途更新它（新存的偏好、换了动作），
  /// 重连才不会拿开场时的旧数据。
  TrainingPromptInput _prompt;
  TrainingPromptInput get prompt => _prompt;
  set prompt(TrainingPromptInput value) {
    _prompt = value;
    _syncRepCountPreference();
  }

  void _syncRepCountPreference() {
    session.orchestrator.prefersEveryRepCount =
        _repCountPreference(prompt.userReportedState) ??
        wantsEveryRepCount(prompt.coachingPreferences);
  }

  /// 用户偏好是否明确希望逐下报数。
  static bool wantsEveryRepCount(String preferences) =>
      _repCountPreference(preferences) ?? false;

  static final _everyRepRequest = RegExp(
    r'(每[做个]?(一下|下|一次|次)|逐[个次下]|一个个|一直|全部).{0,10}(报个?数|报一次|数数|数一次|告诉我次数)|'
    r'(报数|数数).{0,5}(不要漏|别漏|别跳)',
  );
  static final _countNegation = RegExp(
    r'(不(用|要|想|必|需要)|别|少|停止|取消|避免).{0,16}(报个?数|报一次|数数|数一次|告诉我次数)|'
    r'(报数|数数).{0,5}(少一点|不用每[下次]|不用逐[次个])',
  );

  static bool? _repCountPreference(String preferences) {
    // 记忆按时间排列；不同要求可能并存，以最新一句明确的报数要求为准。
    for (final clause in preferences.split(RegExp(r'[；;。！!？?\n，,]')).reversed) {
      if (_countNegation.hasMatch(clause)) return false;
      if (_everyRepRequest.hasMatch(clause)) return true;
    }
    return null;
  }

  final LiveBridge bridge;
  final CoachSession session;
  final TrainingStateMachine machine;
  final CoachConfig config;
  SdkPerceptionAdapter adapter;

  /// 换动作：不同动作的相位名不一样（侧平举 RAISING/LOWERING，推胸 PUSHING/RETURNING），
  /// 用上一个动作的适配器一次也认不出来，教练就不报数了。返回是否支持这个动作。
  bool switchAction(Map<String, dynamic> action) {
    final next = SdkPerceptionAdapter.fromAction(action, config: config);
    if (next == null) return false;
    _endMotionWatch();
    _motion.reset();
    _streamingSet = false;
    adapter = next;
    session.orchestrator.coverage = coverageFor('${action['action_id']}');
    _perceptionSuspended = false;
    return true;
  }

  final _motion = MotionObservation();
  ({List<String> findings, List<String> context})? _frameFacts;
  (WristState, WristState)? _lastWrist;
  bool _streamingSet = false;
  int _completed = 0, _startFrom = 0;
  bool get _canStream => _streamingSet && !_disposed && !_perceptionSuspended &&
      machine.state == TrainingState.guiding && !session.safetyActive &&
      !(session.isRecognitionPaused?.call() ?? false);

  void _motionStageChanged(TrainingState from, TrainingState to) {
    if (from == TrainingState.guiding) _endMotionWatch();
  }

  void _endMotionWatch() {
    _lastWrist = null;
    if (bridge case final OmniCoachBridge omni) omni.discardTrainingCues();
  }

  String get _motionLabel {
    final exercise = prompt.currentAction == '无' ? facts.exerciseName : prompt.currentAction;
    return '$exercise 第${session.orchestrator.setIndex}组';
  }

  void _onMotionFact(String fact, {required bool consider}) {
    if (!_canStream) return;
    if (_frameFacts case final facts?) {
      (consider ? facts.findings : facts.context).add(fact);
    } else if (bridge case final OmniCoachBridge omni) {
      omni.appendMotion('$_motionLabel，$fact', change: consider ? fact : null, confirmed: consider);
    }
  }

  bool _perceptionSuspended = false;

  /// 换动作失败时调用：适配器还是上一个动作的，相位名对不上，
  /// 继续喂帧会数错。暂停感知（帧和腕部提示都忽略），直到下一次 [switchAction] 成功。
  void suspendPerception() {
    _perceptionSuspended = true;
    _endMotionWatch();
    _motion.reset();
  }

  bool get perceptionSuspended => _perceptionSuspended;

  final MicInput mic;
  final ValueNotifier<CoachLink> link;
  final OpeningFacts facts;

  /// 没有 Live 下行就没有教练人声；连接提示只供 UI 使用。端侧感知不依赖语音。
  bool get voiceDegraded => !_disposed &&
      (_supervisor.link == CoachLink.reconnecting ||
          _supervisor.link == CoachLink.unavailable);

  String? get degradedHint => voiceDegraded ? '网络断开，计数照常' : null;

  late final ConnectionSupervisor _supervisor;
  StreamSubscription<Uint8List>? _micSub;
  bool _disposed = false;
  CoachLink get effectiveLink =>
      _supervisor.link == CoachLink.ready && _micSub == null
      ? CoachLink.microphoneUnavailable
      : _supervisor.link;
  final _clock = Stopwatch()..start();
  int get nowMs => _clock.elapsedMilliseconds;

  /// 创建并连接。失败返回 null，页面按“无教练”继续。
  ///
  /// [link] 由页面传入并监听，用来显示连接状态。
  /// [machine] 由页面注入（与 SessionFlow 共用同一个状态机，8 状态单轨）；
  /// 独立计数页没有流程时自己传一个 guiding 初始的机器。不传则新建（prepareDemo）。
  static Future<CoachRuntime?> start({
    required Map<String, dynamic> action,
    required TrainingPromptInput prompt,
    required OpeningFacts facts,
    required ValueNotifier<CoachLink> link,
    LiveBridge? bridgeOverride,
    void Function()? tone,
    MicInput? mic,
    TrainingStateMachine? machine,
    CoachConfig? config,
    AudioRouteControl? audioRoute,
  }) async {
    final cfg =
        config ??
        const CoachConfig(
          verdictWait: Duration(milliseconds: 2500),
          errorObservationTtl: Duration(seconds: 8),
        );
    final adapter = SdkPerceptionAdapter.fromAction(action, config: cfg);
    if (adapter == null) {
      linaLog('coach', '不启用：动作配置里没有相位标签 phase_labels');
      link.value = CoachLink.unavailable; // 没有相位标签的动作暂不支持教练
      return null;
    }
    linaLog('coach', '开始连接：${facts.exerciseName}');
    link.value = CoachLink.connecting;
    // 已创建的资源，失败时按创建的反序释放。
    final cleanups = <Future<void> Function()>[];
    try {
      final stateMachine = machine ?? TrainingStateMachine();
      final bridge =
          bridgeOverride ??
          OmniCoachBridge(
            audioSink: PcmPlayerSink(
              voiceCommunication: false,
              iosPlayAndRecord: true,
            ),
          );
      cleanups.add(bridge.close);
      final orchestrator = Orchestrator(
        bridge: bridge,
        machine: stateMachine,
        config: cfg,
      )..coverage = coverageFor('${action['action_id']}');
      // SessionFlow registers its live snapshot before Live can request facts.
      // Seed a new counter only; reconnects and profile refreshes must not rewind it.
      final progress = SessionSync.forMachine(stateMachine)?.snapshot;
      if (progress != null && progress.currentSet > 0) {
        orchestrator.setIndex = progress.currentSet;
        if (stateMachine.state == TrainingState.forcedPause ||
            stateMachine.state == TrainingState.guiding) {
          orchestrator.repCount = progress.currentRep;
        }
      }
      final session = CoachSession(
        bridge: bridge,
        machine: stateMachine,
        orchestrator: orchestrator,
        config: cfg,
      );
      cleanups.add(session.dispose);
      final runtime = CoachRuntime._(
        prompt,
        bridge: bridge,
        session: session,
        machine: stateMachine,
        adapter: adapter,
        mic: mic ?? RecordMicInput(voiceCommunication: false),
        link: link,
        facts: facts,
        config: cfg,
      );
      // 真麦克风才接管系统声音路由；测试注入的麦克风不碰原生通道。
      runtime._route =
          audioRoute ??
          (mic == null
              ? SystemAudioRoute(voiceCommunication: false)
              : const NoopAudioRoute());
      // 静态提示词放本场稳定的档案与当前动作/总组数；每次新建/轮换连接时附带当下页面快照。
      String promptNow() {
        final action = runtime.prompt.currentAction == '无'
            ? runtime.facts.exerciseName
            : runtime.prompt.currentAction;
        final base = buildTrainingPrompt(
          runtime.prompt.copyWith(
            currentAction: action,
            totalSets: runtime.prompt.totalSets == '无'
                ? '${runtime.facts.totalSets}'
                : runtime.prompt.totalSets,
            audioRoute: runtime.audioRoute.promptLabel,
          ),
        );
        final stage = stateMachine.state;
        if (stage != TrainingState.guiding &&
            stage != TrainingState.forcedPause &&
            stage != TrainingState.resting) {
          return base;
        }
        final (:set, :reps) = session.orchestrator.workoutProgress(
          SessionSync.forMachine(stateMachine)?.snapshot,
        );
        final countText = reps == null ? '本组次数未记录' : '本组已完成$reps次';
        return '$base\n【连接建立时的页面状态快照（仅作背景，不因此主动开口；用户询问实时进度仍先调 get_current_workout）】'
            '当前处于：${session.orchestrator.stageHint}；第$set组，$countText。';
      }

      cleanups.add(runtime.mic.dispose);
      runtime._supervisor = ConnectionSupervisor(
        events: bridge.events,
        onLink: (_) {
          if (runtime._disposed) return;
          link.value = runtime.effectiveLink;
        },
        onDisconnectedTone: tone ?? runtime._defaultTone,
        reconnect: () => bridge.rollover(promptNow()),
        onRecovered: runtime._resumeAfterReconnect,
      );
      cleanups.add(() async => runtime._micSub?.cancel());
      cleanups.add(() => runtime._route.stop());
      cleanups.add(runtime._supervisor.dispose);
      await bridge.connect(systemPrompt: promptNow(), tools: trainingTools);
      linaLog('coach', '已连接');
      await runtime._startMic();
      await runtime._startRoute();
      runtime._supervisor.markReady();
      // 开场观察不在这里发：页面走到 prepareReadyCheck 时调用 session.askReady。
      return runtime;
    } catch (e) {
      linaLog('coach', '连接失败，本次训练无语音：${e.runtimeType}: $e');
      link.value = CoachLink.unavailable;
      for (final c in cleanups.reversed) {
        try {
          await c();
        } catch (_) {}
      }
      return null;
    }
  }

  /// 自动重连用完后，用户点“重新连接”再试一轮。
  Future<void> reconnectNow() async {
    if (effectiveLink == CoachLink.microphoneUnavailable) {
      await _startMic();
      await _startRoute();
      if (!_disposed) link.value = effectiveLink;
    } else {
      await _supervisor.retryNow();
    }
  }

  /// 断线提示音：系统提示音加一次震动。不是教练语音。
  void _defaultTone() {
    SystemSound.play(SystemSoundType.alert);
    HapticFeedback.mediumImpact();
  }

  /// 重连后：把当前瞬态阶段和进度同步给 Live，不补说过时的内容。
  void _resumeAfterReconnect() {
    _lastWrist = null;
    _motion.reset();
    final s = machine.state;
    final o = session.orchestrator;
    final (:set, :reps) = o.workoutProgress(SessionSync.forMachine(machine)?.snapshot);
    if (s == TrainingState.prepareDemo || s == TrainingState.prepareCameraGuide ||
        s == TrainingState.prepareReadyCheck || s == TrainingState.prepareCountdown) {
      bridge.sendObservation(
        '[观察] 当前进度：第$set组，${o.stageHint}',
        respond: false,
      );
      return; // 开场、准备问句和倒数各有页面负责，不用恢复快照另开一轮。
    }
    final latest = o.latestEvent == null ? '' : '，最近一次检测：${o.latestEvent}';
    final count = reps == null ? '本组次数未记录' : '已经做了$reps次';
    final progress = s == TrainingState.guiding
        ? '第$set组，$count，连续有错误${session.consecutiveErrors}次$latest'
        : o.stageHint;
    // 重连只恢复已知背景；不是新动作，不以高优先级插入一句开场白。
    bridge.sendObservation('[观察] 刚才网络断了一下，现在恢复了。当前进度：$progress。', respond: false);
  }

  Future<void> _startMic() async {
    try {
      final stream = await mic.start();
      if (stream == null) {
        linaLog('coach', '麦克风没有权限，教练听不到用户');
        return; // 没有权限
      }
      linaLog('coach', '麦克风已开');
      if (_disposed) return;
      void lost() {
        _micSub = null;
        if (!_disposed) link.value = effectiveLink;
      }

      _micSub = stream.listen(
        bridge.pushMicAudio,
        onDone: lost,
        onError: (Object _) => lost(),
        cancelOnError: true,
      );
    } catch (e) {
      linaLog('coach', '麦克风打开失败：$e');
      // 没有麦克风时教练仍能报数，只是听不到用户说话。
    }
  }

  // ── 声音路由：健身房戴耳机走耳机，在家不戴走外放 ─────────────────

  AudioRouteControl _route = const NoopAudioRoute();
  AudioOutputRoute _audioRoute = AudioOutputRoute.unknown;

  /// 声音此刻从哪里出来。外放时生理期等隐私话题要含蓄，耳机时只有他自己听得到。
  AudioOutputRoute get audioRoute => _audioRoute;

  /// 麦克风开启（进入通话模式）之后才能选路由：有耳机走耳机，没有走扬声器。
  Future<void> _startRoute() async {
    if (_disposed) return;
    AudioOutputRoute route;
    try {
      route = await _route.start(_onRouteChanged);
    } catch (_) {
      route = AudioOutputRoute.unknown;
    }
    if (_disposed) return;
    final changed = route != _audioRoute;
    _audioRoute = route;
    if (bridge case final OmniCoachBridge omni) omni.currentAudioRoute = route;
    // 系统提示词建连时还不知道路由：知道了就静默告诉她，重连时提示词里也会带上。
    if (changed && route != AudioOutputRoute.unknown) {
      bridge.sendObservation('[观察] 声音输出：${route.promptLabel}', respond: false);
    }
  }

  void _onRouteChanged(AudioOutputRoute route) {
    if (_disposed || route == _audioRoute) return;
    _audioRoute = route;
    if (bridge case final OmniCoachBridge omni) omni.currentAudioRoute = route;
    linaLog('coach', '训练中声音路由变化：${route.name}');
    bridge.sendObservation('[观察] ${route.changedFact}', respond: false);
  }

  /// 一组开始（倒计时结束、页面已进入 guiding）。
  ///
  /// [startFrom] 是续做时已经做完的次数（强制暂停后“再试”接着做）。
  void onSetStarted(int targetReps, {int startFrom = 0}) {
    _endMotionWatch();
    _motion.reset();
    _streamingSet = true;
    _completed = _startFrom = startFrom;
    adapter.reset(startFrom: startFrom);
    session.startSet(
      targetReps: targetReps,
      continuing: startFrom > 0,
      startFrom: startFrom,
    );
    final o = session.orchestrator;
    final total = prompt.totalSets == '无'
        ? '${facts.totalSets}'
        : prompt.totalSets;
    bridge.noteSetProgress(
      '[观察] 当前进入第${o.setIndex}/$total组，目标$targetReps次'
      '${startFrom > 0 ? '，从第$startFrom次续做' : ''}。${o.stageHint}',
    );
  }

  /// 暂停后恢复：丢掉暂停前没做完的一次，从下一次重新对齐。
  void onRecognitionResumed() {
    _endMotionWatch();
    _motion.reset();
    adapter.resync();
    session.orchestrator.clearPendingWrist();
  }

  /// SDK 每帧结果。
  void onFrame(Map<String, dynamic> result) {
    if (_perceptionSuspended) return;
    final t = nowMs;
    if (session.orchestrator.onMotionFact == null) {
      for (final event in adapter.onFrame(result, t)) {
        session.onPerception(event);
      }
      return;
    }
    final factsForFrame = (findings: <String>[], context: <String>[]);
    _frameFacts = factsForFrame;
    try {
      for (final e in adapter.onFrame(result, t)) {
        session.onPerception(e);
      }
    } finally {
      _frameFacts = null;
    }
    if (!_canStream) return;
    final row = result['row'];
    if (row is! Map) return;
    if (result['completed_reps'] case final int count) {
      _completed = _startFrom + count;
    }
    final omni = bridge as OmniCoachBridge;
    final valid = row['valid'] == true;
    final phase = valid ? row['phase'] as String? : null;
    final observation = _motion.sample(
      row: row,
      exercise: prompt.currentAction == '无' ? facts.exerciseName : prompt.currentAction,
      set: session.orchestrator.setIndex,
      completed: _completed, nowMs: t, verdicts: factsForFrame.findings,
      context: factsForFrame.context,
      countAloud: session.orchestrator.prefersEveryRepCount,
      phase: phase == adapter.effortPhase ? '发力' : phase == adapter.returnPhase ? '回位' : '尚未确定相位',
    );
    if (observation != null) {
      omni.appendMotion(observation.progress, change: observation.result, confirmed: factsForFrame.findings.isNotEmpty);
    }
  }

  /// 异步腕部模型尚在拼接本次动作末尾帧时，暂缓提前释放干净报数，避免先夸后报塌腕。
  void deferForPendingWrist(int repId) {
    if (_perceptionSuspended) return;
    final repIndex = adapter.repIndexForSdkRepId(repId);
    if (repIndex != null) {
      session.orchestrator.deferPeakReleaseForWrist(repIndex);
    }
  }

  /// 腕部模型的本次裁决已落定（无论塌腕、中立或遮挡超时），解除顶点等待。
  void onWristSettled(int repId) {
    if (_perceptionSuspended) return;
    final repIndex = adapter.repIndexForSdkRepId(repId);
    if (repIndex != null) {
      session.orchestrator.settlePendingWrist(repIndex);
    }
  }

  /// A same-person, capture-matched wrist sample can reach the coach before a
  /// rep has an ID. Only the later SDK time window counts it in the set report.
  bool onWristObservation(WristFeedbackUpdate update) {
    final omni = bridge;
    if (omni is! OmniCoachBridge || !omni.acceptsMotion || !_canStream ||
        session.correctionSuspended || session.orchestrator.stats.isDisputed('塌腕')) {
      _lastWrist = null;
      return false;
    }
    WristState visible(WristState s) => s == WristState.unclear ? WristState.unavailable : s;
    final state = (visible(update.left), visible(update.right));
    final prior = _lastWrist;
    if (state == prior && update.alert == null) return true;
    String label(WristState s) => switch (s) {
      WristState.dorsiflexion => '塌腕，手腕向手背一侧弯折',
      WristState.normal => '当前呈中立位',
      _ => '看不清',
    };
    final fact = '$_motionLabel，腕部当前画面：左手${label(state.$1)}，右手${label(state.$2)}';
    final newlyConfirmed = update.alert != null ||
        (prior == null && (state.$1 == WristState.dorsiflexion || state.$2 == WristState.dorsiflexion));
    try {
      omni.appendMotion(
        fact, change: newlyConfirmed ? fact : null, confirmed: newlyConfirmed,
      );
      _lastWrist = state;
      return true;
    } catch (_) {
      // A closing socket must not interrupt RepFeedback or mark an unsent
      // wrist sample as delivered. The local rep verdict remains available.
      _lastWrist = null;
      return false;
    }
  }

  /// 腕部模型判定这一次动作塌腕或确认手腕恢复中立。和 SDK 的规则纠错走同一条通道进教练。
  void onWristAlert({
    required int repId,
    bool? left,
    bool? right,
    bool normalObserved = false,
    bool alreadyObserved = false,
  }) {
    if (_perceptionSuspended) return;
    final e = adapter.wristVerdict(
      nowMs,
      repId: repId,
      left: left,
      right: right,
      normalObserved: normalObserved,
    );
    if (e != null) session.onPerception(e, contextOnly: alreadyObserved);
  }

  /// 一组结束（用户点停止或达到目标）。
  /// [reps] 是屏幕上的次数，教练的收尾以它为准。
  /// Returns whether the page should wait for a spoken wrap-up.
  bool onSetStopped({bool clean = false, int? reps}) {
    _streamingSet = false;
    _endMotionWatch();
    final announce = bridge is! OmniCoachBridge;
    session.endSet(clean: clean, reps: reps, announce: announce);
    return announce;
  }

  /// 切换训练阶段时清空上一阶段的残余播报与播放缓冲（安全词告警除外）。
  void discardStageSpeech() {
    if (bridge case final TransientCueControl c) {
      c.discardStageSpeech();
    } else {
      bridge.cancelCurrentResponse();
    }
  }

  Future<bool>? leaveInstructionPage() {
    if (bridge case final InstructionPageBoundary boundary) {
      return boundary.leaveInstructionPage();
    }
    discardStageSpeech();
    return null;
  }

  /// 教练静音：模型照常运行，只是不出声（计数和纠错不受影响）。
  /// 静音在播放端实现（outputMuted），不改收音模式：
  /// 状态机每次切换都会重设收音模式，会把静音覆盖掉。
  void setCoachMuted(bool muted) {
    final b = bridge;
    if (b is OmniCoachBridge) b.setOutputMuted(muted);
  }

  Future<void> dispose() async {
    _disposed = true;
    machine.removeListener(_motionStageChanged);
    // Stop incoming PCM before waiting on native microphone/route teardown.
    final closingVoice = bridge.close().catchError((Object _) {});
    // 每一步单独兜底，一步失败不跳过后面的清理。
    try {
      await _supervisor.dispose();
    } catch (_) {}
    try {
      await _micSub?.cancel();
    } catch (_) {}
    try {
      await _route.stop();
    } catch (_) {}
    try {
      await mic.dispose();
    } catch (_) {}
    try {
      await session.dispose();
    } catch (_) {}
    await closingVoice;
  }
}
