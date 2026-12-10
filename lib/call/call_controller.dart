import 'dart:async';

import '../coach/period_record_store.dart';
import '../coach/persona_prompts.dart';
import '../coach/today_call_state_store.dart';
import '../coach/user_data_tools.dart';
import '../coach/safety_keywords.dart';
import '../memory/memory_models.dart';
import '../memory/memory_service.dart';
import '../voice/live/live_bridge.dart';
import 'call_models.dart';
import 'chat_inbox.dart';
import 'coach_reminder.dart';
import 'plan_editor.dart';
import 'plan_tools.dart';

/// 一次通话的全部逻辑：什么时候算结束、教练能做什么、挂断后写什么。
///
/// 只依赖 [LiveBridge]，不碰界面和音频，所以能完整测试。页面只负责显示
/// 和把麦克风、播放接到桥接层上。
class CallController {
  CallController({
    required this.bridge,
    required this.mode,
    required this.editor,
    required this.inbox,
    required this.memory,
    required this.callId,
    this.limits = const CallLimits(),
    this.trainingInProgress,
    this.onPhase,
    this.onSafety,
    this.onMissed,
    this.reconnect,
    this.reconnectBackoff = const [
      Duration(milliseconds: 800),
      Duration(seconds: 2),
    ],
    Future<void> Function(Duration)? delay,
    CoachDataTools? dataTools,
    TodayCallStateStore? todayState,
    PeriodRecordStore? periodStore,
  }) : _dataTools = dataTools ?? CoachDataTools(),
       _todayState = TodayCallStateStore.forMemory(
         memory,
         override: todayState,
       ),
       _periodStore = PeriodRecordStore.forMemory(
         memory,
         override: periodStore,
       ),
       _delay = delay ?? Future<void>.delayed;

  final CoachDataTools _dataTools;
  final TodayCallStateStore _todayState;
  final PeriodRecordStore _periodStore;
  final Future<void> Function()? reconnect;
  final List<Duration> reconnectBackoff;
  final Future<void> Function(Duration) _delay;

  final LiveBridge bridge;
  final CallMode mode;
  final PlanEditor editor;
  final ChatInbox inbox;
  final MemoryService memory;
  final String callId;
  final CallLimits limits;

  /// 训练是否正在进行（训练页在跑）。进行中不能改今天的计划。
  final bool Function()? trainingInProgress;

  final void Function(CallPhase phase)? onPhase;

  /// 用户在电话里说疼等安全词。
  final void Function(String text)? onSafety;
  final void Function()? onMissed;

  CallPhase _phase = CallPhase.connecting;
  CallEndReason? _endReason;
  final List<PendingChange> _pending = [];
  final List<String> _memos = [];
  List<AppliedChange> _applied = const [];

  Timer? _silence;
  Timer? _maxTimer;
  Timer? _farewell;
  Timer? _farewellFollowUp;
  bool _userSpoke = false;
  bool _coachSpeaking = false;
  bool _endAfterSpeech = false;
  bool _toolEndedCall = false;
  bool _coachSaidFarewell = false;
  bool _userSaidFarewell = false;
  bool _reconnecting = false;

  /// 正在挂断收尾（写计划、落通知）：此时 phase 还没到 ended，防重入用。
  bool _finishing = false;
  StreamSubscription<BridgeEvent>? _sub;

  CallPhase get phase => _phase;
  CallEndReason? get endReason => _endReason;
  List<PendingChange> get pending => List.unmodifiable(_pending);
  List<AppliedChange> get applied => _applied;

  /// 开始监听桥接层。连接成功后调用 [markConnected]。
  void start() {
    _sub = bridge.events.listen(_onEvent);
  }

  /// 连接建立：开始计时。
  void markConnected() {
    if (_phase != CallPhase.connecting) return;
    _setPhase(CallPhase.active);
    _armSilence();
    if (mode == CallMode.reminder) {
      _maxTimer = Timer(
        limits.reminderMax,
        () => _end(CallEndReason.durationLimit),
      );
    }
  }

