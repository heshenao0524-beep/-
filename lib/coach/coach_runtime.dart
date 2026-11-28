import '../utils/lina_log.dart';
import 'dart:async';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/services.dart';
import 'package:record/record.dart';

import '../voice/realtime/pcm_player_sink.dart';
import '../voice/realtime/qwen_realtime_bridge.dart';
import '../voice/realtime/realtime_bridge.dart';
import '../voice/realtime/realtime_transport.dart';
import 'coach_link.dart';
import 'coach_prompts.dart';
import 'coach_session.dart';
import 'coach_tools.dart';
import 'connection_supervisor.dart';
import 'orchestrator.dart';
import 'sdk_perception_adapter.dart';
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
  RecordMicInput({this.voice = true});

  /// 外放的同时收音，让系统做回声消除。训练页和电话都需要：用户多数不戴耳机。
  ///
  /// 真机（三星 S938）上用默认录音源时，扬声器里 Lina 的声音会被麦克风收进去，
  /// 服务端当成用户在说话，把她自己打断再回答自己，表现为断断续续、重复说话。
  /// 回声消除要两头都在“语音通话”上：录音用语音通话录音源和通话音频模式（这里），
  /// 播放也走通话通道（PcmPlayerSink 的 voiceCommunication）。只做一头没用。
  final bool voice;

  final AudioRecorder _rec = AudioRecorder();

  @override
  Future<Stream<Uint8List>?> start() async {
    if (!await _rec.hasPermission()) return null;
    return _rec.startStream(
      RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: 16000,
        numChannels: 1,
        echoCancel: true,
        noiseSuppress: true,
        androidConfig: voice
            ? const AndroidRecordConfig(
                audioSource: AndroidAudioSource.voiceCommunication,
                audioManagerMode: AudioManagerMode.modeInCommunication,
                // 通话模式默认走听筒，用户把手机拿开就听不见；这里保持外放。
                speakerphone: true,
              )
            : const AndroidRecordConfig(),
      ),
    );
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
      TransportFactory? transportFactory,
      RealtimeBridge? bridgeOverride,
      void Function()? tone,
      MicInput? mic,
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
  });

  /// 重连时重建系统提示词用的输入。页面在训练中途更新它（新存的偏好、换了动作），
  /// 重连才不会拿开场时的旧数据。
  TrainingPromptInput prompt;

  final RealtimeBridge bridge;
  final CoachSession session;
  final TrainingStateMachine machine;
  SdkPerceptionAdapter adapter;

  /// 换动作：不同动作的相位名不一样（侧平举 RAISING/LOWERING，推胸 PUSHING/RETURNING），
  /// 用上一个动作的适配器一次也认不出来，教练就不报数了。返回是否支持这个动作。
  bool switchAction(Map<String, dynamic> action) {
    final next = SdkPerceptionAdapter.fromAction(action);
    if (next == null) return false;
    adapter = next;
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

  late final ConnectionSupervisor _supervisor;
  StreamSubscription<Uint8List>? _micSub;
  final _clock = Stopwatch()..start();
  int get nowMs => _clock.elapsedMilliseconds;

  /// 创建并连接。失败返回 null，页面按“无教练”继续。
  ///
  /// [link] 由页面传入并监听，用来显示连接状态。
  static Future<CoachRuntime?> start({
    required Map<String, dynamic> action,
    required TrainingPromptInput prompt,
    required OpeningFacts facts,
    required ValueNotifier<CoachLink> link,
    TransportFactory? transportFactory,
    RealtimeBridge? bridgeOverride,
    void Function()? tone,
    MicInput? mic,
  }) async {
    final adapter = SdkPerceptionAdapter.fromAction(action);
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
      final machine = TrainingStateMachine();
      final bridge =
          bridgeOverride ??
          QwenRealtimeBridge(
            transportFactory: transportFactory ?? connectQwenTransport,
            audioSink: PcmPlayerSink(voiceCommunication: true),
          );
      cleanups.add(bridge.close);
      final orchestrator = Orchestrator(bridge: bridge, machine: machine);
      final session = CoachSession(
        bridge: bridge,
        machine: machine,
        orchestrator: orchestrator,
      );
      cleanups.add(session.dispose);
      final runtime = CoachRuntime._(
        bridge: bridge,
        session: session,
        machine: machine,
        adapter: adapter,
        mic: mic ?? RecordMicInput(),
        link: link,
        facts: facts,
        prompt: prompt,
      );
      String promptNow() => buildTrainingPrompt(runtime.prompt);
      cleanups.add(runtime.mic.dispose);
      runtime._supervisor = ConnectionSupervisor(
        events: bridge.events,
        onLink: (l) => link.value = l,
        onDisconnectedTone: tone ?? runtime._defaultTone,
        reconnect: () => bridge.rollover(promptNow()),
        onRecovered: runtime._resumeAfterReconnect,
      );
      cleanups.add(() async => runtime._micSub?.cancel());
      cleanups.add(runtime._supervisor.dispose);
      await bridge.connect(systemPrompt: promptNow(), tools: trainingTools);
      linaLog('coach', '已连接');
      runtime._supervisor.markReady();
      await runtime._startMic();
      // 点开始实时指导：开场。
      session.begin(
        exerciseName: facts.exerciseName,
        firstExerciseOfDay: facts.firstExerciseOfDay,
        targetReps: facts.targetReps,
        totalSets: facts.totalSets,
        nickname: facts.nickname,
        partOfDay: facts.partOfDay,
        todayBodyPart: facts.todayBodyPart,
        lastTimeNote: facts.lastTimeNote,
        bodyStatusNote: facts.bodyStatusNote,
        firstTimeUser: facts.firstTimeUser,
      );
      linaLog('coach', '开场观察已发出');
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
  Future<void> reconnectNow() => _supervisor.retryNow();

  /// 断线提示音：系统提示音加一次震动。不是教练语音。
  void _defaultTone() {
    SystemSound.play(SystemSoundType.alert);
    HapticFeedback.mediumImpact();
  }

  /// 重连后：告诉教练从当前进度接着说，不补说过时的内容。
  void _resumeAfterReconnect() {
    final s = machine.state;
    final inSet = s == TrainingState.inSet;
    bridge.sendObservation(
      '[观察] 刚才网络断了一下，现在恢复了。当前进度：'
      '${inSet ? '第${session.orchestrator.setIndex}组，已经做了${session.orchestrator.repCount}次，他正在做，下一次还没到，这一轮不用报数' : '他在休息或准备'}。'
      '断线期间的报数和提醒已经过去了，不要补说，也不用解释断线\n'
      '[需要回应] 该你开口了',
      respond: s != TrainingState.review && s != TrainingState.paused,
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
      _micSub = stream.listen(bridge.pushMicAudio);
    } catch (e) {
      linaLog('coach', '麦克风打开失败：$e');
      // 没有麦克风时教练仍能报数，只是听不到用户说话。
    }
  }

  /// 一组开始（用户点开始）。
  ///
  /// [startFrom] 是续做时已经做完的次数（强制复盘后“继续训练”）。
  void onSetStarted(int targetReps, {int startFrom = 0}) {
    adapter.reset(startFrom: startFrom);
    session.startSet(targetReps: targetReps, continuing: startFrom > 0);
    session.orchestrator.repCount = startFrom;
    session.beginSetNow();
  }

  /// 他说数错了，以他说的为准：教练这边的次数、之后的报数都改过来。
  void correctRepCount(int n) {
    adapter.correctCountTo(n);
    session.orchestrator.correctCount(n);
  }

  /// 暂停后恢复：丢掉暂停前没做完的一次，从下一次重新对齐。
  void onRecognitionResumed() => adapter.resync();

  /// SDK 每帧结果。
  void onFrame(Map<String, dynamic> result) {
    if (_perceptionSuspended) return;
    for (final e in adapter.onFrame(result, nowMs)) {
      session.onPerception(e);
    }
  }

  /// 腕部模型判定这一次动作塌腕。和 SDK 的规则纠错走同一条通道进教练。
  void onWristAlert({required int repId, bool? left, bool? right}) {
    if (_perceptionSuspended) return;
    final e = adapter.wristError(nowMs, repId: repId, left: left, right: right);
    if (e != null) session.onPerception(e);
  }

  /// 一组结束（用户点停止或达到目标）。
  /// [reps] 是屏幕上的次数，教练的收尾以它为准。
  void onSetStopped({bool clean = false, int? reps}) {
    session.endSet(clean: clean, reps: reps);
  }

  /// 教练静音：模型照常运行，只是不出声（计数和纠错不受影响）。
  /// 不用改收音模式：训练页本来就不会自动回复，教练每句话都是显式请求的，
  /// 而且状态机每次切换都会重设收音模式，会把静音覆盖掉。
  void setCoachMuted(bool muted) {
    final b = bridge;
    if (b is! QwenRealtimeBridge) return;
    b.setOutputMuted(muted);
  }

  /// 同步停掉计时器和监听，页面销毁时不用等异步清理，避免销毁后还有回调。
  void stopTimers() {
    session.stopTimers();
  }

  Future<void> dispose() async {
    // 每一步单独兜底，一步失败不跳过后面的清理。
    try {
      stopTimers();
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
