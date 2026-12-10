import '../utils/lina_log.dart';
import 'dart:async';
import 'dart:typed_data';

import '../coach/care_cue_builder.dart';
import '../coach/coach_runtime.dart' show MicInput, RecordMicInput;
import '../coach/period_record_store.dart';
import '../coach/persona_prompts.dart';
import '../memory/memory_models.dart';
import '../memory/memory_service.dart';
import '../memory/profile_loader.dart';
import '../models/qwen_live_credential.dart';
import '../voice/audio_route.dart';
import '../voice/live/audio_sink.dart';
import '../voice/omni/omni_coach_bridge.dart';
import '../voice/omni/omni_socket.dart';
import '../voice/live/pcm_player_sink.dart';
import '../voice/live/live_bridge.dart';
import '../voice/live/live_socket.dart';
import 'call_controller.dart';
import 'call_models.dart';
import 'call_tools.dart';
import 'chat_inbox.dart';
import 'plan_editor.dart';
import 'plan_tools.dart';
import 'reminder_brief.dart';

/// 提醒来电接通后触发 Lumi 开口的那条观察。
///
/// 事实要直接写在这里，不能只放在系统提示词里：真机实测只写“按第 1、2 步说”时，
/// 她只说了“幕清，是我，Lumi。”就停了，部位、时长、几点开始都没说。
String reminderOpening(ReminderBrief? brief) {
  final facts = brief == null ? '' : '\n${brief.facts()}';
  return '[观察] 电话接通了，这是训练前的提醒来电，他刚接起来还没开口$facts\n'
      '[需要回应] 该你开口了。这通电话是为了让他知道上面的安排；这一轮只说话，不调用工具';
}

/// 创建桥接层的函数，测试可替换。
typedef CallBridgeFactory = LiveBridge Function();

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

  /// 真实通话用的语音桥（直连千问，轮次和打断由服务端裁决）。
  /// 单独拿出来，测试能注入假通道与假凭证。
  static OmniCoachBridge realBridge({
    TransportFactory? transportFactory,
    AudioSink? sink,
    Future<QwenLiveCredential> Function({bool forceRefresh})?
    credentialFetch,
  }) => OmniCoachBridge(
    transportFactory: transportFactory ?? openCoachOmniSocket,
    audioSink: sink ?? PcmPlayerSink(voiceCommunication: true),
    credentialFetch: credentialFetch ?? fetchLiveCredential,
    scene: CoachVoiceScene.call,
  );

  final CallController controller;
  final LiveBridge bridge;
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
    PeriodRecordStore? periodStore,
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
    AudioRouteControl? audioRoute,
  }) async {
    final bridge = bridgeFactory != null ? bridgeFactory() : realBridge();
    String? activePrompt;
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
      periodStore: periodStore,
      reconnect: () async {
        final p = activePrompt;
        if (p == null) throw StateError('提示词未就绪');
        await bridge.rollover(p);
      },
    )..start();
    final session = CallSession._(
      controller: controller,
      bridge: bridge,
      mic: mic ?? RecordMicInput(),
      mode: mode,
    );
    // 真麦克风才接管系统声音路由；测试注入的麦克风不碰原生通道。
    session._route =
        audioRoute ??
        (mic == null ? SystemAudioRoute() : const NoopAudioRoute());

    // 读档案和记忆，拼提示词。失败只是少信息。
    UserProfile profile = const UserProfile();
    try {
      profile = await (profileLoader ?? ProfileLoader()).load(
        fallbackNickname: fallbackNickname,
      );
    } catch (_) {}
    MemorySnapshot snap = const MemorySnapshot(firstTimeUser: false);
    UserMemory? rawMemory;
    try {
      snap = await memory.snapshot();
      rawMemory = await memory.raw();
    } catch (e) {
      linaLog('call', '读记忆失败：${e.runtimeType}: $e');
    }
    PeriodStatusSummary? periodSummary;
    if (profile.gender != '男' && profile.periodTrackingEnabled != false) {
      try {
        final store = PeriodRecordStore.forMemory(
          memory,
          override: periodStore,
        );
        periodSummary = await store.readStatus(memory.userId);
      } catch (_) {}
    }
    final careCues = CareCueBuilder.buildCareCues(
      rawMemory: rawMemory,
      profile: profile,
      periodStatus: periodSummary,
    );
    linaLog(
      'call',
      '提示词用到的：名字${(profile.nickname ?? '').isEmpty ? '没有' : '有'}，'
          '偏好 ${snap.preferences.length} 条，身体 ${snap.bodyStatus.length} 条，'
          '摘要 ${snap.recentSummaries.length} 条，成长档案 ${snap.growth.length} 个动作，'
          '记忆${snap.enabled ? '开' : '关'}',
    );

    final resolvedTodayPlan =
        (todayPlan != null && todayPlan.trim().isNotEmpty)
        ? todayPlan
        : await PlanTools(editor).describeToday();

    final prompt = buildCallPrompt(
      profile: profile,
      memory: snap,
      reminder: mode == CallMode.reminder,
      todayPlan: resolvedTodayPlan,
      trainingTime: trainingTime,
      reminderFacts: reminderBrief?.facts(),
      periodStatus: periodSummary?.promptSummary,
      careCues: careCues,
    );
    activePrompt = prompt;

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
    await session._startRoute();

    // 让 Lumi 先开口：提醒来电先提醒，主动打的简短问好。
    bridge.sendObservation(
      mode == CallMode.reminder
          ? (trainingTime == null && reminderBrief == null
              ? '他接起了自己约的提醒来电，先用一句话提醒他训练。来电时刻是他约的，没有提供训练开始时间。'
              : reminderOpening(reminderBrief))
          : '[观察] 电话接通了，是他主动打来的，还不知道他想聊什么\n[需要回应] 该你开口了',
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

  AudioRouteControl _route = const NoopAudioRoute();

  /// 麦克风开启（进入通话模式）之后选路由：戴耳机走耳机，不戴走扬声器外放。
  /// 电话的隐私规则始终按“可能外放”从严，这里只管声音从哪出来。
  Future<void> _startRoute() async {
    try {
      final route = await _route.start((r) {
        if (bridge case final OmniCoachBridge qb) qb.currentAudioRoute = r;
        linaLog('call', '通话中声音路由变化：${r.name}');
      });
      if (bridge case final OmniCoachBridge qb) qb.currentAudioRoute = route;
      linaLog('call', '通话声音路由：${route.name}');
    } catch (_) {}
  }

  bool _muted = false;
  bool get muted => _muted;

  /// 通话中静音自己（不让 Lumi 听到）。
  void setMuted(bool value) => _muted = value;

  /// 外放/听筒切换。系统回声消除的全双工下两种路由都随时可以打断她，
  /// 不再需要“她说话期间不收音”的门控；路由切换由 ringer 平台侧完成。
  void setSpeaker(bool on) {}

  Future<void> hangUp() => controller.hangUp();

  Future<void> dispose() async {
    await _micSub?.cancel();
    try {
      await _route.stop();
    } catch (_) {}
    try {
      await mic.dispose();
    } catch (_) {}
    await controller.dispose();
  }
}