  void markConnectFailed() {
    if (_phase == CallPhase.ended) return;
    unawaited(_end(CallEndReason.connectFailed, wrapUp: false));
  }

  // ── 静默计时 ──────────────────────────────────────────

  /// 静默只在“没人说话”的时候计：教练在说话时不算用户静默，用户在说话时重置。
  Timer? _pause;

  /// 结束语说完：像真人一样停一下再挂。
  void _hangUpAfterPause() {
    if (_pause != null || _finishing || _phase == CallPhase.ended) return;
    _pause = Timer(limits.hangUpPause, () => unawaited(_finish()));
  }

  void _armSilence() {
    _silence?.cancel();
    if (_phase != CallPhase.active || _coachSpeaking) return;
    _silence = Timer(limits.silenceFor(mode), _onSilence);
  }

  void _onSilence() {
    if (_phase != CallPhase.active) return;
    // 提醒来电：用户从头到尾没开口，算没接，不重拨。
    if (mode == CallMode.reminder && !_userSpoke) onMissed?.call();
    unawaited(_end(CallEndReason.silenceTimeout));
  }

  // ── 桥接层事件 ────────────────────────────────────────

  static final _notFarewell = RegExp(
    r'等一下|等等|等会儿?|先别|别挂|还有|再问|顺便|对了|什么|怎么|为什么|[?？]|吗',
  );
  static final _userFarewell = RegExp(
    r'拜拜|掰掰|\bbye\b|再见|先挂了|我挂了|挂了啊|挂啦|挂了吧|挂电话了|那先这样|先这样吧|回头聊|回头再聊|回见',
    caseSensitive: false,
  );
  static final _coachFarewell = RegExp(
    r'拜拜|掰掰|\bbye\b|再见|回头聊|回头再聊|待会见|一会儿见|回见|先挂了|那先这样',
    caseSensitive: false,
  );
  static final _terminalCoachFarewell = RegExp(
    r'拜拜|掰掰|\bbye\b|再见|先挂了',
    caseSensitive: false,
  );

  static bool _isUserFarewell(String text) {
    final t = text.trim();
    return t.isNotEmpty &&
        !_notFarewell.hasMatch(t) &&
        _userFarewell.hasMatch(t);
  }

  static bool _isCoachFarewell(String text) =>
      _coachFarewell.hasMatch(text.trim());

  static bool _isTerminalCoachFarewell(String text) {
    final t = text.trim();
    return t.isNotEmpty &&
        !_notFarewell.hasMatch(t) &&
        _terminalCoachFarewell.hasMatch(t);
  }

