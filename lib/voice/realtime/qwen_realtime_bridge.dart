import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../models/qwen_realtime_credential.dart';
import '../../utils/lina_log.dart';
import 'audio_sink.dart';
import 'credential_retry.dart'
    show connectWithCredentialRetry, realtimeConnectTimeout;
import 'heard_up_to.dart';
import 'latency_log.dart';
import 'leak_detector.dart';
import 'realtime_bridge.dart';
import 'realtime_session.dart';
import 'live_delegation.dart';
import 'realtime_socket.dart';
import 'voice_slot.dart';

/// 去掉模型自己编的舞台提示，比如“[说话]”“【停顿】”“（笑）”。
///
/// 真机实测她的转写里出现了“[说话] 嗯，对……”。这不是我们的系统标记，
/// 不当成泄露取消回复（会把她的结束语一起掐掉），只从文字里去掉，
/// 免得进记忆、进对话框。最多 6 个字、不含空格的才算标签。
String stripStageCues(String text) => text
    .replaceAll(RegExp(r'[\[【（(][^\]】）)\s]{1,6}[\]】）)]'), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// 24kHz 16bit 单声道：每毫秒 48 字节。
const _bytesPerMs = 48;

/// 本地还剩这么多没播，才算“他没听完”（尾音不算）。
const _unplayedThresholdMs = 200;

/// 千问实时语音（直连 WebSocket）的会话桥：训练页与通话页共用。
///
/// Live 用 duplex 与前台时间线，旧 Realtime 用 smart_turn_v2 与显式回复边界。
/// 两者共用本地播放、发声优先级与断线恢复，但不会混发对方的控制事件。
class QwenRealtimeBridge implements RealtimeBridge, TransientCueControl, ForegroundTurnControl {
  QwenRealtimeBridge({
    required this.audioSink,
    TransportFactory? transportFactory,
    Future<QwenRealtimeCredential> Function({bool forceRefresh})?
    credentialFetch,
    this.model = defaultRealtimeModel,
    this.voice = coachVoiceDefault,
    this.cancelWait = const Duration(milliseconds: 1500),
    this.connectTimeout = realtimeConnectTimeout,
    this.logArea = 'train',
    LeakDetector? leakDetector,
    LatencyLog? latencyLog,
    int Function()? nowMs,
  }) : _transportFactory = transportFactory ?? openQwenSocket,
       _credentialFetch = credentialFetch ?? fetchRealtimeCredential,
       _leakOverride = leakDetector,
       latency = latencyLog ?? LatencyLog(),
       _nowMs = nowMs ?? _defaultClock();

  final TransportFactory _transportFactory;
  final Future<QwenRealtimeCredential> Function({bool forceRefresh})
  _credentialFetch;
  final AudioSink audioSink;
  final LatencyLog latency;
  final int Function() _nowMs;

  /// 日志分区：train / call。
  final String logArea;

  final String model;

  /// Rebuild from the current workout even on an internal WebSocket reconnect.
  String Function()? currentInstructions;
  LiveTaskHandler? onLiveTask;

  /// 音色覆盖值。留空时按实际连接的协议选择默认音色。
  final String voice;

  /// 服务端拒绝过这个音色：之后的会话（含重建）都不再带它。
  bool _voiceRejected = false;
  String? _configuredVoice;

  /// 等旧回复 responseDone 的最长时间；到期先催服务端结束，仍卡住就重建会话。
  final Duration cancelWait;

  /// 握手超时；超时不重试，迟到的连接关掉。
  final Duration connectTimeout;

  /// 用户按了「教练静音」：模型照常运行，只是不出声（计数和纠错不受影响）。
  /// 安全提醒除外，仍然播放。
  bool outputMuted = false;

  /// 设置静音。静音时停掉正在播的那一句，但安全提醒正在说时不打断它。
  void setOutputMuted(bool muted) {
    outputMuted = muted;
    if (!muted) return;
    if (_slot.active?.priority == ObservationPriority.safety) return;
    _flushPlayback();
  }

  final _events = StreamController<BridgeEvent>.broadcast();
  final _slot = VoiceSlot();
  final _transcript = StringBuffer();

  /// 最近 10 轮对话，重连和 rollover 时交给新会话回放。
  final _history = <Map<String, Object?>>[];

  final LeakDetector? _leakOverride;
  LeakDetector _leak = LeakDetector();
  RealtimeSession? _session;
  StreamSubscription<RealtimeEvent>? _sub;
  List<ToolDef> _tools = const [];
  String _prompt = '';
  int _nextId = 0;
  bool _closed = false;
  bool _connected = false;

  /// 建连序号：并发重连/rollover 时，晚到的那条已经过时。
  int _openSeq = 0;

  ListenMode _listenMode = ListenMode.full;

  bool get _freeConversation =>
      _listenMode == ListenMode.full || _listenMode == ListenMode.intentOnly;
  @override
  bool get ownsSpokenTurns => _session?.isLive == true && _freeConversation;

  /// 回复阶段以服务端事件为唯一事实来源：本地猜测滞后一个网络往返，create/cancel 会被拒。
  _ResponsePhase _phase = _ResponsePhase.idle;

  /// 当前这路回复已被丢弃：剩下的音频不播、字幕不发（与阶段正交）。
  bool _dropActive = false;

  /// App 主动丢弃了刚触发的回复：等 ResponseCreated 到达再 cancel 一次。
  bool _cancelOnStart = false;

  String _currentResponseId = '';

  /// 已经结束（含被取消）的回复 ID：它们的迟到事件不能再当成新回复处理，
  /// 否则同一条回复会被重新拦截、重复取消。
  final Set<String> _closedResponses = {};
  bool _firstAudioSeen = false;
  void Function()? _pageAudioAwaitingWords;

  void _ackPageWords() {
    final notify = _pageAudioAwaitingWords;
    if (notify == null ||
        _dropActive ||
        _leaked ||
        stripStageCues(_transcript.toString()).isEmpty) {
      return;
    }
    _pageAudioAwaitingWords = null;
    notify();
  }

  bool _transcriptEmitted = false;
  bool _leaked = false;
  bool _leakRetried = false;

  /// 刚发出的那条 response.create 的参数：被服务端以「用户正在说话」拒绝时按它重发。
  _PendingReply? _inflight;
  int _createRetries = 0;
  static const _maxCreateRetries = 3;

  // ── 同一句话不说第二遍 ─────────────────────────────────
  //
  // 真机上教练把上一组的收尾原样又说了一遍；检测一抖，「别跑了」连说十几次。
  // 提示词管不住，这里本地拦：新回复的字幕开头和上一条几乎一字不差，就当场取消。
  // 他刚说过话（再说一次、听不清）、安全提醒、短句（倒数）都不拦。
  String _lastReplyText = '';
  int _lastReplyAtMs = -1000000;
  int _lastUserSpeechAtMs = -1000000;
  bool _repeatDropped = false;
  static const _repeatWindowMs = 45000;
  static const _repeatMinChars = 14;
  static const _userQuietMs = 20000;

  /// 取消之后到达的在途音频帧直接丢弃，直到下一条回复开始。
  bool _dropIncomingAudio = false;

  /// 当前占着槽的请求的输出上限，泄露补发时沿用。
  int? _activeMaxTokens;
  LatencyRecord? _record;

  // ── 播放进度（按字节）──────────────────────────────────
  //
  // 服务端发音频比实时快得多，用户插话时多半本地还积压着没播完的。
  // 交给播放器的字节数按 48 字节/毫秒折算成播放到的位置，用来算
  // 「他实际听到了哪一句」。

  /// 交给播放器、按实时速度估算还没播完的音频播完的时刻。
  int _playingUntilMs = 0;

  /// 上次清播放以来交给播放器的总字节数。
  int _queuedBytes = 0;

  /// 最近一条带音频的回复：在播放队列里的起点、字节数、字幕。
  int _replyQueueStart = 0;
  int _replyBytes = 0;
  String _replyText = '';

  Timer? _playOverTimer;

  /// responseDone 已到、等播放排空后再发 CoachAudioEnd 的那条回复。
  String? _doneAudioRid;

  /// 等着补发的回复（旧回复结束后触发）：同一时刻只留优先级最高的一条。
  _PendingReply? _pending;
  bool _userSpeaking = false;
  bool _expectLiveToolReply = false;
  String? _speechItem;
  bool _invalidSpeech = false;
  bool _readyHasTurn = false;
  UserHeard? _earlyReadyTranscript;
  Timer? _pendingTimer;

  /// 催过服务端结束后仍没有 done：连接卡住，到点重建会话而不是强发 create。
  Timer? _stuckTimer;

  bool get _responseBusy => _phase != _ResponsePhase.idle;

  /// 服务端确认过、还没结束的回复。
  bool get _responseLive =>
      _phase == _ResponsePhase.active || _phase == _ResponsePhase.cancelling;

  static int Function() _defaultClock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsedMilliseconds;
  }

  @override
  Stream<BridgeEvent> get events => _events.stream;

  /// 工具定义转服务端的 function 嵌套格式。
  static List<Map<String, Object?>> toRealtimeTools(List<ToolDef> tools) => [
    for (final t in tools)
      {
        'type': 'function',
        'function': {
          'name': t.name,
          'description': t.description,
          'parameters': t.parameters,
        },
      },
  ];

  @override
  Future<void> connect({
    required String systemPrompt,
    required List<ToolDef> tools,
  }) async {
    _prompt = systemPrompt;
    _tools = tools;
    _leak = _leakOverride ?? LeakDetector(toolNames: tools.map((t) => t.name));
    await _openSession(replay: false);
    linaLog(logArea, '实时会话已建立');
  }

  Future<void> _openSession({required bool replay}) async {
    final alreadyRejected = _voiceRejected;
    try {
      await _connectOnce(replay: replay);
    } catch (_) {
      // 音色是在这次建会话中被拒的：去掉音色再来一次。
      if (alreadyRejected || !_voiceRejected) rethrow;
      await _connectOnce(replay: replay);
    }
    _connected = true;
  }

  Future<void> _connectOnce({required bool replay}) async {
    final seq = ++_openSeq;
    RealtimeSession? attempt;
    try {
      await connectWithCredentialRetry<RealtimeSession>(
        fetch: _credentialFetch,
        timeout: connectTimeout,
        open: (credential) async {
          final transport = await _transportFactory(
            credential: credential,
            model: model,
          );
          // 建连期间又 close、又开了一条或握手已超时：这条过时了，关掉别泄漏。
          if (_closed || seq != _openSeq) {
            await transport.close();
            throw StateError('会话已作废');
          }
          _retireSession();
          final session = RealtimeSession(
            transport: transport,
            spokenConversation: true,
            history: _history,
            onLiveTask: onLiveTask,
            logArea: logArea,
          );
          attempt = session;
          _session = session;
          _configuredVoice = _voiceRejected
              ? null
              : resolveCoachVoice(voice, isLive: session.isLive);
          _sub = session.events.listen(_onEvent);
          session.closed.then((_) => _onLinkLost(session));
          try {
            final base = replay ? (currentInstructions?.call() ?? _prompt) : _prompt;
            final recent = replay && session.isLive ? _history.map((m) => {'角色': m['role'], '内容': m['content']}).toList() : const [];
            await session.configure(
              instructions: recent.isEmpty ? base : '$base\n最近对话仅作背景，不要重播：${jsonEncode(recent)}',
              tools: toRealtimeTools(_tools),
              turnDetection: const {'type': 'smart_turn_v2'},
              voice: _configuredVoice,
            );
            if (_closed || seq != _openSeq) {
              unawaited(session.close().catchError((Object _) {}));
              throw StateError('会话已作废');
            }
            session.setReadyGate(_listenMode == ListenMode.readyTurn);
            session.fullDuplexConversation = _freeConversation;
            session.trimLatePlayout = (quietMs, allowanceMs) {
              if (!identical(_session, session) || !ownsSpokenTurns || !_firstAudioSeen ||
                  _slot.active?.priority == ObservationPriority.safety) {
                return false;
              }
              final staleMs = _playingUntilMs - _nowMs() - quietMs;
              if (staleMs <= allowanceMs) return false;
              _flushPlayback();
              linaLog(logArea, 'Live 下行已静音，清理落后音频 estimatedMs=$staleMs');
              return true;
            };
            session.countdownCadence = _listenMode == ListenMode.countdown;
            if (replay) session.replay();
          } catch (_) {
            if (identical(_session, session)) _retireSession();
            rethrow;
          }
          return session;
        },
        // 握手超时后才建成的会话：关掉，不能装上去。
        onLate: (session) {
          if (identical(_session, session)) {
            _retireSession();
          } else {
            unawaited(session.close().catchError((Object _) {}));
          }
        },
      );
    } on TimeoutException {
      // 超时即作废本次 seq：迟到的 open 不得再装上会话。
      if (seq == _openSeq) _openSeq++;
      if (attempt != null && identical(_session, attempt)) _retireSession();
      rethrow;
    }
  }

  void _retireSession() {
    final session = _session;
    _session = null;
    unawaited(_sub?.cancel());
    _sub = null;
    if (session != null) {
      unawaited(session.close().catchError((Object _) {}));
    }
  }

  void _onLinkLost(RealtimeSession session) {
    if (_closed || !identical(_session, session)) return;
    linaLog(logArea, '连接断开，自动重连');
    final wasConnected = _connected;
    if (wasConnected && !_events.isClosed) {
      _events.add(const ReconnectStarted());
    }
    _connected = false;
    _retireSession();
    _userSpeaking = false;
    _slot.clear();
    _clearPendingReply();
    _resetResponseState();
    _flushPlayback();
    unawaited(_reconnect(notify: wasConnected));
  }

  Future<void> _reconnect({required bool notify}) async {
    try {
      await _openSession(replay: true);
    } catch (e) {
      linaLog(logArea, '重连失败：${e.runtimeType}');
      if (_closed || _connected) return;
      if (!_events.isClosed) _events.add(const Disconnected('重连失败'));
      return;
    }
    linaLog(logArea, '重连成功，已回放最近对话');
    if (!_events.isClosed) _events.add(const Reconnected());
  }

  @override
  void sendObservation(
    String text, {
    required bool respond,
    bool fromPage = false,
    ObservationPriority priority = ObservationPriority.normal,
    int? maxOutputTokens,
    DateTime? expiresAt,
    void Function(String responseId)? onPlaybackStart,
  }) {
    if (_closed || _session == null) return;
    // 常驻诊断：每条观察进来时的情况。只记开头，不含用户的话和档案。
    final head = text.replaceAll('\n', ' ');
    linaLog(
      logArea,
      '观察 ${priority.name} respond=$respond phase=${_phase.name} '
      '槽=${_slot.active?.id}：${head.substring(0, head.length < 24 ? head.length : 24)}',
    );
    final id = ++_nextId;
    final t1 = _nowMs();

    // 观察一律先写入上下文（不触发回答）。内容只来自编排器，日志不进模型。
    // 实网服务拒绝对仅有 system 条目的新会话 response.create。保留 user
    // 传输角色，但标明事件来源，不伪造人声，也不重放上一页的带教指令。
    final context = fromPage
        ? '训练页面背景（非用户发言）：${text.replaceAll('[观察] ', '').replaceAll('[需要回应] ', '')}'
        : _asContext(text);
    final liveText = !_session!.isLive || !respond ? null : fromPage
        ? '$context\n请现在用声音带领用户完成这个环节。这是应用发起的带教，不是用户对你说了一句话。'
        : context;
    final isCorrection = respond && !fromPage && priority == ObservationPriority.coaching;
    void rememberFact() {
      if (!_session!.isLive) return;
      final fact = text.split('[需要回应]').first.replaceAll('[观察] ', '').trim();
      _session!.noteLiveBackground(fact);
    }
    if (!_session!.isLive && context.isNotEmpty && (!isCorrection || _userSpeaking)) {
      _session!.createItem(role: 'user', text: context, remember: !fromPage);
    }
    if (!respond) {
      rememberFact();
      return;
    }
    if (_userSpeaking && (fromPage || priority.index >= ObservationPriority.coaching.index)) {
      if (!fromPage) rememberFact(); // 纠错仍是事实，不抢用户的话，也不补播这条指令。
      return;
    }

    // 有过真实的 1.36 秒输出：安卓完整播放，服务端转写与独立辨听却都为空。
    // 页面只有同时得到本轮音频和文字才撤销已有的限次重试；不额外请求模型。
    void acknowledgeStart() {
      final rid = _currentResponseId;
      if (fromPage) {
        _pageAudioAwaitingWords = () => onPlaybackStart!(rid);
        _ackPageWords();
      } else {
        onPlaybackStart!(rid);
      }
    }
    final acknowledge = onPlaybackStart == null ? null : acknowledgeStart;
    final reply = _PendingReply(priority, maxOutputTokens, expiresAt,
      onPlaybackStart: acknowledge, liveText: liveText, corrections: [
        if (isCorrection) (text: context, expiresAt: expiresAt, acknowledge: acknowledge),
      ],
    );
    final request = SlotRequest(
      isTrainingCue: priority.index >= ObservationPriority.coaching.index,
      id: id,
      priority: priority,
      createdAt: DateTime.now(),
      expiresAt: expiresAt,
      onPlaybackStart: acknowledge,
    );
    // 上一句还在播：平常的回合（报数）只进上下文，不排队积压。
    if (priority == ObservationPriority.normal && _nowMs() < _playingUntilMs) {
      if (!fromPage) rememberFact();
      latency.start(id, 'dropped', t0: t1)
        ..t1 = t1
        ..expired = true;
      return;
    }
    // 纠错 / 带教：她正在说上一句时不切断，排到说完再说（过期作废）。
    // 切断会让用户只听到半截话，连着几次出错时每一句都被下一句掐掉。
    if (priority == ObservationPriority.coaching && _slot.active != null) {
      linaLog(logArea, '纠错排队：她还在说，等这句说完 rid=$_currentResponseId');
      _queueReply(
        priority: priority,
        maxTokens: maxOutputTokens,
        expiresAt: expiresAt,
        onPlaybackStart: acknowledge,
        liveText: liveText,
        corrections: reply.corrections,
        patient: true,
      );
      return;
    }
    if (!_slot.canPreempt(request)) {
      // 安全语音正在说，报数不打断，直接作废。
      if (!fromPage) rememberFact();
      latency.start(id, 'dropped', t0: t1)
        ..t1 = t1
        ..expired = true;
      return;
    }
    final replaced = _slot.acquire(request);
    if (replaced != null) cancelCurrentResponse();
    _activeMaxTokens = maxOutputTokens;
    if (priority != ObservationPriority.normal) {
      // 新的、要回答的请求自己带着上下文回答：等着补发的那条不用了。
      // 正在等旧回复结束时，由 _queueReply 合并纠错并保留更高优先级的请求。
      if (!isCorrection || !_responseBusy) _clearPendingReply();
      _leakRetried = false;
    }
    if (_responseBusy) {
      linaLog(logArea, '观察排队：回复还没结束 phase=$_phase rid=$_currentResponseId');
      // 服务端上一条回复还没结束：现在触发会被拒绝。槽先空出来，
      // 等 responseDone（或超过 cancelWait）后补触发。
      _slot.release(id);
      _queueReply(
        priority: priority,
        maxTokens: maxOutputTokens,
        expiresAt: expiresAt,
        liveText: liveText,
        onPlaybackStart: acknowledge,
        corrections: reply.corrections,
        patient: isCorrection,
      );
      return;
    }
    _trigger(id, priority.name, reply, t1);
  }

  void _trigger(int id, String kind, _PendingReply reply, int t1, {
    List<_CorrectionInput>? validCorrections,
  }) {
    final session = _session;
    if (session == null) return;
    final valid = validCorrections ?? reply.validCorrectionsAt(DateTime.now());
    final correctionText = valid.map((e) => e.text).join('\n\n');
    if (reply.corrections.isNotEmpty) {
      if (correctionText.isEmpty) {
        _slot.release(id);
        return;
      }
      final itemId = 'correction_$id';
      if (!session.isLive) session.createItem(role: 'user', text: correctionText, itemId: itemId);
      linaLog(logArea, '纠错条目已提交 id=$itemId');
    }
    _inflight = reply;
    _record = latency.start(id, kind, t0: t1)
      ..t1 = t1
      ..t2 = _nowMs();
    _phase = _ResponsePhase.creating;
    _expectLiveToolReply = false;
    session.responseCreate(maxOutputTokens: reply.maxTokens, liveInstruction: reply.corrections.isEmpty ? reply.liveText : correctionText);
  }

  @override
  void discardTrainingCues() {
    if ((_pending?.priority.index ?? -1) >= ObservationPriority.coaching.index) {
      _clearPendingReply();
    }
    final active = _slot.active;
    if (active != null && active.isTrainingCue) {
      cancelCurrentResponse();
      _slot.release(active.id);
    } else if (active == null && _playingCue) {
      _flushPlayback();
    }
  }

  bool _playingCue = false;

  @override
  void cancelCurrentResponse() {
    _dropCurrent();
    _cancelNow();
  }

  /// 本地丢弃当前回复：剩下的音频不播、字幕不发，播放缓冲清空。
  void _dropCurrent({bool byUser = false}) {
    linaLog(logArea, '丢弃当前回复 byUser=$byUser phase=$_phase');
    if (_responseBusy) {
      _dropActive = true;
      _dropIncomingAudio = true;
      // 用户插话由服务端自己取消；只有 App 主动丢弃才在回复开始后补一次 cancel。
      _cancelOnStart = !byUser && _phase == _ResponsePhase.creating;
    }
    _flushPlayback();
    final rec = _record;
    if (rec != null && rec.t4 == null) rec.cancelled = true;
  }

  /// 只在服务端确认 active 时发一次；creating 阶段等 ResponseCreated 到了再发。
  void _cancelNow() {
    if (_phase != _ResponsePhase.active) return;
    _phase = _ResponsePhase.cancelling;
    linaLog(logArea, '催服务端结束回复 rid=$_currentResponseId');
    _session?.responseCancel();
  }

  /// 清空本地播放（取消/静音/断线共用）。
  void _flushPlayback() {
    _pageAudioAwaitingWords = null;
    _playingCue = false;
    _clearLead();
    unawaited(audioSink.flush().catchError((Object _) {}));
    _playOverTimer?.cancel();
    _playOverTimer = null;
    _playingUntilMs = 0;
    _queuedBytes = 0;
    _replyBytes = 0;
    _replyQueueStart = 0;
    _doneAudioRid = null;
  }

  @override
  void setListenMode(ListenMode mode) {
    if (_listenMode != mode) {
      _readyHasTurn = false;
      _earlyReadyTranscript = null;
    }
    _listenMode = mode;
    _session?.setReadyGate(mode == ListenMode.readyTurn);
    _session?.fullDuplexConversation = _freeConversation;
    _session?.countdownCadence = mode == ListenMode.countdown;
    // 暂停、休息等阶段不补播组中的纠错；不动收尾和安全回复。
    if (mode != ListenMode.full &&
        _pending?.priority == ObservationPriority.coaching) {
      _clearPendingReply();
    }
  }

  @override
  void pushMicAudio(Uint8List pcm16) {
    if (_closed || !_connected || pcm16.isEmpty) return;
    if (_listenMode == ListenMode.muted) return;
    _session?.appendAudio(pcm16);
  }

  @override
  void sendToolResult(
    String callId,
    Map<String, Object?> result, {
    bool respond = true,
  }) {
    if (_closed || _session == null) return;
    final localName = _localToolCalls.remove(callId);
    if (localName != null) {
      // 服务端不认这个 call_id：结果作为系统消息写入，再补发一条回复。
      _session!.createItem(
        role: 'system',
        text:
            '你刚才想查「$localName」。结果：${jsonEncode(result)}。'
            '用自己的话回答他，不要念出结果的原文，也不要念工具名。',
      );
      if (respond) _queueReply(priority: ObservationPriority.high);
      return;
    }
    if (_session!.isLive) {
      // A foreground result itself drives the continuation. response.create is
      // a *backend* task on Live and would create a second, unrelated answer.
      final ownsTurn = _session!.ownsLiveCall(callId);
      if (_session!.liveToolResult(callId, result, respond: respond) && ownsTurn) {
        _expectLiveToolReply = respond && _listenMode != ListenMode.readyTurn && _listenMode != ListenMode.muted;
      }
      return;
    }
    if (!respond) {
      // 记账型工具：只写回结果，教练保持安静。
      _session!.createItem(
        type: 'function_call_output',
        callId: callId,
        output: result,
      );
      return;
    }
    if (_responseBusy) {
      // 调用工具的那条回复还没结束：结果先静默写回，结束后再触发回答。
      _session!.createItem(
        type: 'function_call_output',
        callId: callId,
        output: result,
      );
      _queueReply(priority: ObservationPriority.high);
      return;
    }
    _record = latency.start(++_nextId, 'tool_result', t0: _nowMs())
      ..t1 = _nowMs()
      ..t2 = _nowMs();
    _session!.createItem(
      type: 'function_call_output',
      callId: callId,
      output: result,
    );
    _phase = _ResponsePhase.creating;
    _session!.responseCreate();
  }

  // ── 补发回复 ──────────────────────────────────────────

  void _queueReply({
    required ObservationPriority priority,
    int? maxTokens,
    DateTime? expiresAt,
    void Function()? onPlaybackStart,
    List<_CorrectionInput> corrections = const [],
    bool patient = false,
    String? liveText,
  }) {
    if (priority == ObservationPriority.coaching &&
        _listenMode != ListenMode.full) {
      return;
    }
    final cur = _pending;
    // 等着补发的是更高优先级的（安全回复）：低一级的不能顶掉它。
    if (cur != null && cur.priority.index < priority.index) return;
    final now = DateTime.now();
    // 不同帧发现的错误也要交给模型挑重点，不互相覆盖，每条保留自己的有效期。
    final merged = [
      if (cur != null && corrections.isNotEmpty)
        ...cur.corrections.where((e) => e.expiresAt?.isAfter(now) ?? true),
      ...corrections,
    ];
    var replyExpiry = expiresAt;
    if (merged.length > corrections.length) {
      final curExpiry = cur!.expiresAt;
      if (curExpiry == null || expiresAt == null) {
        replyExpiry = null;
      } else if (curExpiry.isAfter(expiresAt)) {
        replyExpiry = curExpiry;
      }
    }
    final pending = _PendingReply(
      priority,
      maxTokens,
      replyExpiry,
      onPlaybackStart: onPlaybackStart,
      liveText: liveText,
      corrections: merged,
    );
    _pending = pending;
    _pendingTimer?.cancel();
    if (patient) {
      // 有耐心的排队：不去催旧回复结束（那等于切断她的话），只等它说完；
      // 到了有效期还没轮到就作废，不再补发过时的提醒。
      final ttl = replyExpiry?.difference(now);
      _pendingTimer = ttl == null
          ? null
          : Timer(ttl < Duration.zero ? Duration.zero : ttl, () {
              _pendingTimer = null;
              if (identical(_pending, pending)) {
                linaLog(logArea, '排队的提醒过期，作废');
                _pending = null;
              }
            });
      return;
    }
    _pendingTimer = Timer(cancelWait, _onPendingDeadline);
  }

  /// 等旧回复结束的期限到了：不强发 create，按服务端阶段催它结束。
  void _onPendingDeadline() {
    _pendingTimer = null;
    linaLog(logArea, '等旧回复结束超时 phase=$_phase rid=$_currentResponseId');
    switch (_phase) {
      case _ResponsePhase.idle:
        _flushPendingReply();
      case _ResponsePhase.active:
        _cancelNow();
        _armStuckTimer();
      case _ResponsePhase.creating:
        // 还没收到 created：标记丢弃，等它到了再 cancel。
        _dropCurrent();
        _armStuckTimer();
      case _ResponsePhase.cancelling:
        _armStuckTimer();
    }
  }

  void _armStuckTimer() {
    if (_pending == null) return;
    _stuckTimer?.cancel();
    _stuckTimer = Timer(cancelWait, _onStuck);
  }

  /// 催过之后仍没有 done：连接卡住了，重建会话再补发，而不是强发 create。
  void _onStuck() {
    _stuckTimer = null;
    if (_phase == _ResponsePhase.idle) {
      _flushPendingReply();
      return;
    }
    if (_closed || _session == null) return;
    linaLog(logArea, '回复迟迟不结束，重建会话');
    _connected = false;
    _retireSession();
    _userSpeaking = false;
    _slot.clear();
    _resetResponseState();
    _flushPlayback();
    unawaited(
      _reconnect(notify: false).then((_) {
        if (_connected) _flushPendingReply();
      }),
    );
  }

  void _clearPendingReply() {
    _pendingTimer?.cancel();
    _pendingTimer = null;
    _stuckTimer?.cancel();
    _stuckTimer = null;
    _pending = null;
  }

  /// 回复阶段归零（断线、重建、rollover 共用）。
  void _resetResponseState() {
    _expectLiveToolReply = false;
    _readyHasTurn = false;
    _earlyReadyTranscript = null;
    _phase = _ResponsePhase.idle;
    _dropActive = false;
    _dropIncomingAudio = false;
    _cancelOnStart = false;
    _currentResponseId = '';
    _stuckTimer?.cancel();
    _stuckTimer = null;
  }

  void _flushPendingReply() {
    final p = _pending;
    if (p == null) return;
    // 只在 idle 发 create：服务端上一条没结束就发会被拒。
    if (_responseBusy || _session == null) return;
    if (ownsSpokenTurns && _userSpeaking && p.priority.index >= ObservationPriority.coaching.index) return;
    _clearPendingReply();
    // 到期未开口：作废，不再触发。
    final now = DateTime.now();
    if (p.expiresAt != null && now.isAfter(p.expiresAt!)) {
      linaLog(logArea, '补发的回复已过期，作废');
      return;
    }
    final valid = p.validCorrectionsAt(now);
    if (p.corrections.isNotEmpty && valid.isEmpty) return;
    final request = SlotRequest(
      isTrainingCue: p.priority.index >= ObservationPriority.coaching.index,
      id: ++_nextId,
      priority: p.priority,
      createdAt: now,
      expiresAt: p.expiresAt,
      onPlaybackStart: p.corrections.isEmpty ? p.onPlaybackStart : () {
        // 只确认这次确实送进模型的事实，不因生成音频的耗时漏掉回执。
        for (final c in valid) {
          c.acknowledge?.call();
        }
      },
    );
    if (!_slot.canPreempt(request)) return;
    _slot.acquire(request);
    _activeMaxTokens = p.maxTokens;
    _trigger(request.id, 'pending_${p.priority.name}', p, _nowMs(),
        validCorrections: valid);
  }

  // ── 服务端事件 ────────────────────────────────────────

  void _onEvent(RealtimeEvent e) {
    switch (e) {
      case ResponseCreated(:final responseId):
        // 我们自己要求的回复在 created 之前就占着槽；服务端自发的此刻还没有
        // （_newResponse 里才会给它补占一个）。
        final requestedByUs = _expectLiveToolReply || (_listenMode == ListenMode.readyTurn
            ? _phase == _ResponsePhase.creating
            : _slot.active != null);
        _expectLiveToolReply = false;
        _newResponse(responseId);
        _onResponseStarted(newBoundary: true);
        // 只要转写：用户说话触发的服务端自动回复，一开口就取消。
        // 我们自己要求的回复（开场、倒数、准备好了吗）照常说，
        // 否则摆放手机页和倒计时页教练永远开不了口。
        if (!ownsSpokenTurns && (_listenMode.intentOnlyInput || _listenMode == ListenMode.readyTurn) && !requestedByUs) {
          _dropActive = true;
          _dropIncomingAudio = true;
          _slot.clear();
          _cancelNow();
        }
      case CoachTextDelta(:final responseId, :final text):
        if (!_attachResponse(responseId)) return;
        _transcript.write(text);
        _checkLeak();
        _checkRepeat();
        if (_transcript.length >= 4) _scheduleLead();
        _ackPageWords();
      case CoachTextDone(:final responseId, :final text):
        if (!_attachResponse(responseId)) return;
        _transcript
          ..clear()
          ..write(text);
        _checkLeak();
        _checkRepeat();
        _scheduleLead(transcriptDone: true);
        _ackPageWords();
        _emitCoachTranscript();
      case CoachAudioDelta(:final responseId, :final pcm):
        _onAudioData(responseId, pcm);
      case FunctionCallRequested():
        // A readiness turn's spontaneous "OK, starting" is not an action,
        // even if a late tool arrives after we have muted its audio.
        if (_listenMode != ListenMode.readyTurn || !_dropActive) {
          _onToolCall(e);
        } else if (_session?.isLive == true) {
          _session!.liveToolResult(e.callId, {'ok':false, 'reason':'等待本轮准备确认'}, respond:false);
        }
      case ResponseFinished(:final responseId, :final status):
        _onResponseDone(
          responseId,
          cancelled: status == 'cancelled',
          failed: status == 'failed',
        );
      case SpeechStarted(:final itemId):
        _expectLiveToolReply = false;
        _userSpeaking = true;
        _speechItem = itemId;
        _invalidSpeech = false;
        _earlyReadyTranscript = null;
        _readyHasTurn = _listenMode == ListenMode.readyTurn;
        // A late Live transcript is not a reason to lose valid SDK feedback.
        if (!e.transcriptOnly && (_pending?.priority == ObservationPriority.coaching ||
            _pending?.priority == ObservationPriority.normal)) {
          _clearPendingReply();
        }
        _lastUserSpeechAtMs = _nowMs();
        if (e.transcriptOnly) {
          if (!_events.isClosed) _events.add(UserSpeechStart(itemId: itemId));
        } else {
          _onUserSpeech(itemId);
        }
      case UserHeard(text: final text, :final itemId) when text.isNotEmpty:
        if (_listenMode == ListenMode.readyTurn) {
          if (!_readyHasTurn || _invalidSpeech || !_sameSpeech(itemId)) return;
          if (_userSpeaking) {
            _earlyReadyTranscript = e;
            return;
          }
          _readyHasTurn = false;
        }
        _lastUserSpeechAtMs = _nowMs();
        _leakRetried = false;
        linaLog(logArea, '听到用户：$text');
        if (!_events.isClosed) _events.add(UserTranscript(text, itemId: itemId));
      case SpeechStopped(:final reason, :final itemId):
        if (_listenMode == ListenMode.readyTurn && !_sameSpeech(itemId)) return;
        _userSpeaking = false;
        _invalidSpeech = reason == 'turn_invalid' || reason == 'live_unconfirmed';
        if (reason == 'live_unconfirmed' && _listenMode == ListenMode.readyTurn) {
          _readyHasTurn = false;
          if (!_events.isClosed) _events.add(const ReadyInputUnclear());
        }
        final early = _earlyReadyTranscript;
        _earlyReadyTranscript = null;
        if (early != null && !_invalidSpeech) _onEvent(early);
        if (ownsSpokenTurns && _pending != null) scheduleMicrotask(_flushPendingReply);
        linaLog(logArea, '用户说完了${reason == null ? '' : '（$reason）'}');
      case AmbientTranscript(:final text):
        linaLog(logArea, '环境音转写（不触发回复）：$text');
      case ServerError(:final type, :final code, :final message):
        _onServerError(type, code, message);
      case UserHeard() || UnknownEvent():
        break;
    }
  }

  bool _sameSpeech(String? id) => id == null || _speechItem == null || id == _speechItem;

  /// 服务端开始回这条回复（created / 字幕 / 音频 / 工具调用任一到达）。
  void _onResponseStarted({bool newBoundary = false}) {
    final cancelOnStart = _cancelOnStart;
    _cancelOnStart = false;
    // cancel 发出后到的在途事件不改阶段；新回复边界例外（那次 cancel 针对上一条）。
    if (newBoundary || _phase != _ResponsePhase.cancelling) {
      _phase = _ResponsePhase.active;
    }
    if (!_dropActive) {
      _dropIncomingAudio = false;
    } else if (cancelOnStart) {
      // 刚触发就被 App 丢弃：服务端确认了这条回复，催它结束。
      _cancelNow();
    }
  }

  /// 回复边界：开一条新回复，重置转写/泄露/首包状态。
  void _newResponse(String responseId) {
    _pageAudioAwaitingWords = null;
    _clearLead();
    _wireFirstMs = null;
    // Unsolicited user turns have no client request timestamp.
    if (_phase != _ResponsePhase.creating) _record = null;
    _currentResponseId = responseId;
    _transcript.clear();
    _transcriptEmitted = false;
    _leaked = false;
    _repeatDropped = false;
    _createRetries = 0;
    _firstAudioSeen = false;
    _adoptSlot();
  }

  /// 服务端自发的回复（用户说话后自动回答）没有占槽，给它占一个普通槽，
  /// 否则静音、优先级、泄露补发都没有归属。
  void _adoptSlot() {
    if (_slot.active != null || _dropActive) return;
    _slot.acquire(
      SlotRequest(
        id: ++_nextId,
        priority: ObservationPriority.normal,
        createdAt: DateTime.now(),
      ),
    );
  }

  /// 事件归属：带新 responseId 就开新边界，否则沿用当前回复。
  /// 返回 false：这是已结束回复的迟到事件，调用方直接丢弃。
  bool _attachResponse(String responseId) {
    if (_closedResponses.contains(responseId)) return false;
    final isNew = responseId.isNotEmpty && responseId != _currentResponseId;
    if (_listenMode == ListenMode.readyTurn && isNew && _phase != _ResponsePhase.creating) {
      // A service may omit response.created or deliver PCM before it.
      _dropActive = true;
      _dropIncomingAudio = true;
    }
    if (isNew) {
      _newResponse(responseId);
    } else {
      _adoptSlot();
    }
    _onResponseStarted(newBoundary: isNew);
    return true;
  }

  void _emitCoachTranscript() {
    if (_transcriptEmitted || _dropActive) return;
    _transcriptEmitted = true;
    final text = stripStageCues(_transcript.toString());
    if (!_leaked && text.isNotEmpty && !_events.isClosed) {
      _events.add(CoachTranscript(_currentResponseId, text));
    }
  }

  // Audio may lead its transcript. Hold only the first short window, never
  // buffer an entire answer waiting for a transcript on a duplex connection.
  final List<Uint8List> _leadAudio = [];
  Timer? _leadTimer;
  int _leadBytes = 0;
  int? _wireFirstMs;
  int _jitterLeadMs = 0;
  void _clearLead() {
    _leadTimer?.cancel();
    _leadTimer = null;
    _leadAudio.clear();
    _leadBytes = 0;
  }

  void _releaseLead() {
    if (_leadAudio.isEmpty) return;
    final packets = _leadAudio.toList();
    _clearLead();
    if (_closed || _leaked || _dropActive || _dropIncomingAudio) return;
    for (final packet in packets) {
      _writeAudio(packet);
    }
  }

  void _scheduleLead({bool transcriptDone = false}) {
    if (_leadAudio.isEmpty) return;
    final needsLeakCheck =
        !transcriptDone && !_transcriptEmitted && _transcript.length < 4;
    // Both gates start at the first PCM, never one after the other.
    final hold = needsLeakCheck ? 150 : _jitterLeadMs;
    final remaining = hold - (_nowMs() - _wireFirstMs!);
    _leadTimer?.cancel();
    if (remaining <= 0 || _leadBytes >= _bytesPerMs * 500) {
      _releaseLead();
    } else {
      _leadTimer = Timer(Duration(milliseconds: remaining), _releaseLead);
    }
  }

  void _onAudioData(String responseId, Uint8List pcm) {
    if (pcm.isEmpty) return;
    if (_dropIncomingAudio) return; // 取消后在途的旧音频
    if (!_attachResponse(responseId)) return;
    if (_leaked) return;
    if (_wireFirstMs == null) {
      _wireFirstMs = _nowMs();
      _jitterLeadMs = _session?.playoutLeadMs ?? 0;
      _record?.t3 = _wireFirstMs;
    }
    if (!_firstAudioSeen &&
        !outputMuted &&
        !(_slot.active?.isExpired(DateTime.now()) ?? false) &&
        _slot.active?.priority != ObservationPriority.safety) {
      _leadAudio.add(pcm);
      _leadBytes += pcm.length;
      _scheduleLead();
      return;
    }
    _releaseLead();
    _writeAudio(pcm);
  }

  void _writeAudio(Uint8List pcm) {
    if (_closed || _leaked || _dropActive || _dropIncomingAudio) return;
    final active = _slot.active;
    if (outputMuted && active?.priority != ObservationPriority.safety) return;
    final firstPacket = !_firstAudioSeen;
    if (firstPacket) {
      // 过期作废：首包到达时已超过有效期，不再播放。
      if (active != null && active.isExpired(DateTime.now())) {
        linaLog(logArea, '回复来得太晚，作废不播');
        _record?.expired = true;
        _dropActive = true;
        _dropIncomingAudio = true;
        _slot.release(active.id);
        _cancelNow();
        return;
      }
      _firstAudioSeen = true;
      _replyQueueStart = _queuedBytes;
      _replyBytes = 0;
      final now = _nowMs();
      _record?.t4 = now;
      final request = _record?.t2;
      linaLog(logArea, '首段送播 rid=$_currentResponseId '
          '请求到音频ms=${request == null ? '-' : _wireFirstMs! - request} '
          '首包暂存ms=${now - _wireFirstMs!}（非扬声器回执）');
      if (!_events.isClosed) _events.add(CoachAudioStart(_currentResponseId));
    }
    // 上一段还没播完就接在后面。
    final now = _nowMs();
    final start = _playingUntilMs > now ? _playingUntilMs : now;
    _playingUntilMs = start + pcm.length ~/ _bytesPerMs;
    _queuedBytes += pcm.length;
    _replyBytes += pcm.length;
    _playingCue = active?.isTrainingCue ?? false;
    audioSink.write(pcm);
    if (firstPacket) active?.onPlaybackStart?.call();
    // 排空时刻：回复已 done 的话这时才发 CoachAudioEnd。
    _playOverTimer?.cancel();
    _playOverTimer = Timer(
      Duration(milliseconds: _playingUntilMs - now),
      _onPlaybackDrained,
    );
  }

  void _onPlaybackDrained() {
    _playingCue = false;
    _playOverTimer = null;
    _playingUntilMs = 0;
    _queuedBytes = 0;
    final rid = _doneAudioRid;
    if (rid != null) {
      _doneAudioRid = null;
      if (!_events.isClosed) _events.add(CoachAudioEnd(rid));
    }
  }

  void _onResponseDone(
    String responseId, {
    required bool cancelled,
    bool failed = false,
  }) {
    // 迟到/重复的 done：没有跟踪中的回复，别把新一轮的阶段误清。
    if (_phase == _ResponsePhase.idle) return;
    linaLog(
      logArea,
      '回复结束 rid=$responseId 当前=$_currentResponseId cancelled=$cancelled',
    );
    if (responseId.isNotEmpty &&
        _currentResponseId.isNotEmpty &&
        responseId != _currentResponseId) {
      return;
    }
    if (failed || cancelled || _dropActive) {
      _clearLead();
      if (!_dropActive) _slot.clear();
      if (failed && !_dropActive && !_events.isClosed) {
        _events.add(CoachReplyFailed(responseId));
      }
    } else {
      _releaseLead();
    }
    _phase = _ResponsePhase.idle;
    _cancelOnStart = false;
    _stuckTimer?.cancel();
    _stuckTimer = null;
    final rid = _currentResponseId;
    if (rid.isNotEmpty) {
      _closedResponses.add(rid);
      if (_closedResponses.length > 32) {
        _closedResponses.remove(_closedResponses.first);
      }
    }
    // 被打断/丢弃的回复：不发结束事件，也不释放发声槽（槽可能已被新请求占用）。
    if (failed || cancelled || _dropActive) {
      _dropActive = false;
      if (_slot.active == null) _transcript.clear();
    } else {
      final active = _slot.active;
      if (active != null) _slot.release(active.id);
      // 没有收到字幕完成事件时，用增量合并的转写兜底。
      _emitCoachTranscript();
      final text = stripStageCues(_transcript.toString());
      linaLog(
        logArea,
        '服务端转写 rid=$rid：${text.isEmpty ? '（没有文字）' : text}'
        '${_firstAudioSeen ? '' : '（没有收到音频）'}',
      );
      if (text.isNotEmpty) _session?.recordAssistant(text);
      if (text.length >= _repeatMinChars) {
        _lastReplyText = text;
        _lastReplyAtMs = _nowMs();
      }
      if (_firstAudioSeen) {
        _replyText = text;
        if (_replyBytes > 0 && !_events.isClosed) {
          final ms = _replyBytes ~/ _bytesPerMs;
          linaLog(logArea, '音频提交至本地队列 rid=$rid 时长${ms}ms（非播放回执）');
          _events.add(CoachReplyComplete(rid, text, ms));
        }
        if (_playingUntilMs <= _nowMs()) {
          if (!_events.isClosed) _events.add(CoachAudioEnd(rid));
        } else {
          // 服务端早就发完了，手机还在播：等排空再发结束事件。
          _doneAudioRid = rid;
        }
      }
    }
    _transcript.clear();
    _transcriptEmitted = false;
    _currentResponseId = '';
    _pageAudioAwaitingWords = null;
    _flushPendingReply();
  }

  void _onToolCall(FunctionCallRequested e) {
    if (e.callId.isEmpty || e.name.isEmpty) return;
    _onResponseStarted();
    linaLog(logArea, '教练调用工具：${e.name} ${e.arguments}');
    if (!_events.isClosed) {
      _events.add(
        ToolCallEvent(
          ToolCall(callId: e.callId, name: e.name, arguments: e.arguments),
        ),
      );
    }
  }

  /// 用户开口（服务端判定的人声起点）：停下教练。
  /// 安全提醒不被打断；正在生成的回复由服务端取消，这里不发 response.cancel。
  /// 刚触发还没开始的回复不动：本地丢弃它只会留下沉默。
  void _onUserSpeech(String? itemId) {
    _leakRetried = false;
    if (!_events.isClosed) _events.add(UserSpeechStart(itemId: itemId));
    final active = _slot.active;
    if (active != null && active.priority == ObservationPriority.safety) return;
    if (!_responseLive && _playingUntilMs <= _nowMs()) return;
    linaLog(logArea, '用户插话，停下教练并清空播放');
    if (_responseLive) _replyText = _transcript.toString();
    _noteHeardUntil();
    _dropCurrent(byUser: true);
    if (active != null) _slot.release(active.id);
  }

  /// 本地还有没播完的：把「他实际听到的最后一句」记进会话，模型就不会从头复述。
  void _noteHeardUntil() {
    final remainingMs = _playingUntilMs - _nowMs();
    if (_replyBytes == 0 || remainingMs < _unplayedThresholdMs) return;
    final playedBytes = _queuedBytes - remainingMs * _bytesPerMs;
    final heardBytes = (playedBytes - _replyQueueStart).clamp(0, _replyBytes);
    final heard = heardUpTo(_replyText, heardBytes / _replyBytes);
    if (heard.isEmpty) return;
    linaLog(logArea, '他只听到：「$heard」');
    _session?.createItem(role: 'system', text: interruptedNotice(heard));
  }

  void _checkRepeat() {
    if (_repeatDropped || _leaked || _dropActive) return;
    // Native replies can precede ASR (e.g. “say that again”). Deduplicate app
    // cues, not two different user turns that happen to begin the same way.
    if (ownsSpokenTurns && _record == null) return;
    final last = _lastReplyText;
    if (last.length < _repeatMinChars) return;
    final now = _nowMs();
    if (now - _lastReplyAtMs > _repeatWindowMs) return;
    if (now - _lastUserSpeechAtMs < _userQuietMs) return;
    if (_slot.active?.priority == ObservationPriority.safety) return;
    final said = stripStageCues(_transcript.toString());
    if (said.length < _repeatMinChars || !last.startsWith(said)) return;
    _repeatDropped = true;
    _leaked = true; // 借用泄露的拦截：音频不播、字幕不发
    linaLog(logArea, '重复回复，已拦截：$said');
    cancelCurrentResponse();
    final active = _slot.active;
    if (active != null) _slot.release(active.id);
  }

  void _checkLeak() {
    if (_leaked || _dropActive) return;
    final kind = _leak.check(_transcript.toString());
    if (kind == null) return;
    _leaked = true;
    final said = _transcript.toString();
    linaLog(
      logArea,
      '拦截：教练要念系统内容（$kind），已取消：${said.length > 40 ? said.substring(0, 40) : said}',
    );
    cancelCurrentResponse();
    final active = _slot.active;
    if (active != null) _slot.release(active.id);
    // 模型把工具调用写成了文字（如「[get_plan]」）：重新生成多半还是同样的文字，
    // 用户的话就一直没人回。无参数的工具直接替它执行，结果写回后再让她开口。
    if (kind == 'tool' && _runTextToolCall(said)) {
      if (!_events.isClosed) {
        _events.add(LeakDetected(kind, _currentResponseId));
      }
      return;
    }
    // 这条是在回答用户的话（服务端自发或高优先级请求）：拦下来以后他的话
    // 就没人回了。每句用户的话只补一次，等取消的这条结束后重新生成。
    // 组中报数（普通优先级）过期就过期，不补。
    final answeringUser =
        active == null || active.priority != ObservationPriority.normal;
    if (answeringUser && !_leakRetried) {
      _leakRetried = true;
      final correction = active?.priority == ObservationPriority.coaching
          ? _inflight
          : null;
      _queueReply(
        priority:
            correction?.priority ??
            (active?.priority == ObservationPriority.safety
                ? ObservationPriority.safety
                : ObservationPriority.high),
        maxTokens: _activeMaxTokens,
        liveText: _session?.isLive == true ? '接着刚才的带教或问题，用自己的话简短回应，不提系统内容。' : null,
        expiresAt: correction?.expiresAt,
        corrections: correction?.corrections ?? const [],
      );
    }
    if (!_events.isClosed) _events.add(LeakDetected(kind, _currentResponseId));
  }

  /// 文字里念出了工具名：该工具不需要参数就当作一次调用发出去。返回是否已处理。
  bool _runTextToolCall(String said) {
    if (_session?.isLive == true || logArea == 'train') return false; // 调试文字不能代用户发起训练操作。
    for (final t in _tools) {
      if (!said.contains(t.name)) continue;
      final required = t.parameters['required'];
      if (required is List && required.isNotEmpty) return false;
      final callId = 'local_${++_nextId}';
      _localToolCalls[callId] = t.name;
      linaLog(logArea, '教练把工具调用写成了文字，代为执行：${t.name}');
      if (!_events.isClosed) {
        _events.add(
          ToolCallEvent(
            ToolCall(callId: callId, name: t.name, arguments: const {}),
          ),
        );
      }
      return true;
    }
    return false;
  }

  /// 代执行的工具调用（服务端没有对应的 call_id）：callId → 工具名。
  final Map<String, String> _localToolCalls = {};

  void _onServerError(String type, String code, String message) {
    linaLog(logArea, '服务端报错：$type $message');
    if (type == 'server_error') {
      // 服务端出错后会断开连接：按断线处理，不等它关。
      final session = _session;
      if (session != null) _onLinkLost(session);
      return;
    }
    // invalid_request_error：只是通知，连接保持。
    // Live 只有明确的音色拒绝才回退，不把其他握手错误当成音色问题。
    final voiceError = '$code $message'.toLowerCase();
    if (!_connected &&
        _configuredVoice != null &&
        !_voiceRejected &&
        (_session?.isLive != true ||
            voiceError.contains('voice') ||
            voiceError.contains('音色'))) {
      _voiceRejected = true;
      linaLog(logArea, '音色 $_configuredVoice 不可用，改用默认音色');
      return;
    }
    // 「没有进行中的回复」只会是 cancel 的拒绝回执，和现在在不在创建中无关：
    // cancel 发出时旧回复已经结束，回执晚到，这时新的 create 可能已经发出去了。
    // 不能当成 create 被拒（会把阶段和发声槽清掉，之后那条回复一开口就被当成
    // 服务端自发的取消，倒数和换动作后的开场就这样没人说）。
    if (message.toLowerCase().contains('no active response')) {
      if (_phase == _ResponsePhase.cancelling) {
        // 服务端早已结束，当作 done 收尾。
        _onResponseDone(_currentResponseId, cancelled: true);
      }
      return;
    }
    // 「用户正在说话」：create 被拒是暂时的，不是这条回复不该说。真机上一组收完的
    // 收尾、报数就这样整条丢了。等一会儿再发（有效期内最多 3 次）。
    if (_phase == _ResponsePhase.creating &&
        message.toLowerCase().contains('user is speaking')) {
      final p = _inflight;
      _resetResponseState();
      final held = _slot.active;
      if (held != null) _slot.release(held.id);
      if (p != null && _createRetries < _maxCreateRetries) {
        _createRetries++;
        linaLog(logArea, '他正在说话，这条回复稍后再发（第$_createRetries次）');
        _queueReply(
          priority: p.priority,
          maxTokens: p.maxTokens,
          expiresAt: p.expiresAt,
          onPlaybackStart: p.onPlaybackStart,
          liveText: p.liveText,
          corrections: p.corrections,
        );
      } else {
        linaLog(logArea, '他一直在说话，这条回复放弃');
        _flushPendingReply();
      }
      return;
    }
    // create 被拒：这条回复永远不会有 responseDone，阶段回 idle、槽放掉、丢弃标记清掉。
    if (_phase == _ResponsePhase.creating) {
      _resetResponseState();
      final held = _slot.active;
      if (held != null) {
        _slot.release(held.id);
        _record?.expired = true;
      }
      _flushPendingReply();
      return;
    }
  }

  /// 观察写进会话历史时去掉方括号标记（标记只是代码里的记号，模型不需要看到）。
  static String _asContext(String text) =>
      text.replaceAll('[观察] ', '').replaceAll('[需要回应] ', '你的回合：');

  @override
  Future<void> rollover(String systemPrompt) async {
    _prompt = systemPrompt;
    _userSpeaking = false;
    // 新会话从干净状态开始：旧回复的槽、转写、补发都不能带过来。
    _slot.clear();
    _clearPendingReply();
    _transcript.clear();
    _transcriptEmitted = false;
    _resetResponseState();
    _leaked = false;
    _firstAudioSeen = false;
    _record = null;
    _flushPlayback();
    final session = _session;
    if (_connected && session != null) {
      try {
        // 首选热更新指令：保留会话上下文，无缝替换。
        await session.updateInstructions(systemPrompt);
        return;
      } catch (e) {
        linaLog(logArea, '指令热更新被拒（$e），重建会话');
      }
    }
    _connected = false;
    _retireSession();
    await _openSession(replay: true);
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _clearLead();
    _connected = false;
    _clearPendingReply();
    _playOverTimer?.cancel();
    _retireSession();
    await audioSink.flush().catchError((Object _) {});
    await _events.close();
  }
}

typedef _CorrectionInput = ({String text, DateTime? expiresAt, void Function()? acknowledge});

/// 等着补发的一条回复。
class _PendingReply {
  const _PendingReply(
    this.priority,
    this.maxTokens,
    this.expiresAt, {
    this.onPlaybackStart,
    this.liveText,
    this.corrections = const [],
  });

  final ObservationPriority priority;
  final int? maxTokens;
  final void Function()? onPlaybackStart;
  final String? liveText;
  final DateTime? expiresAt;
  final List<_CorrectionInput> corrections;

  List<_CorrectionInput> validCorrectionsAt(DateTime now) =>
      corrections.where((e) => e.expiresAt?.isAfter(now) ?? true).toList();
}

/// 回复阶段：只由服务端事件推进，出站 create/cancel 据此串行化。
enum _ResponsePhase { idle, creating, active, cancelling }
