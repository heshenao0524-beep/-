import '../utils/lina_log.dart';
import 'dart:async';
import 'dart:typed_data';

import '../coach/coach_runtime.dart' show MicInput, RecordMicInput;
import '../coach/persona_prompts.dart';
import '../memory/memory_service.dart';
import '../memory/profile_loader.dart';
import '../voice/realtime/audio_sink.dart';
import '../voice/realtime/pcm_player_sink.dart';
import '../voice/realtime/qwen_realtime_bridge.dart';
import '../voice/realtime/realtime_bridge.dart';
import '../voice/realtime/realtime_transport.dart';
import 'call_controller.dart';
import 'call_models.dart';
import 'call_tools.dart';
import 'chat_inbox.dart';
import 'plan_editor.dart';
import 'reminder_brief.dart';

/// 提醒来电接通后触发 Lina 开口的那条观察。
///
/// 事实要直接写在这里，不能只放在系统提示词里：真机实测只写“按第 1、2 步说”时，
/// 她只说了“幕清，是我，Lina。”就停了，部位、时长、几点开始都没说。
String reminderOpening(ReminderBrief? brief) {
  final facts = brief == null ? '' : '\n${brief.facts()}';
  return '[观察] 电话接通了，这是训练前的提醒来电$facts\n'
      '[需要回应] 这一段要一次说完，不要只打个招呼就停：按现在的时段问好、叫他名字'
      '（名字和问候连成一句一口气说，不要一字一顿，名字后面不要停）、'
      '说是 Lina 打来提醒今天的训练；再说今天练什么部位、大约多久、几点开始、还有多久；'
      '最后说一句别忘了。用口语说时间，不要念数字格式。说完再停下来等他。'
      '这一轮只说话，不要调用任何工具：他还没开口，没有要改的东西。';
}

/// 创建桥接层的函数，测试可替换。
typedef CallBridgeFactory = RealtimeBridge Function();

/// 一次通话的运行时：建立语音连接、接麦克风、把控制器接上去。
///
/// 连接失败时通话直接结束并提示，不会让页面卡在“连接中”。
class CallSession {
  CallSession._({
    required this.controller,
    required this.bridge,
    required this.mic,
    required this.mode,
  });

  /// 真实通话用的语音桥。单独拿出来，测试能检查它的设置。
  static QwenRealtimeBridge realBridge({
    TransportFactory transport = connectQwenTransport,
    AudioSink? sink,
  }) => QwenRealtimeBridge(
    transportFactory: transport,
    audioSink: sink ?? PcmPlayerSink(voiceCommunication: true),
    serverVad: true, // 电话是自然对话：用户说完服务端自动回答
    halfDuplex: true, // 默认外放，见 QwenRealtimeBridge.halfDuplex
  );

  final CallController controller;
  final RealtimeBridge bridge;
  final MicInput mic;
  final CallMode mode;

  StreamSubscription<Uint8List>? _micSub;

  /// 开始一次通话。
  ///
  /// 档案和记忆读取失败只是少一部分信息，通话照常。**连接失败返回的会话已经处于结束状态**，
  /// 调用方看 `controller.endReason == connectFailed` 提示用户。
  static Future<CallSession> start({
    required CallMode mode,
    required String callId,
    required MemoryService memory,
    required ChatInbox inbox,
    required PlanEditor editor,
    ProfileLoader? profileLoader,
    CallBridgeFactory? bridgeFactory,
    MicInput? mic,
    String? trainingTime,
    String? todayPlan,
    ReminderBrief? reminderBrief,
    CallLimits limits = const CallLimits(),
    bool Function()? trainingInProgress,
    void Function(CallPhase)? onPhase,
    void Function(String)? onSafety,
    void Function()? onMissed,
    String? fallbackNickname,
  }) async {
    final bridge = bridgeFactory != null ? bridgeFactory() : realBridge();
    final controller = CallController(
      bridge: bridge,
      mode: mode,
      editor: editor,
      inbox: inbox,
      memory: memory,
      callId: callId,
      limits: limits,
      trainingInProgress: trainingInProgress,
      onPhase: onPhase,
      onSafety: onSafety,
      onMissed: onMissed,
    )..start();
    final session = CallSession._(
      controller: controller,
      bridge: bridge,
      mic: mic ?? RecordMicInput(),
      mode: mode,
    );

    // 读档案和记忆，拼提示词。失败只是少信息。
    UserProfile profile = const UserProfile();
    try {
      profile = await (profileLoader ?? ProfileLoader()).load(
        fallbackNickname: fallbackNickname,
      );
    } catch (_) {}
    MemorySnapshot snap = const MemorySnapshot(firstTimeUser: false);
    try {
      snap = await memory.snapshot();
    } catch (_) {}

    final prompt = buildCallPrompt(
      profile: profile,
      memory: snap,
      reminder: mode == CallMode.reminder,
      todayPlan: todayPlan ?? '未知',
      trainingTime: trainingTime,
      reminderFacts: reminderBrief?.facts(),
    );

    linaLog('call', '开始连接：${mode.name}');
    try {
      await bridge.connect(systemPrompt: prompt, tools: callTools);
    } catch (e) {
      linaLog('call', '连接失败：${e.runtimeType}: $e');
      controller.markConnectFailed();
      return session;
    }
    controller.markConnected();
    await session._startMic();

    // 让 Lina 先开口：提醒来电先提醒，主动打的简短问好。
    bridge.sendObservation(
      mode == CallMode.reminder
          ? reminderOpening(reminderBrief)
          : '[观察] 电话接通了，是他主动打来的\n[需要回应] 简短问好，然后等他说想聊什么',
      respond: true,
      priority: ObservationPriority.high,
      // 提醒来电要说部位、时长、几点、还有多久，80 个 token 会被截断。
      maxOutputTokens: mode == CallMode.reminder ? 160 : 80,
    );
    return session;
  }

  Future<void> _startMic() async {
    try {
      final stream = await mic.start();
      if (stream == null) {
        linaLog('call', '麦克风没有权限');
        return; // 没有麦克风权限
      }
      linaLog('call', '麦克风已开');
      _micSub = stream.listen((pcm) {
        if (!_muted) bridge.pushMicAudio(pcm);
      });
    } catch (_) {}
  }

  bool _muted = false;
  bool get muted => _muted;

  /// 通话中静音自己（不让 Lina 听到）。
  void setMuted(bool value) => _muted = value;

  /// 外放时她说话期间不收音（防回声把她自己打断），听筒时可以随时打断她。
  void setSpeaker(bool on) {
    final b = bridge;
    if (b is QwenRealtimeBridge) b.halfDuplex = on;
  }

  Future<void> hangUp() => controller.hangUp();

  Future<void> dispose() async {
    await _micSub?.cancel();
    try {
      await mic.dispose();
    } catch (_) {}
    await controller.dispose();
  }
}