  void _onEvent(BridgeEvent e) {
    switch (e) {
      case UserSpeechStart():
        _userSpoke = true;
        _farewellFollowUp?.cancel();
        _farewellFollowUp = null;
        if (_phase == CallPhase.active && !_toolEndedCall) {
          _pause?.cancel();
          _pause = null;
          _userSaidFarewell = false;
          if (_endAfterSpeech) {
            _endAfterSpeech = false;
            if (_endReason == CallEndReason.coachEnded) _endReason = null;
          }
        }
        _armSilence();
      case UserTranscript():
        _userSpoke = true;
        _armSilence();
        // 只提示用户先停下休息。记什么由模型通过 save_body_status 决定：
        // 关键词命中不能把整句原话直接写进记忆（误命中也会写，还会和模型的记录重复）。
        if (SafetyKeywords.triggered(e.text)) {
          onSafety?.call(e.text);
          return;
        }
        if (_isUserFarewell(e.text) &&
            _phase == CallPhase.active &&
            !_endAfterSpeech) {
          _userSaidFarewell = true;
          _farewellFollowUp?.cancel();
          if (_coachSaidFarewell) {
            _endReason ??= CallEndReason.coachEnded;
            _endAfterSpeech = true;
            if (!_coachSpeaking) _hangUpAfterPause();
          } else {
            // 双工语音模型听到“拜拜”常直接沉默或只口头回“拜拜”忘调 end_call；
            // 若 1.6s 内没开口也没调 end_call，主动收尾道别挂断。
            _farewellFollowUp = Timer(
              const Duration(milliseconds: 1600),
              () {
                _farewellFollowUp = null;
                if (_phase != CallPhase.active ||
                    _finishing ||
                    _endAfterSpeech ||
                    _coachSpeaking) {
                  return;
                }
                unawaited(_end(CallEndReason.coachEnded));
              },
            );
          }
        }
      case CoachAudioStart():
        _coachSpeaking = true;
        _silence?.cancel(); // 教练在说话：不计用户静默
        _farewellFollowUp?.cancel();
        _farewellFollowUp = null;
        if (_userSaidFarewell &&
            _phase == CallPhase.active &&
            !_endAfterSpeech) {
          _endReason ??= CallEndReason.coachEnded;
          _endAfterSpeech = true;
        }
      case CoachTranscript(:final text):
        _coachSaidFarewell = _isCoachFarewell(text);
        if (_isTerminalCoachFarewell(text) &&
            _phase == CallPhase.active &&
            !_endAfterSpeech) {
          _endReason ??= CallEndReason.coachEnded;
          _endAfterSpeech = true;
          if (!_coachSpeaking) _hangUpAfterPause();
        }
      case CoachAudioEnd():
        _coachSpeaking = false;
        if (_endAfterSpeech) {
          _hangUpAfterPause();
        } else {
          _armSilence(); // 教练说完，开始等用户开口
        }
      case ToolCallEvent():
        unawaited(_onTool(e.call));
      case Disconnected():
        if (_phase == CallPhase.active && reconnect != null) {
          unawaited(_recoverConnection());
        } else if (_phase == CallPhase.active || _phase == CallPhase.ending) {
          unawaited(_end(CallEndReason.disconnected, wrapUp: false));
        }
      default:
        break;
    }
  }

  Future<void> _recoverConnection() async {
    if (_reconnecting || _finishing || _phase != CallPhase.active) return;
    _reconnecting = true;
    _coachSpeaking = false;
    _silence?.cancel();
    try {
      for (final wait in reconnectBackoff) {
        await _delay(wait);
        if (_finishing || _phase != CallPhase.active) return;
        try {
          await reconnect!();
          if (_finishing || _phase != CallPhase.active) return;
          _armSilence();
          bridge.sendObservation(
            '[观察] 通话连接刚闪断恢复，继续刚才的话题，不要重新打招呼',
            respond: false,
          );
          return;
        } catch (_) {}
      }
      if (!_finishing && _phase == CallPhase.active) {
        await _end(CallEndReason.disconnected, wrapUp: false);
      }
    } finally {
      _reconnecting = false;
    }
  }

  // ── 工具 ──────────────────────────────────────────────

