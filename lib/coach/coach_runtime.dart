import '../utils/lina_log.dart';
import 'dart:async';

import 'package:flutter/foundation.dart' show ValueNotifier, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:record/record.dart';

import '../voice/live/qwen_live_bridge.dart';
import '../voice/live/pcm_player_sink.dart';
import '../voice/live/live_bridge.dart';
import '../voice/training_speech.dart';
import 'coach_config.dart';
import 'coach_link.dart';
import 'coach_prompts.dart';
import 'coach_session.dart';
import 'coach_tools.dart';
import 'connection_supervisor.dart';
import 'orchestrator.dart';
import 'action_coverage.dart';
import 'perception_event.dart';
import 'ready_turn.dart';
import 'sdk_perception_adapter.dart';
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
  RecordMicInput();

  final AudioRecorder _rec = AudioRecorder();

  /// 回声消除交给系统：录音源用语音通话模式，系统的 AEC 才会把扬声器里
  /// Lumi 的声音从麦克风里减掉（播放端同样走通话通道，见 PcmPlayerSink）。
  /// 进通话模式并保持外放：否则她的声音会走听筒，手机拿开就听不见。
  /// 录音停止时插件会把模式和扬声器恢复原样。
  static final config = _config(null);
  static RecordConfig _config(int? readBytes) => RecordConfig(
    encoder: AudioEncoder.pcm16bits,
    sampleRate: 16000,
    numChannels: 1,
    streamBufferSize: readBytes,
    echoCancel: true,
    noiseSuppress: true,
    androidConfig: const AndroidRecordConfig(
      audioSource: AndroidAudioSource.voiceCommunication,
      audioManagerMode: AudioManagerMode.modeInCommunication,
      speakerphone: true,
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
          return await _rec.startStream(_config(((minimum + 639) ~/ 640) * 640));
        } on Exception {
          // A route change may invalidate the size between query and open.
        }
      }
    }
    // 16kHz 16bit 单声道，逐帧推给实时会话。
    return _rec.startStream(config);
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
  CoachRuntime._({
    required this.bridge,
    required this.session,
    required this.machine,
    required this.adapter,
    required this.mic,
    required this.link,
    required this.facts,
    required this.prompt,
    required this.config,
    required this.localSpeech,
  });

  /// 重连时重建系统提示词用的输入。页面在训练中途更新它（新存的偏好、换了动作），
  /// 重连才不会拿开场时的旧数据。
  TrainingPromptInput prompt;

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
    adapter = next;
    session.orchestrator.coverage = coverageFor('${action['action_id']}');
    _perceptionSuspended = false;
    return true;
  }

  bool _perceptionSuspended = false;

  /// 换动作失败时调用：适配器还是上一个动作的，相位名对不上，
  /// 继续喂帧会数错。暂停感知（帧和腕部提示都忽略），直到下一次 [switchAction] 成功。
  void suspendPerception() => _perceptionSuspended = true;

  bool get perceptionSuspended => _perceptionSuspended;

  final MicInput mic;
  final ValueNotifier<CoachLink> link;
  final OpeningFacts facts;

  // ── 断网降级（§8）：语音桥掉线时本地短提示，计数照常 ─────────────
  //
  // 降级开关/状态在运行时这里，不改 lib/voice 内部。重连成功后交回语音桥。
  /// 断网降级时的本地短提示出口（系统 TTS）。重连后不再使用。
  final TrainingSpeech localSpeech;
  bool _voiceDegraded = false;
  bool _wasReady = false;

  /// 当前是否处于本地降级提示状态（语音桥断开、端侧计数继续）。
  bool get voiceDegraded => _voiceDegraded;

  /// 降级时给屏幕用的短文案（≤12 字）。页面现有的连接状态条也能显示断线。
  String? get degradedHint => _voiceDegraded ? '网络断开，计数照常' : null;

  void _onLinkChanged(CoachLink l) {
    if (l == CoachLink.ready) {
      _wasReady = true;
      if (_voiceDegraded) {
        _voiceDegraded = false;
        // 重连后恢复语音桥，本地提示不再播。
        localSpeech.cancel();
      }
      return;
    }
    // 只有连上之后掉线才降级；一开始就连不上由页面的“不在线”提示覆盖。
    if (!_wasReady) return;
    if (l == CoachLink.reconnecting || l == CoachLink.unavailable) {
      if (_voiceDegraded) return;
      _voiceDegraded = true;
      localSpeech.offer('网络断了，继续练', stillRelevant: () => _voiceDegraded);
    }
  }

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
    TrainingSpeech? localSpeech,
    DecideReady? decideReady,
  }) async {
    final cfg =
        config ??
        const CoachConfig(verdictWait: Duration(milliseconds: 2500));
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
          QwenLiveBridge(
            audioSink: PcmPlayerSink(voiceCommunication: true),
          );
      cleanups.add(bridge.close);
      final orchestrator = Orchestrator(
        bridge: bridge,
        machine: stateMachine,
        config: cfg,
      )..coverage = coverageFor('${action['action_id']}');
      final session = CoachSession(
        bridge: bridge,
        machine: stateMachine,
        orchestrator: orchestrator,
        config: cfg,
        decideReady: decideReady,
        readyVerifier: decideReady == null && bridge is QwenLiveBridge
            ? ReadyTurnVerifier()
            : null,
      );
      cleanups.add(session.dispose);
      // 降级提示用系统 TTS（复用训练页已有的 TrainingSpeech）：
      // 冷却短一点，断网期间的报数提示跟得上动作节奏。
      final speech =
          localSpeech ??
          TrainingSpeech(cooldown: const Duration(milliseconds: 1500));
      cleanups.add(() async => speech.dispose());
      final runtime = CoachRuntime._(
        bridge: bridge,
        session: session,
        machine: stateMachine,
        adapter: adapter,
        mic: mic ?? RecordMicInput(),
        link: link,
        facts: facts,
        prompt: prompt,
        config: cfg,
        localSpeech: speech,
      );
      // 静态提示词只放本场稳定的档案与当前动作/总组数；瞬态进度经 Live 动态观察同步。
      String promptNow() => buildTrainingPrompt(
        runtime.prompt.copyWith(
          currentAction: runtime.prompt.currentAction == '无'
              ? runtime.facts.exerciseName
              : runtime.prompt.currentAction,
          totalSets: runtime.prompt.totalSets == '无'
              ? '${runtime.facts.totalSets}'
              : runtime.prompt.totalSets,
        ),
      );

      if (bridge is QwenLiveBridge) {
        bridge.currentInstructions = promptNow;
        bridge.onLiveTask = (_) async {
          final o = session.orchestrator;
          // Only disclose the current workout. History and edits use registered
          // tools with their own permissions; a delegation never starts a set.
          final action = runtime.prompt.currentAction == '无' ? runtime.facts.exerciseName : runtime.prompt.currentAction;
          final inSet = runtime.machine.state == TrainingState.guiding;
          return [
            '这是当前训练进度的只读查询结果，不代表已执行其他任务。只选和用户问题有关的事实，用自己的话回应。',
            '当前动作：$action。${o.stageHint}。',
            if (inSet) '第${o.setIndex}组，本组计数${o.repCount}次。',
            if (inSet && !runtime.perceptionSuspended && o.latestEvent != null) '最近一次检测反馈：${o.latestEvent}。',
            ?coverageNote(o.coverage),
            '查历史或更改训练需另用相应工具；查不到就说明，不编造。',
          ].join(' ');
        };
      }
      cleanups.add(runtime.mic.dispose);
      runtime._supervisor = ConnectionSupervisor(
        events: bridge.events,
        onLink: (l) {
          if (runtime._disposed) return;
          link.value = runtime.effectiveLink;
          runtime._onLinkChanged(l);
        },
        onDisconnectedTone: tone ?? runtime._defaultTone,
        reconnect: () => bridge.rollover(promptNow()),
        onRecovered: runtime._resumeAfterReconnect,
      );
      cleanups.add(() async => runtime._micSub?.cancel());
      cleanups.add(runtime._supervisor.dispose);
      await bridge.connect(systemPrompt: promptNow(), tools: trainingTools);
      linaLog('coach', '已连接');
      await runtime._startMic();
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
    final s = machine.state;
    final o = session.orchestrator;
    if (s == TrainingState.prepareReadyCheck) {
      bridge.sendObservation(
        '[观察] 当前进度：第${o.setIndex}组，${o.stageHint}',
        respond: false,
      );
      return; // 页面负责重新询问。
    }
    final guiding = s == TrainingState.guiding;
    final latest = guiding && o.latestEvent != null ? '，最近一次检测：${o.latestEvent}' : '';
    bridge.sendObservation(
      '[观察] 刚才网络断了一下，现在恢复了。当前进度：'
      '${guiding ? '第${o.setIndex}组，已经做了${o.repCount}次（连续正确${o.consecutiveCorrect}次，连续错误${session.consecutiveErrors}次$latest），他正在做，下一次还没到，这一轮不用报数' : o.stageHint}。'
      '断线期间的报数和提醒已经过去了，不要补说，也不用解释断线\n'
      '[需要回应] 该你开口了',
      respond: s.coachMaySpeakUnprompted,
      priority: ObservationPriority.high,
      maxOutputTokens: 40,
    );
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

  /// 一组开始（倒计时结束、页面已进入 guiding）。
  ///
  /// [startFrom] 是续做时已经做完的次数（强制暂停后“再试”接着做）。
  void onSetStarted(int targetReps, {int startFrom = 0}) {
    adapter.reset(startFrom: startFrom);
    session.startSet(targetReps: targetReps, continuing: startFrom > 0);
    session.orchestrator.repCount = startFrom;
    final o = session.orchestrator;
    final total = prompt.totalSets == '无'
        ? '${facts.totalSets}'
        : prompt.totalSets;
    bridge.sendObservation(
      '[观察] 当前进入第${o.setIndex}/$total组，目标$targetReps次'
      '${startFrom > 0 ? '，从第$startFrom次续做' : ''}。${o.stageHint}',
      respond: false,
    );
    // 续做起点进快照（强制暂停后“再试”接着做）。
    SessionSync.forMachine(
      machine,
    )?.updateProgress(rep: startFrom, consecutiveErrors: 0);
  }

  /// 暂停后恢复：丢掉暂停前没做完的一次，从下一次重新对齐。
  void onRecognitionResumed() => adapter.resync();

  /// SDK 每帧结果。
  void onFrame(Map<String, dynamic> result) {
    if (_perceptionSuspended) return;
    for (final e in adapter.onFrame(result, nowMs)) {
      session.onPerception(e);
      // 断网降级期间：教练不在线，报数用本地短提示顶上（端侧计数照常）。
      if (_voiceDegraded &&
          e is RepPhaseEvent &&
          e.phase == RepPhase.peak &&
          session.orchestrator.repCount == e.repIndex) {
        localSpeech.offer('第${e.repIndex}个', stillRelevant: () => _voiceDegraded);
      }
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

  /// 腕部模型判定这一次动作塌腕或确认手腕恢复中立。和 SDK 的规则纠错走同一条通道进教练。
  void onWristAlert({
    required int repId,
    bool? left,
    bool? right,
    bool normalObserved = false,
  }) {
    if (_perceptionSuspended) return;
    final e = adapter.wristVerdict(
      nowMs,
      repId: repId,
      left: left,
      right: right,
      normalObserved: normalObserved,
    );
    if (e != null) session.onPerception(e);
  }

  /// 一组结束（用户点停止或达到目标）。
  /// [reps] 是屏幕上的次数，教练的收尾以它为准。
  void onSetStopped({bool clean = false, int? reps}) {
    session.endSet(clean: clean, reps: reps);
  }

  /// 教练静音：模型照常运行，只是不出声（计数和纠错不受影响）。
  /// 静音在播放端实现（outputMuted），不改收音模式：
  /// 状态机每次切换都会重设收音模式，会把静音覆盖掉。
  void setCoachMuted(bool muted) {
    final b = bridge;
    if (b is! QwenLiveBridge) return;
    b.setOutputMuted(muted);
  }

  Future<void> dispose() async {
    _disposed = true;
    // 每一步单独兜底，一步失败不跳过后面的清理。
    try {
      _voiceDegraded = false;
      localSpeech.dispose();
    } catch (_) {}
    try {
      await _supervisor.dispose();
    } catch (_) {}
    try {
      await _micSub?.cancel();
    } catch (_) {}
    try {
      await mic.dispose();
    } catch (_) {}
    try {
      await session.dispose();
    } catch (_) {}
    try {
      await bridge.close();
    } catch (_) {}
  }
}