  Future<void> _onTool(ToolCall call) async {
    Map<String, Object?> result;
    var respond = true;
    try {
      switch (call.name) {
        case final name when CoachDataTools.handles(name):
          result = await _dataTools.handle(name, call.arguments, active: () => !_finishing && _phase == CallPhase.active);
          if (!_dataTools.sameOwner || _phase == CallPhase.ending) return;
        case 'schedule_reminder_call':
          result = await CoachReminder.forUser(memory.userId).schedule(call.arguments);
        case 'get_plan':
          result = await _getPlan();
        case 'postpone_training':
          result = await _postpone(call.arguments);
        case 'change_preferred_time':
          result = await _longTerm(call.arguments);
        case 'recall_exercise_history':
          // 只读：不改记忆，查到什么就让她如实说；查不到也要回传，别让通话悬着。
          result = await recallExerciseResult(
            memory.exerciseHistory,
            call.arguments,
          );
        case 'save_preference':
        case 'save_body_status':
          final text = '${call.arguments['text'] ?? ''}'.trim();
          if (text.isEmpty) {
            result = {'ok': false, 'reason': '没有要记的内容'};
          } else if (!await memory.isEnabled()) {
            result = {'ok': false, 'reason': '他关闭了记忆功能，没有保存'};
          } else {
            if (call.name == 'save_preference') {
              await memory.addPreference(text, source: MemorySource.call);
            } else {
              await memory.addBodyStatus(text, source: MemorySource.call);
              final line = '身体情况：$text';
              if (!_memos.contains(line)) _memos.add(line);
            }
            result = {'ok': true};
            respond = false; // 记账成功不打断对话
          }
        case 'note_today_state':
          final text = '${call.arguments['text'] ?? ''}'.trim();
          if (text.isEmpty) {
            result = {'ok': false, 'reason': '没有要记的内容'};
          } else if (!await _todayState.save(
            userId: memory.userId,
            text: text,
          )) {
            result = {'ok': false, 'reason': '当前无法记录临时状态'};
          } else {
            final line = '今日状态：$text';
            if (!_memos.contains(line)) _memos.add(line);
            result = {'ok': true};
            respond = false; // 记账成功不打断对话
          }
        case 'record_period_status':
          final action = '${call.arguments['action'] ?? ''}'.trim().toLowerCase();
          if (action != 'start' && action != 'end') {
            result = {'ok': false, 'reason': '未指明开始还是结束'};
          } else if (action == 'start') {
            final rawDay = call.arguments['day_index'];
            final dayIndex = rawDay is num
                ? rawDay.toInt()
                : (int.tryParse('${rawDay ?? ''}') ?? 1);
            final note = '${call.arguments['note'] ?? ''}'.trim();
            final summary = await _periodStore.markStart(
              userId: memory.userId,
              dayIndex: dayIndex,
              note: note.isEmpty ? null : note,
            );
            final line = '生理期记录：已记下${summary.badgeLabel}';
            if (!_memos.contains(line)) _memos.add(line);
            result = {'ok': true, 'status': summary.badgeLabel};
            respond = false;
          } else {
            final summary = await _periodStore.markEnd(userId: memory.userId);
            const line = '生理期记录：已记下经期结束';
            if (!_memos.contains(line)) _memos.add(line);
            result = {'ok': true, 'status': summary.badgeLabel};
            respond = false;
          }
        case 'end_call':
          result = {'ok': true};
          respond = false; // 结束语已经说了，不要再开口
          _toolEndedCall = true;
          _endAfterSpeech = true;
          // 结束语和挂断在同一轮：她此刻没在说话（已说完或只调用了挂断）就停一下再挂；
          // 在说就等说完再停。
          if (!_coachSpeaking) _hangUpAfterPause();
          _farewell ??= Timer(limits.farewellWait, () => unawaited(_finish()));
        default:
          result = {'ok': false, 'reason': '不支持这个操作'};
      }
    } catch (_) {
      result = {'ok': false, 'reason': '这次没有成功'};
    }
    if (_phase == CallPhase.ended || _finishing) return;
    bridge.sendToolResult(call.callId, result, respond: respond);
  }

  late final _plan = PlanTools(editor);

  Future<Map<String, Object?>> _getPlan() => _plan.getPlan();

  Future<Map<String, Object?>> _postpone(Map<String, Object?> args) async {
    final r = await _plan.planChange(
      args,
      trainingInProgress: trainingInProgress,
    );
    final c = r.change;
    if (c == null) return r.result;
    // 同一天的训练只保留最新的一次改动，避免“先改 8 点又改 9 点”变成两条。
    _pending.removeWhere((p) => p.scheduleId == c.scheduleId);
    _pending.add(c);
    return {...r.result, 'note': '挂断后才会真正生效'};
  }

  /// 长期改时间：和改单次一样挂断后才生效。一通电话里只留最后一次。
  Future<Map<String, Object?>> _longTerm(Map<String, Object?> args) async {
    final r = await _plan.planLongTerm(
      args,
      trainingInProgress: trainingInProgress,
    );
    final c = r.change;
    if (c == null) return r.result;
    _pending.removeWhere((p) => p.kind == 'preferred_time');
    _pending.add(c);
    return {...r.result, 'note': '挂断后才会真正生效'};
  }

  // ── 结束 ──────────────────────────────────────────────

  /// 用户点挂断。
  Future<void> hangUp() => _end(CallEndReason.userHangup, wrapUp: false);

  /// 触发结束：让教练说句结束语，说完再挂。已经在说就等它说完。
  Future<void> _end(CallEndReason reason, {bool wrapUp = true}) async {
    if (_finishing || _phase == CallPhase.ended || _phase == CallPhase.ending) {
      return;
    }
    _endReason = reason;
    _silence?.cancel();
    if (!wrapUp || _phase == CallPhase.connecting) {
      await _finish();
      return;
    }
    // 提醒来电静默和主动电话静默：说一句结束语。
    _setPhase(CallPhase.ending);
    _endAfterSpeech = true;
    bridge.sendObservation(
      '[观察] ${_reasonText(reason)}，这通电话要结束了\n'
      // 真机：她已经道过别（“一会儿见”），静默计时到了又让她开口，她又道了一次别，
      // 而且没调 end_call。事实写清楚：已经道过别就只挂断，不再说。
      '[需要回应] 要挂断了：你上一句已经是道别，就只调用 end_call，不用再说；'
      '还没道别，说一句再调用 end_call',
      respond: true,
      priority: ObservationPriority.high,
      maxOutputTokens: 60,
    );
    // 兜底：教练没开口或说太久，也要挂断。
    _farewell?.cancel();
    _farewell = Timer(limits.farewellWait, () => unawaited(_finish()));
  }

  String _reasonText(CallEndReason r) => switch (r) {
    // 他说过话、后来静下来，和一直没开口，是两回事，写成事实。
    CallEndReason.silenceTimeout => _userSpoke ? '你上一句话之后他没有再出声' : '他一直没有说话',
    CallEndReason.durationLimit => '这通提醒电话时间到了',
    CallEndReason.coachEnded => '他表示知道了',
    _ => '通话要结束了',
  };

  /// 真正挂断：关闭会话，把挂断后才生效的改动写入，落回对话框。只执行一次。
  Future<void> _finish() {
    if (_phase == CallPhase.ended || _finishing) {
      return _finishFuture ?? Future<void>.value();
    }
    return _finishFuture = _doFinish();
  }

  /// 正在进行的收尾；dispose 发生在收尾中途时等它写完，不提前返回。
  Future<void>? _finishFuture;

  Future<void> _doFinish() async {
    _finishing = true;
    _endReason ??= CallEndReason.coachEnded;
    _silence?.cancel();
    _maxTimer?.cancel();
    _farewell?.cancel();
    _farewellFollowUp?.cancel();
    _pause?.cancel();
    // 先断开语音连接：通话已经结束，不能因为后面写计划慢而一直占着连接。
    // 订阅取消和关闭连接同时发起，不互相等。
    unawaited(_sub?.cancel() ?? Future<void>.value());
    try {
      await bridge.close();
    } catch (_) {}

    // 再让挂断后才生效的改动生效，并落回对话框。
    final results = <AppliedChange>[];
    // 每条改动单独 try：一条抛异常不能让后面的改动被跳过。
    for (final c in List.of(_pending)) {
      try {
        results.add(await editor.apply(c));
      } catch (_) {
        results.add(AppliedChange(change: c, ok: false, reason: '这次没有成功'));
      }
    }
    _applied = results;
    // 改了时间：提醒来电要按新时间重排。
    if (results.any((r) => r.ok)) ScheduleChanges.notify();
    try {
      await inbox.recordCallChanges(results, callId: callId);
    } catch (_) {}
    try {
      await inbox.recordCallMemos(_memos, callId: callId);
    } catch (_) {}
    // 数据都落完再置 ended：页面看到 ended 时 applied 和通知已经就绪。
    _setPhase(CallPhase.ended);
  }

  /// 页面被销毁时的兜底：不弹窗，只保证改动和连接不丢。
  Future<void> dispose() async {
    if (_phase != CallPhase.ended && !_finishing) {
      _endReason ??= CallEndReason.userHangup;
    }
    // 已经在收尾（挂断写计划慢时页面被销毁）：等它写完，不能提前返回。
    await _finish();
  }

  void _setPhase(CallPhase p) {
    if (_phase == p) return;
    _phase = p;
    onPhase?.call(p);
  }
}
