import 'live_endpoint.dart';
import 'legacy_socket.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_lina/coach/countdown_cues.dart' show liveCountdownStep;
import 'package:flutter_lina/models/qwen_live_credential.dart';
import 'package:flutter_lina/utils/lina_log.dart';
import 'package:flutter_lina/voice/audio_route.dart';
import 'package:flutter_lina/voice/live/audio_sink.dart';
import 'package:flutter_lina/voice/live/pcm_player_sink.dart';
import 'package:flutter_lina/voice/live/credential_retry.dart'
    show connectWithCredentialRetry, liveConnectTimeout;
import 'package:flutter_lina/voice/live/heard_up_to.dart';
import 'package:flutter_lina/voice/live/latency_log.dart';
import 'package:flutter_lina/voice/live/leak_detector.dart';
import 'package:flutter_lina/voice/live/live_bridge.dart';
import 'live_session.dart';
import 'live_delegation.dart';
import 'package:flutter_lina/voice/live/live_socket.dart';
import 'package:flutter_lina/voice/live/voice_slot.dart';

/// 去掉模型自己编的舞台提示，比如“[说话]”“【停顿】”“（笑）”。
///
/// 真机实测她的转写里出现了“[说话] 嗯，对……”。这不是我们的系统标记，
/// 不当成泄露取消回复（会把她的结束语一起掐掉），只从文字里去掉，
/// 免得进记忆、进对话框。最多 6 个字、不含空格的才算标签。
String stripStageCues(String text) => text
    .replaceAll(RegExp(r'[\[【（(][^\]】）)\s]{1,6}[\]】）)]'), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim()
    .replaceFirst(RegExp(r'^[，,。、；;：:！!？?\s]+'), '');

/// 24kHz 16bit 单声道：每毫秒 48 字节。
const _bytesPerMs = 48;

/// 本地还剩这么多没播，才算“他没听完”（尾音不算）。
const _unplayedThresholdMs = 200;

/// 千问实时语音（Live WebSocket）的会话桥：训练页与通话页共用。
class QwenLiveBridge implements LiveBridge, TransientCueControl, ForegroundTurnControl, InstructionPageBoundary, LiveReadyContinuation, SetProgressContext, WorkoutTransitionFeedback {
  QwenLiveBridge({
    required this.audioSink,
    TransportFactory? transportFactory,
    Future<QwenLiveCredential> Function({bool forceRefresh})?
    credentialFetch,
    this.model = defaultLiveModel,
    this.cancelWait = const Duration(milliseconds: 1500),
    this.silenceYieldWait = const Duration(milliseconds: 1100),
    this.connectTimeout = liveConnectTimeout,
    this.logArea = 'train',
    this.mediaSpeakerEchoGuard = false,
    this.speakerEchoTailMs = 1550,
    LeakDetector? leakDetector,
    LatencyLog? latencyLog,
    int Function()? nowMs,
  }) : _transportFactory = transportFactory ?? openQwenSocket,
       _credentialFetch = credentialFetch ?? fetchLiveCredential,
       _leakOverride = leakDetector,
       latency = latencyLog ?? LatencyLog(),
       _nowMs = nowMs ?? _defaultClock();

  final TransportFactory _transportFactory;
  final Future<QwenLiveCredential> Function({bool forceRefresh})
  _credentialFetch;
  final AudioSink audioSink;
  String? _setProgress;
  @override
  void stageSetProgress(String fact) {
    _setProgress = _asContext(fact);
  }
  final LatencyLog latency;
  final int Function() _nowMs;

  /// 日志分区：train / call。
  final String logArea;

  /// 媒体外放回声防护（训练带练走媒体外放通道 USAGE_MEDIA、不进系统通话模式时开启）：
  /// 当未佩戴耳机（外放）且扬声器正在发出教练人声及房间混响尾音时，上行送静音帧防自激回声；
  /// 戴耳机时（AudioOutputRoute.headset）自动关闭防护，保持全双工随时插话。
  final bool mediaSpeakerEchoGuard;

  /// 外放发声结束后继续上行静音帧的声学尾音窗口（覆盖 Android AudioTrack 硬件缓冲排空、房间混响与 AudioRecord 采集队列延迟）。
  final int speakerEchoTailMs;

  final String model;

  /// Rebuild from the current workout even on an internal WebSocket reconnect.
  String Function()? currentInstructions;
  LiveTaskHandler? onLiveTask;

  /// 等旧回复 responseDone 的最长时间；到期先催服务端结束，仍卡住就重建会话。
  final Duration cancelWait;

  /// 组中非强制观察轮（normal / coaching）未收到输出时，让出发声槽的等待窗口。
  /// 到期只释放槽位与 creating 状态，不发取消也不屏蔽迟到音频（慢网晚到的语音仍能正常播）。
  final Duration silenceYieldWait;

  /// 握手超时；超时不重试，迟到的连接关掉。
  final Duration connectTimeout;

  /// 用户按了「教练静音」：模型照常运行，只是不出声（计数和纠错不受影响）。
  /// 安全提醒除外，仍然播放。
  bool outputMuted = false;

  /// 设置静音。静音时停掉正在播的那一句，但安全提醒正在说时不打断它。
  void setOutputMuted(bool muted) {
    outputMuted = muted;
    if (!muted) return;
    if (_slot.active?.priority == ObservationPriority.safety || _playingSafety) {
      return;
    }
    _flushPlayback();
  }

  final _events = StreamController<BridgeEvent>.broadcast();
  final _slot = VoiceSlot();
  final _transcript = StringBuffer();

  /// 最近 10 轮对话，重连和 rollover 时交给新会话回放。
  final _history = <Map<String, Object?>>[];

  final LeakDetector? _leakOverride;
  LeakDetector _leak = LeakDetector();
  LiveSession? _session;
  StreamSubscription<LiveEvent>? _sub;
  List<ToolDef> _tools = const [];
  String _prompt = '';
  int _nextId = 0;
  bool _closed = false;
  bool _connected = false;
  bool _instructionSent = false;
  Future<bool>? _instructionHandoff;

  /// 建连序号：并发重连/rollover 时，晚到的那条已经过时。
  int _openSeq = 0;

  /// 为应用观察新建无污染连接时的预热备选会话、轮换代际与过渡收音缓冲。
  LiveSession? _standby;
  int _standbyHistoryCount = 0;
  int _standbyBgCount = 0;
  bool _warmingStandby = false;
  int _standbyGen = 0;
  bool _singleSharedTransport = false;
  bool _hasLiveMic = false;
  int _promptRotationSeq = 0;
  bool _rotatingForPrompt = false;
  final List<Uint8List> _handoffMicFrames = [];
  bool _handoffMicHasVoice = false;

  ListenMode _listenMode = ListenMode.full;

  bool get _freeConversation =>
      _listenMode == ListenMode.full || _listenMode == ListenMode.intentOnly;
  @override
  bool get ownsSpokenTurns => _session != null && _freeConversation;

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

  /// 当前正在生成的回复参数：泄露补发时沿用其纠错上下文与优先级。
  _PendingReply? _inflight;

  // ── 同一句话不说第二遍 ─────────────────────────────────
  //
  // 真机上教练把上一组的收尾原样又说了一遍；检测一抖，「别跑了」连说十几次。
  // 提示词管不住，这里本地拦：新回复的字幕开头和上一条几乎一字不差，就当场取消。
  // 不用转写相似度裁决组中教学；用户再问、安全提醒、短句（倒数）也不拦。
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
  ({String call, void Function(String) start, DateTime? expires})? _readyReceipt;
  String? _readyReplyId;
  final _countdownSubtitles = <CoachCountdownProgress>[];

  void _publishCountdownSubtitles({bool completed = false}) {
    if (!_firstAudioSeen || _listenMode != ListenMode.countdown || _dropActive || _leaked) return;
    final submittedMs = _replyBytes ~/ _bytesPerMs;
    while (_countdownSubtitles.isNotEmpty &&
        (completed
            ? submittedMs + 80 >= _countdownSubtitles.first.offsetMs
            : submittedMs >= _countdownSubtitles.first.offsetMs + 160)) {
      if (!_events.isClosed) _events.add(_countdownSubtitles.first);
      _countdownSubtitles.removeAt(0);
    }
  }


  int? _lastReadyMicMs;
  bool _monitorReadyMic = false;
  AudioOutputRoute currentAudioRoute = AudioOutputRoute.unknown;
  int _speakerEchoTailUntilMs = 0;
  String _lastEchoRefNorm = '';
  int _lastEchoRefUntilMs = 0;
  int _suppressSelfEchoUntilMs = 0;
  bool _currentResponseRequestedByUs = false;
  static final _userCommandGuardPattern = RegExp(
    r'(暂停|停下|先停|继续|恢复|再试|等一|等等|跳过|换个|结束|不练|疼|痛|不舒服|公斤|重量|几个|几下|几组|休息|再说|听不清|没)',
  );

  static String _normEchoText(String s) =>
      s.replaceAll(RegExp(r'[^\u4e00-\u9fffA-Za-z0-9]'), '');

  bool _isResidualSpeakerSelfEcho(String heard) {
    if (!mediaSpeakerEchoGuard ||
        currentAudioRoute == AudioOutputRoute.headset ||
        _monitorReadyMic ||
        _nowMs() > _lastEchoRefUntilMs ||
        _lastEchoRefNorm.length < 2) {
      return false;
    }
    final norm = _normEchoText(heard);
    if (norm.length < 2 || norm.length > 8) return false;
    if (_userCommandGuardPattern.hasMatch(norm)) return false;
    return _lastEchoRefNorm.endsWith(norm);
  }
  double _micNoiseFloor = 80.0;
  double _playbackEchoFloor = 120.0;
  int _replyFirstAudioAtMs = -1000000;
  int _voicedMicFramesSinceReplyStart = 0;
  int _bargeInScore = 0;
  String _bargeInCutRid = '';
  int _consecutiveVoicedMicFrames = 0;
  int? _lastUplinkVoiceMs;
  Timer? _uplinkHoldTimer;
  static const _uplinkTurnHoldMs = 2100;

  bool get _uplinkTurnPending =>
      _userSpeaking ||
      (_lastUplinkVoiceMs != null &&
          _nowMs() - _lastUplinkVoiceMs! < _uplinkTurnHoldMs);

  void _holdUplinkTurn() {
    _lastUplinkVoiceMs = _nowMs();
    _uplinkHoldTimer?.cancel();
    _uplinkHoldTimer = Timer(
      const Duration(milliseconds: _uplinkTurnHoldMs + 20),
      () {
        _uplinkHoldTimer = null;
        if (!_closed && _connected) _flushPendingReply();
      },
    );
  }

  void _clearUplinkVoiceHold() {
    _lastUplinkVoiceMs = null;
    _consecutiveVoicedMicFrames = 0;
    _uplinkHoldTimer?.cancel();
    _uplinkHoldTimer = null;
  }

  @override
  void listenForReadyAnswer() {
    _lastReadyMicMs = null;
    _monitorReadyMic = true;
  }

  @override
  bool get recentlySentReadyAudio => _lastReadyMicMs != null && _nowMs() - _lastReadyMicMs! <= 3500;

  @override
  bool ownsReadyCall(String callId) => _session?.ownsLiveCall(callId) == true;

  @override
  void expectReadyAudio(String callId, void Function(String)? onStart, DateTime? expiresAt) {
    _readyReplyId = null;
    _readyReceipt = onStart != null && ownsReadyCall(callId)
        ? (call: callId, start: onStart, expires: expiresAt) : null;
  }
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
  static List<Map<String, Object?>> toLiveTools(List<ToolDef> tools) => [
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
    await _connectOnce(replay: replay);
    _connected = true;
  }

  Future<void> _connectOnce({required bool replay}) async {
    final seq = ++_openSeq;
    LiveSession? attempt;
    try {
      await connectWithCredentialRetry<LiveSession>(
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
          final session = LiveSession(
            transport: transport,
            spokenConversation: true,
            history: _history,
            onLiveTask: onLiveTask,
            logArea: logArea,
          );
          attempt = session;
          _session = session;
          _sub = session.events.listen(_onEvent);
          session.closed.then((_) => _onLinkLost(session));
          try {
            final base = replay ? (currentInstructions?.call() ?? _prompt) : _prompt;
            final recent = replay
                ? _history
                    .map((m) => {'角色': m['role'], '内容': m['content']})
                    .toList()
                : const [];
            await session.configure(
              instructions: recent.isEmpty
                  ? base
                  : '$base\n最近对话仅作背景，不要重播：${jsonEncode(recent)}',
              tools: toLiveTools(_tools),
            );
            if (_closed || seq != _openSeq) {
              unawaited(session.close().catchError((Object _) {}));
              throw StateError('会话已作废');
            }
            session.fullDuplexConversation = _freeConversation;
            session.trimLatePlayout = (quietMs, allowanceMs) {
              if (!identical(_session, session) || !ownsSpokenTurns || _listenMode == ListenMode.countdown || !_firstAudioSeen ||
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
    _instructionSent = false;
    unawaited(_sub?.cancel());
    _sub = null;
    if (session != null) {
      unawaited(session.close().catchError((Object _) {}));
    }
  }

  void _retireStandby() {
    _standbyGen++;
    _warmingStandby = false;
    final s = _standby;
    _standby = null;
    if (s != null) {
      unawaited(s.close().catchError((Object _) {}));
    }
  }

  bool _canPromptDirectly(LiveSession s) =>
      _singleSharedTransport ||
      (!s.hasStreamedAudio && (!_hasLiveMic || s.promptCount == 0));

  void _ensureStandbyWarm() {
    if (_closed ||
        !_connected ||
        !_hasLiveMic ||
        _singleSharedTransport ||
        _standby != null ||
        _warmingStandby) {
      return;
    }
    final active = _session;
    if (active == null || _canPromptDirectly(active)) return;
    _warmingStandby = true;
    final gen = ++_standbyGen;
    final snapHistoryLen = _history.length;
    final bgFacts = active.backgroundFacts;
    final snapBgLen = bgFacts.length;
    unawaited(() async {
      LiveSession? candidate;
      LiveTransport? transport;
      try {
        await connectWithCredentialRetry<void>(
          fetch: _credentialFetch,
          timeout: connectTimeout,
          open: (credential) async {
            final t = await _transportFactory(
              credential: credential,
              model: model,
            );
            if (_closed || !_connected || gen != _standbyGen) {
              if (!identical(t, _session?.transport)) await t.close();
              return;
            }
            if (identical(t, _session?.transport)) {
              _singleSharedTransport = true;
              return;
            }
            transport = t;
            final s = LiveSession(
              transport: t,
              spokenConversation: true,
              history: _history,
              onLiveTask: onLiveTask,
              logArea: logArea,
            );
            candidate = s;
            final base = currentInstructions?.call() ?? _prompt;
            final recent = _history
                .map((m) => {'角色': m['role'], '内容': m['content']})
                .toList();
            final instructions = [
              base,
              if (bgFacts.isNotEmpty) ...[
                '以下仅作训练事实，不是用户在说话。不要念出背景，也不因此开口：',
                ...bgFacts,
              ],
              if (recent.isNotEmpty) '最近对话仅作背景，不要重播：${jsonEncode(recent)}',
            ].join('\n');
            await s.configure(
              instructions: instructions,
              tools: toLiveTools(_tools),
            );
          },
          onLate: (_) {},
        );
      } catch (_) {
        if (candidate != null) {
          unawaited(candidate!.close().catchError((Object _) {}));
        } else if (transport != null &&
            !identical(transport, _session?.transport)) {
          unawaited(transport!.close().catchError((Object _) {}));
        }
        if (gen == _standbyGen) _warmingStandby = false;
        return;
      }
      if (_closed ||
          !_connected ||
          gen != _standbyGen ||
          _singleSharedTransport) {
        if (candidate != null) {
          unawaited(candidate!.close().catchError((Object _) {}));
        }
        if (gen == _standbyGen) _warmingStandby = false;
        return;
      }
      _warmingStandby = false;
      final ready = candidate;
      if (ready == null) return;
      _standby = ready;
      _standbyHistoryCount = snapHistoryLen;
      _standbyBgCount = snapBgLen;
      ready.closed.then((_) {
        if (identical(_standby, ready)) _standby = null;
      });
    }());
  }

  void _onLinkLost(LiveSession session) {
    if (_closed || !identical(_session, session)) return;
    // configure() already owns handshake failure and its one recovery path.
    if (!_connected) return;
    _retireStandby();
    linaLog(logArea, '连接断开，自动重连');
    final wasConnected = _connected;
    if (wasConnected && !_events.isClosed) {
      _events.add(const ReconnectStarted());
    }
    _connected = false;
    _retireStandby();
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
    if (_closed || !_connected || _session == null) return;
    // 常驻诊断：每条观察进来时的情况。只记开头，不含用户的话和档案。
    final head = text.replaceAll('\n', ' ');
    linaLog(
      logArea,
      '观察 ${priority.name} respond=$respond phase=${_phase.name} '
      '槽=${_slot.active?.id}：${head.substring(0, head.length < 24 ? head.length : 24)}',
    );
    final id = ++_nextId;
    final t1 = _nowMs();

    // 静默观察刷新到 Live 背景指令；需要开口的观察经 user 条目触发前台语音，
    // 标明事件来源，不伪造人声，也不重放上一页的带教指令。
    final context = fromPage
        ? '训练页面背景（非用户发言）：${text.replaceAll('[观察] ', '').replaceAll('[需要回应] ', '')}'
        : _asContext(text);
    final liveText = !respond
        ? null
        : fromPage
        ? '$context\n请现在用声音带领用户完成这个环节。这是应用发起的带教，不是用户对你说了一句话。'
        : context;
    final isCorrection =
        respond && !fromPage && priority == ObservationPriority.coaching;
    void rememberFact() {
      final fact = text.split('[需要回应]').first.replaceAll('[观察] ', '').trim();
      _session!.noteLiveBackground(fact);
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
      onPlaybackStart: acknowledge, liveText: liveText, fromPage: fromPage, corrections: [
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
    // 上一句还在播，或上行刚采集到连续人声、正等待双工网关转写/工具触发：平常报数只进上下文。
    if (priority == ObservationPriority.normal &&
        (_nowMs() < _playingUntilMs ||
            (!fromPage && ownsSpokenTurns && _uplinkTurnPending))) {
      if (!fromPage) rememberFact();
      latency.start(id, 'dropped', t0: t1)
        ..t1 = t1
        ..expired = true;
      return;
    }
    // 纠错 / 带教：她正在说上一句（或上一条也是带教/高优），或用户正开口插话等待服务端转写时，
    // 不立即轮换底层会话切断上行语音，排到当前话轮落定再说（过期作废）。
    // 若当前占槽的只是一条尚未出声的普通报数观察且无上行人声，则允许纠错直接抢占。
    final activeSlot = _slot.active;
    final holdForUplink = !fromPage && ownsSpokenTurns && _uplinkTurnPending;
    final normalUnspoken =
        activeSlot?.priority == ObservationPriority.normal &&
        !_firstAudioSeen &&
        _nowMs() >= _playingUntilMs;
    if (priority == ObservationPriority.coaching &&
        (holdForUplink || (activeSlot != null && !normalUnspoken))) {
      linaLog(logArea, '纠错排队：等待当前话轮或上行人声落定 rid=$_currentResponseId');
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
    if (!_slot.canPreempt(request) ||
        (_playingSafety && priority != ObservationPriority.safety)) {
      // 安全语音正在说，报数或普通切换不打断，直接作废。
      if (!fromPage) rememberFact();
      latency.start(id, 'dropped', t0: t1)
        ..t1 = t1
        ..expired = true;
      return;
    }
    final replaced = _slot.acquire(request);
    final staleUnplayed =
        priority.index <= ObservationPriority.high.index &&
        (_responseBusy || _nowMs() < _playingUntilMs);
    if (replaced != null || staleUnplayed) cancelCurrentResponse();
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
        fromPage: fromPage,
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
      linaLog(logArea, '纠错条目已提交 id=correction_$id');
    }
    _inflight = reply;
    if (reply.fromPage) _instructionSent = true;
    _record = latency.start(id, kind, t0: t1)
      ..t1 = t1
      ..t2 = _nowMs();
    _phase = _ResponsePhase.creating;
    _expectLiveToolReply = false;
    final optionalInSet = reply.optionalInSet;
    final hasCorrections = reply.corrections.isNotEmpty;
    final observation = !hasCorrections ? reply.liveText : correctionText;
    final promptText = optionalInSet && observation != null
        ? [
            ?_setProgress,
            hasCorrections
                ? '此刻新发生的现场动作纠错观察（请直接用简短自然的一句话提醒他调整身体动作，不念内部标签）：$observation'
                : '现场动作观察：$observation',
          ].join('\n')
        : observation;
    final correctionWait = silenceYieldWait == const Duration(milliseconds: 1100)
        ? const Duration(milliseconds: 2200)
        : silenceYieldWait;
    final timeout = optionalInSet
        ? (hasCorrections ? correctionWait : silenceYieldWait)
        : const Duration(seconds: 7);
    if (_canPromptDirectly(session)) {
      session.promptObservation(
        promptText,
        noOutputTimeout: timeout,
        silentYield: optionalInSet,
      );
      if (_hasLiveMic) _ensureStandbyWarm();
      return;
    }
    final readyStandby = _standby;
    if (readyStandby != null && readyStandby.canPromptCleanly) {
      _standby = null;
      _standbyGen++;
      _warmingStandby = false;
      final latestBg = session.backgroundFacts;
      if (latestBg.length > _standbyBgCount) {
        final deltaBg = latestBg.sublist(_standbyBgCount);
        readyStandby.stageContext(
          '最新训练背景（非用户发言）：${deltaBg.join('；')}',
        );
      }
      if (_history.length > _standbyHistoryCount) {
        final deltaHist = _history
            .sublist(_standbyHistoryCount)
            .map((m) => {'角色': m['role'], '内容': m['content']})
            .toList();
        readyStandby.stageContext(
          '刚结束的近期对话（仅作衔接背景，不要重复念出）：${jsonEncode(deltaHist)}',
        );
      }
      _installCleanSuccessorAndPrompt(
        oldSession: session,
        successor: readyStandby,
        promptText: promptText,
        noOutputTimeout: timeout,
        silentYield: optionalInSet,
      );
      return;
    }
    unawaited(
      _deliverPromptCleanly(
        slotId: id,
        reply: reply,
        promptText: promptText,
        noOutputTimeout: timeout,
        silentYield: optionalInSet,
      ),
    );
  }

  void _installCleanSuccessorAndPrompt({
    required LiveSession oldSession,
    required LiveSession successor,
    required String? promptText,
    required Duration noOutputTimeout,
    required bool silentYield,
    List<Uint8List> bufferedMic = const [],
  }) {
    for (final staged in oldSession.takeStagedContext()) {
      successor.stageContext(staged);
    }
    final wasInstructionSent = _instructionSent;
    _retireSession();
    // 旧会话销毁后不再发 SpeechStopped，须同步复位 _userSpeaking，避免后续组内纠错与报数被误判为用户仍在说话而静默丢弃。
    _userSpeaking = false;
    _instructionSent = wasInstructionSent;
    _session = successor;
    _sub = successor.events.listen(_onEvent);
    successor.closed.then((_) => _onLinkLost(successor));
    successor.fullDuplexConversation = _freeConversation;
    successor.trimLatePlayout = (quietMs, allowanceMs) {
      if (!identical(_session, successor) ||
          !ownsSpokenTurns ||
          _listenMode == ListenMode.countdown ||
          !_firstAudioSeen ||
          _slot.active?.priority == ObservationPriority.safety) {
        return false;
      }
      final staleMs = _playingUntilMs - _nowMs() - quietMs;
      if (staleMs <= allowanceMs) return false;
      _flushPlayback();
      linaLog(logArea, 'Live 下行已静音，清理落后音频 estimatedMs=$staleMs');
      return true;
    };
    successor.countdownCadence = _listenMode == ListenMode.countdown;
    successor.promptObservation(
      promptText,
      noOutputTimeout: noOutputTimeout,
      silentYield: silentYield,
    );
    for (final frame in bufferedMic) {
      successor.appendAudio(frame);
    }
  }

  /// 千问 Live 双工连接一旦开始发送 `input_audio.append` 或已写入过一条 `message`，
  /// 再向同一连接写入 `session.item.create(message)` 会导致后续前台 `function_call_output`
  /// 被网关以 `invalid_value` 拒绝。对新连接在首帧上行音频之前先写入单条观察提示，
  /// 可保证每次带教与后续所有语音控制/查询工具回传 100% 无协议污染。
  Future<void> _deliverPromptCleanly({
    required int slotId,
    required _PendingReply reply,
    required String? promptText,
    required Duration noOutputTimeout,
    required bool silentYield,
  }) async {
    final oldSession = _session;
    if (oldSession == null || _closed) return;
    final rotSeq = ++_promptRotationSeq;
    final openAtStart = _openSeq;
    _rotatingForPrompt = true;
    _handoffMicFrames.clear();
    _handoffMicHasVoice = false;
    LiveSession? nextSession;
    LiveTransport? nextTransport;
    var reusedExisting = false;
    try {
      await connectWithCredentialRetry<void>(
        fetch: _credentialFetch,
        timeout: connectTimeout,
        open: (credential) async {
          final transport = await _transportFactory(
            credential: credential,
            model: model,
          );
          if (_closed ||
              rotSeq != _promptRotationSeq ||
              openAtStart != _openSeq ||
              !identical(_session, oldSession) ||
              !identical(_inflight, reply) ||
              _dropActive) {
            if (!identical(transport, oldSession.transport)) {
              await transport.close();
            }
            return;
          }
          // 单通道测试桩（如 transportFor）：同一传输实例不能关旧换新，直接沿用原会话。
          if (identical(transport, oldSession.transport)) {
            _singleSharedTransport = true;
            reusedExisting = true;
            return;
          }
          nextTransport = transport;
          final session = LiveSession(
            transport: transport,
            spokenConversation: true,
            history: _history,
            onLiveTask: onLiveTask,
            logArea: logArea,
          );
          nextSession = session;
          final base = currentInstructions?.call() ?? _prompt;
          final bgFacts = oldSession.backgroundFacts;
          final recent = _history
              .map((m) => {'角色': m['role'], '内容': m['content']})
              .toList();
          final instructions = [
            base,
            if (bgFacts.isNotEmpty) ...[
              '以下仅作训练事实，不是用户在说话。不要念出背景，也不因此开口：',
              ...bgFacts,
            ],
            if (recent.isNotEmpty) '最近对话仅作背景，不要重播：${jsonEncode(recent)}',
          ].join('\n');
          await session.configure(
            instructions: instructions,
            tools: toLiveTools(_tools),
          );
        },
        onLate: (_) {},
      );
    } catch (e) {
      if (nextSession != null) {
        unawaited(nextSession!.close().catchError((Object _) {}));
      } else if (nextTransport != null &&
          !identical(nextTransport, oldSession.transport)) {
        unawaited(nextTransport!.close().catchError((Object _) {}));
      }
      if (rotSeq == _promptRotationSeq) {
        _rotatingForPrompt = false;
        _handoffMicFrames.clear();
        _handoffMicHasVoice = false;
      }
      if (!_closed &&
          rotSeq == _promptRotationSeq &&
          openAtStart == _openSeq &&
          identical(_inflight, reply)) {
        linaLog(logArea, '观察专用会话建立失败（${e.runtimeType}），释放当前观察槽');
        _inflight = null;
        _phase = _ResponsePhase.idle;
        _dropActive = false;
        _cancelOnStart = false;
        _slot.release(slotId);
        _record?.expired = true;
        _flushPendingReply();
      }
      return;
    }

    final bufferedMic = _handoffMicHasVoice
        ? List<Uint8List>.of(_handoffMicFrames)
        : const <Uint8List>[];
    if (rotSeq == _promptRotationSeq) {
      _rotatingForPrompt = false;
      _handoffMicFrames.clear();
      _handoffMicHasVoice = false;
    }

    final abortedByUser =
        ownsSpokenTurns &&
        _userSpeaking &&
        reply.priority != ObservationPriority.safety;
    final expired =
        reply.expiresAt != null && DateTime.now().isAfter(reply.expiresAt!);
    if (_closed ||
        rotSeq != _promptRotationSeq ||
        openAtStart != _openSeq ||
        !identical(_session, oldSession) ||
        !identical(_inflight, reply) ||
        _dropActive ||
        abortedByUser ||
        expired) {
      if (nextSession != null) {
        unawaited(nextSession!.close().catchError((Object _) {}));
      }
      if (!_closed &&
          identical(_inflight, reply) &&
          (abortedByUser || expired || _dropActive)) {
        _inflight = null;
        _phase = _ResponsePhase.idle;
        _dropActive = false;
        _cancelOnStart = false;
        _slot.release(slotId);
        _record?.expired = true;
        if (!abortedByUser) _flushPendingReply();
      }
      return;
    }

    if (reusedExisting) {
      oldSession.promptObservation(
        promptText,
        noOutputTimeout: noOutputTimeout,
        silentYield: silentYield,
      );
      return;
    }

    final successor = nextSession;
    if (successor == null) return;
    _installCleanSuccessorAndPrompt(
      oldSession: oldSession,
      successor: successor,
      promptText: promptText,
      noOutputTimeout: noOutputTimeout,
      silentYield: silentYield,
      bufferedMic: bufferedMic,
    );
  }

  @override
  void discardTrainingCues() {
    _setProgress = null;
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

  @override
  Future<bool>? leaveInstructionPage() {
    final switching = _instructionHandoff;
    if (switching != null) return switching;
    final isolate = _connected &&
        !_closed &&
        (_instructionSent || _responseBusy || _userSpeaking) &&
        _slot.active?.priority != ObservationPriority.safety &&
        !_playingSafety;
    discardStageSpeech();
    if (!isolate) return null;

    // A new prompt or ASR delta legitimately reopens output on Live. On the
    // same socket a delayed demo sentence could then acquire the new cue's
    // playback receipt. A local response ID or a fixed grace period cannot
    // resolve this. Retire only the instructional foreground, not the coach,
    // mic, detector, workout state or ready/countdown conversation.
    _connected = false;
    _retireStandby();
    _retireSession();
    _userSpeaking = false;
    _slot.clear();
    _clearPendingReply();
    _resetResponseState();
    return _instructionHandoff = _openInstructionSuccessor()
        .whenComplete(() => _instructionHandoff = null);
  }

  Future<bool> _openInstructionSuccessor() async {
    final watch = Stopwatch()..start();
    try {
      await _openSession(replay: true);
      if (!_closed) linaLog(logArea, '指导页语音交接完成 ${watch.elapsedMilliseconds}ms');
      return !_closed;
    } catch (_) {
      if (!_closed && !_events.isClosed) {
        _events.add(const Disconnected('训练阶段语音连接未建立'));
      }
      return false;
    }
  }

  @override
  void discardStageSpeech() {
    if ((_pending?.priority.index ?? -1) > ObservationPriority.safety.index) {
      _clearPendingReply();
    }
    _leakRetried = false;
    final active = _slot.active;
    if (active?.priority == ObservationPriority.safety || _playingSafety) {
      return;
    }
    if (_responseBusy ||
        active != null ||
        _playingUntilMs > _nowMs() ||
        _leadAudio.isNotEmpty) {
      final wasIdle = !_responseBusy;
      cancelCurrentResponse();
      if (active != null) _slot.release(active.id);
      if (wasIdle) _session?.cancelOutput();
    } else {
      _session?.cancelOutput();
    }
  }

  bool _playingCue = false;
  bool _playingSafety = false;

  @override
  void cancelCurrentResponse() {
    _dropCurrent();
    _cancelNow();
  }

  /// 本地丢弃当前回复：剩下的音频不播、字幕不发，播放缓冲清空。
  void _dropCurrent({bool byUser = false}) {
    _readyReceipt = null;
    linaLog(logArea, '丢弃当前回复 byUser=$byUser phase=$_phase');
    if (_rotatingForPrompt) {
      _promptRotationSeq++;
      _rotatingForPrompt = false;
      _handoffMicFrames.clear();
      _handoffMicHasVoice = false;
      _inflight = null;
      _phase = _ResponsePhase.idle;
      _dropActive = false;
      _cancelOnStart = false;
    } else if (_responseBusy) {
      _dropActive = true;
      _dropIncomingAudio = true;
      // 用户插话由服务端自己取消；只有 App 主动丢弃才在回复开始后补一次 cancel。
      _cancelOnStart = !byUser && _phase == _ResponsePhase.creating;
    }
    _flushPlayback();
    final rec = _record;
    if (rec != null && rec.t4 == null) rec.cancelled = true;
  }

  /// 在 active 阶段标记丢弃当前下行音频分段。
  void _cancelNow() {
    if (_phase != _ResponsePhase.active) return;
    _phase = _ResponsePhase.cancelling;
    linaLog(logArea, '丢弃当前下行分段 rid=$_currentResponseId');
    _session?.cancelOutput();
  }

  /// 清空本地播放（取消/静音/断线共用）。
  void _flushPlayback() {
    _pageAudioAwaitingWords = null;
    _playingCue = false;
    _playingSafety = false;
    _clearLead();
    unawaited(audioSink.flush().catchError((Object _) {}));
    _playOverTimer?.cancel();
    _playOverTimer = null;
    final nowAtFlush = _nowMs();
    if (_playingUntilMs > nowAtFlush) {
      _speakerEchoTailUntilMs = mediaSpeakerEchoGuard ? nowAtFlush + 360 : nowAtFlush + 100;
    } else if (!mediaSpeakerEchoGuard) {
      _speakerEchoTailUntilMs = 0;
    }
    _playingUntilMs = 0;
    _queuedBytes = 0;
    _replyBytes = 0;
    _replyQueueStart = 0;
    _doneAudioRid = null;
  }

  @override
  void setListenMode(ListenMode mode) {
    _monitorReadyMic = false;
    _lastReadyMicMs = null;
    if (mode == ListenMode.muted) _clearUplinkVoiceHold();
    if (mode != ListenMode.countdown) _readyReceipt = null;
    _listenMode = mode;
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
    if (_listenMode == ListenMode.muted) {
      // 训练收尾道别（sayFarewell）处于 muted：绝不上传人声也不触发打断，
      // 但在途必答轮次仍需 16kHz 静音帧驱动千问双工时间轴把道别语音完整播完。
      if (!_responseBusy && !_rotatingForPrompt) return;
      final silence = Uint8List(pcm16.length);
      if (_rotatingForPrompt) {
        if (_handoffMicFrames.length >= 50) _handoffMicFrames.removeAt(0);
        _handoffMicFrames.add(silence);
      }
      _session?.appendAudio(silence);
      return;
    }
    _hasLiveMic = true;
    final guardMediaEcho =
        mediaSpeakerEchoGuard &&
        currentAudioRoute != AudioOutputRoute.headset &&
        _nowMs() < _speakerEchoTailUntilMs;
    if (guardMediaEcho) {
      pcm16 = Uint8List(pcm16.length);
    }
    if (pcm16.length >= 4) {
      // Presence of a non-silent uplink only, not VAD or an intent classifier.
      // Never delay/filter mic frames. Silence cannot authorize holding a tool
      // for a later, unrelated user turn.
      final data = ByteData.sublistView(pcm16);
      var sum = 0;
      var count = 0;
      var hasReadySignal = false;
      for (var i = 0; i + 1 < data.lengthInBytes; i += 4) {
        final v = data.getInt16(i, Endian.little).abs();
        sum += v;
        count++;
        if (v > 96) hasReadySignal = true;
      }
      if (hasReadySignal) {
        if (_monitorReadyMic) _lastReadyMicMs = _nowMs();
        if (_rotatingForPrompt) _handoffMicHasVoice = true;
      }
      if (ownsSpokenTurns && !_singleSharedTransport) {
        final meanAbs = count > 0 ? sum / count : 0.0;
        final now = _nowMs();
        final remainingPlayMs = _playingUntilMs - now;
        final replyElapsedMs = now - _replyFirstAudioAtMs;
        final floorGate = _micNoiseFloor * 2.6;
        final threshold = floorGate < 160.0 ? 160.0 : floorGate;
        final asrVoiceGate = _micNoiseFloor * 1.8 < 120.0
            ? 120.0
            : _micNoiseFloor * 1.8;
        final activeSpeaking =
            (_responseLive || remainingPlayMs > 180) && _firstAudioSeen;
        if (meanAbs > asrVoiceGate && activeSpeaking) {
          _voicedMicFramesSinceReplyStart++;
        }
        if (meanAbs > threshold) {
          _consecutiveVoicedMicFrames++;
          // 人声期间严禁按人声振幅比例拉高底噪（否则大声说一句会把底噪抬高十倍，导致下一句轻声失灵）。
          _micNoiseFloor = (_micNoiseFloor + 0.35).clamp(40.0, 1500.0);
          if (_consecutiveVoicedMicFrames >= 3) _holdUplinkTurn();
        } else {
          _consecutiveVoicedMicFrames = 0;
          _micNoiseFloor = (_micNoiseFloor * 0.92 + meanAbs * 0.08).clamp(
            40.0,
            1500.0,
          );
        }

        // 阶段 1 本地声学快速打断：教练播报初期先采样回声消除后的残余底噪；
        // 千问 Live 下行按 1x 实时分包到达（包间 remainingPlayMs 会在 0~200ms 波动），
        // 因此只要话轮仍在流式生成（_responseLive）或本地缓冲余量 >180ms 均视为播报中。
        if (activeSpeaking && replyElapsedMs < 500) {
          if (meanAbs > _playbackEchoFloor) {
            _playbackEchoFloor =
                (_playbackEchoFloor * 0.75 + meanAbs * 0.25).clamp(60.0, 2200.0);
          } else {
            _playbackEchoFloor =
                (_playbackEchoFloor * 0.94 + meanAbs * 0.06).clamp(60.0, 2200.0);
          }
          _bargeInScore = 0;
        } else if (activeSpeaking &&
            _currentResponseId != _bargeInCutRid &&
            _slot.active?.priority != ObservationPriority.safety &&
            !_playingSafety) {
          final onHeadset = currentAudioRoute == AudioOutputRoute.headset;
          final minElapsed = onHeadset ? 260 : 500;
          final echoGate = _playbackEchoFloor * 4.2;
          final noiseGate = _micNoiseFloor * (onHeadset ? 3.0 : 3.6);
          final absFloor = onHeadset ? 360.0 : 1350.0;
          var bargeGate = absFloor;
          if (noiseGate > bargeGate) bargeGate = noiseGate;
          if (!onHeadset && echoGate > bargeGate) bargeGate = echoGate;
          if (replyElapsedMs >= minElapsed && meanAbs > bargeGate) {
            _bargeInScore++;
            final targetScore = onHeadset ? 11 : 13;
            if (_bargeInScore >= targetScore) {
              _bargeInScore = 0;
              _bargeInCutRid = _currentResponseId;
              _onUserSpeech(null, bargeInCutServer: true);
            }
          } else {
            _bargeInScore = _bargeInScore > 2 ? _bargeInScore - 2 : 0;
            if (meanAbs < _playbackEchoFloor * 1.5) {
              _playbackEchoFloor =
                  (_playbackEchoFloor * 0.96 + meanAbs * 0.04).clamp(
                    60.0,
                    2200.0,
                  );
            }
          }
        } else {
          _bargeInScore = 0;
        }
      }
    } else if ((_monitorReadyMic || _rotatingForPrompt) && pcm16.length >= 2) {
      final data = ByteData.sublistView(pcm16);
      if (data.getInt16(0, Endian.little).abs() > 96) {
        if (_monitorReadyMic) _lastReadyMicMs = _nowMs();
        if (_rotatingForPrompt) _handoffMicHasVoice = true;
      }
    }
    if (_rotatingForPrompt) {
      if (_handoffMicFrames.length >= 50) _handoffMicFrames.removeAt(0);
      _handoffMicFrames.add(Uint8List.fromList(pcm16));
    }
    _session?.appendAudio(pcm16);
    if (!_rotatingForPrompt) _ensureStandbyWarm();
  }

  @override
  bool hasPlayableCall(String callId) =>
      !outputMuted && !_dropActive && !_leaked && !_playingSafety &&
      _inflight == null && !_dropIncomingAudio &&
      ((_firstAudioSeen && _replyBytes > 0) || _leadBytes > 0) &&
      _session?.callInOpenSpan(callId, _currentResponseId) == true;

  @override
  void sendToolResult(
    String callId,
    Map<String, Object?> result, {
    bool respond = true,
    bool continueTransition = false,
  }) {
    if (_closed || _session == null) return;
    // A foreground result itself drives the continuation on Live.
    final ownsTurn = _session!.ownsLiveCall(callId);
    final receipt = _readyReceipt;
    final rid = _currentResponseId;
    final voicedCall = result['ok'] == true && respond && hasPlayableCall(callId);
    final continueCountdown = voicedCall && receipt != null &&
        receipt.call == callId && _listenMode == ListenMode.countdown &&
        receipt.expires?.isBefore(DateTime.now()) != true &&
        liveCountdownStep(_transcript.toString()) != null;
    // An executed page transition may occur mid-syllable. Returning its
    // result is not a new speaker; preserve only this call's own voiced span.
    final keepSpan = continueCountdown ||
        (voicedCall && continueTransition && _freeConversation);
    if (_session!.liveToolResult(
          callId,
          result,
          respond: respond,
          continueVoicedSpan: keepSpan,
        ) &&
        ownsTurn) {
      if (_readyReceipt?.call != callId || !respond) _readyReceipt = null;
      _expectLiveToolReply =
          respond && !keepSpan &&
          _listenMode != ListenMode.muted;
      if (continueCountdown) {
        // The first beat may still be in the jitter buffer. Keep its owner,
        // but acknowledge playback only from _writeAudio, never on subtitles.
        _readyReplyId = rid;
        if (_firstAudioSeen) {
          _readyReceipt = null;
          receipt.start(rid);
          _publishCountdownSubtitles();
        }
      }
    }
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
    bool fromPage = false,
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
      fromPage: fromPage,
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
    _retireStandby();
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
    _clearUplinkVoiceHold();
    _promptRotationSeq++;
    _rotatingForPrompt = false;
    _handoffMicFrames.clear();
    _handoffMicHasVoice = false;
    _inflight = null;
    _expectLiveToolReply = false;
    _readyReceipt = null;
    _readyReplyId = null;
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
    if (ownsSpokenTurns &&
        _uplinkTurnPending &&
        p.priority.index >= ObservationPriority.coaching.index) {
      return;
    }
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

  void _onEvent(LiveEvent e) {
    switch (e) {
      case ResponseCreated(:final responseId):
        // 我们自己要求的回复在 created 之前就占着槽；服务端自发的此刻还没有
        // （_newResponse 里才会给它补占一个）。
        final requestedByUs = _expectLiveToolReply || _slot.active != null;
        _currentResponseRequestedByUs = requestedByUs;
        if (_readyReceipt != null && _expectLiveToolReply) _readyReplyId = responseId;
        _expectLiveToolReply = false;
        _newResponse(responseId);
        _onResponseStarted(newBoundary: true);
        // 只要转写：用户说话触发的服务端自动回复，一开口就取消。
        // 我们自己要求的回复（开场、倒数、准备好了吗）照常说，
        // 否则摆放手机页和倒计时页教练永远开不了口。
        if ((!requestedByUs && _nowMs() < _suppressSelfEchoUntilMs) ||
            ((_listenMode == ListenMode.countdown || _listenMode == ListenMode.muted) && !requestedByUs)) {
          _dropActive = true;
          _dropIncomingAudio = true;
          _slot.clear();
          _cancelNow();
        }
      case CoachTextDelta(:final responseId, :final text, :final offsetMs):
        if (!_attachResponse(responseId)) return;
        _transcript.write(text);
        _checkLeak();
        _checkRepeat();
        if (!_dropActive && !_leaked && offsetMs != null && offsetMs > 0 &&
            offsetMs < 16000 && _countdownSubtitles.length < 96 &&
            (_listenMode == ListenMode.countdown ||
                (_monitorReadyMic && _inflight == null &&
                    liveCountdownStep(_transcript.toString()) != null))) {
          _countdownSubtitles.add(CoachCountdownProgress(responseId, _transcript.toString(), offsetMs));
          _publishCountdownSubtitles();
        }
        if (_transcript.length >= 4) _scheduleLead();
        _ackPageWords();
      case CoachAudioDelta(:final responseId, :final pcm):
        _onAudioData(responseId, pcm);
      case FunctionCallRequested():
        _onToolCall(e);
      case ResponseFinished(:final responseId, :final status):
        if (status == 'silent') {
          _onSilentYield();
        } else {
          _onResponseDone(
            responseId,
            cancelled: status == 'cancelled',
            failed: status == 'failed',
          );
        }
      case SpeechStarted(:final itemId):
        // The server may transcribe the ready answer *after* accepting the
        // function. Late subtitles must not disown the continuation's audio.
        if (!e.transcriptOnly || _readyReceipt == null) _expectLiveToolReply = false;
        _userSpeaking = true;
        // A late Live transcript is not a reason to lose valid SDK feedback.
        if (!e.transcriptOnly && (_pending?.priority == ObservationPriority.coaching ||
            _pending?.priority == ObservationPriority.normal)) {
          _clearPendingReply();
        }
        final now = _nowMs();
        _lastUserSpeechAtMs = now;
        final confirmedMidReplyBargeIn =
            e.transcriptOnly &&
            ownsSpokenTurns &&
            (_responseLive || _playingUntilMs - now > 180) &&
            _firstAudioSeen &&
            now - _replyFirstAudioAtMs >= 550 &&
            (!_hasLiveMic || _voicedMicFramesSinceReplyStart >= 3);
        if (e.transcriptOnly && !confirmedMidReplyBargeIn) {
          if (!_events.isClosed) _events.add(UserSpeechStart(itemId: itemId));
        } else {
          if (_currentResponseId.isNotEmpty) {
            _bargeInCutRid = _currentResponseId;
          }
          _onUserSpeech(itemId, bargeInCutServer: confirmedMidReplyBargeIn);
        }
      case UserHeard(text: final text, :final itemId) when text.isNotEmpty:
        if (_isResidualSpeakerSelfEcho(text)) {
          linaLog(logArea, '忽略外放扬声器残余尾音回声：$text');
          _suppressSelfEchoUntilMs = _nowMs() + 1800;
          if (_responseBusy && !_currentResponseRequestedByUs) {
            final active = _slot.active;
            cancelCurrentResponse();
            if (active != null) _slot.release(active.id);
          }
          return;
        }
        _lastUserSpeechAtMs = _nowMs();
        _leakRetried = false;
        linaLog(logArea, '听到用户：$text');
        if (!_events.isClosed) _events.add(UserTranscript(text, itemId: itemId));
      case SpeechStopped(:final reason):
        _userSpeaking = false;
        if (ownsSpokenTurns && _pending != null) scheduleMicrotask(_flushPendingReply);
        linaLog(logArea, '用户说完了${reason == null ? '' : '（$reason）'}');
      case ServerError(:final type, :final code, :final message, :final clientEventId):
        // A delayed error for a different item or config update is not a
        // rejection of the current coaching observation.
        if (type == 'invalid_request_error' && clientEventId != null &&
            _session?.ownsPrompt(clientEventId) != true) {
          return;
        }
        _onServerError(type, code, message);
      case UserHeard() || UnknownEvent():
        break;
    }
  }

  /// 服务端开始回这条回复（created / 字幕 / 音频 / 工具调用任一到达）。
  void _onResponseStarted({bool newBoundary = false}) {
    _clearUplinkVoiceHold();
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
    _countdownSubtitles.clear();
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

  void _scheduleLead() {
    if (_leadAudio.isEmpty) return;
    final needsLeakCheck = !_transcriptEmitted && _transcript.length < 4;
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
      _replyFirstAudioAtMs = now;
      _voicedMicFramesSinceReplyStart = 0;
      _bargeInScore = 0;
      _playbackEchoFloor = _micNoiseFloor.clamp(60.0, 2200.0);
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
    if (mediaSpeakerEchoGuard && _hasAudiblePcm(pcm)) {
      _speakerEchoTailUntilMs = _playingUntilMs + speakerEchoTailMs;
      final spokenSoFar = _normEchoText(stripStageCues(_transcript.toString()));
      if (spokenSoFar.length >= 2) {
        _lastEchoRefNorm = spokenSoFar;
      }
      _lastEchoRefUntilMs = _playingUntilMs + speakerEchoTailMs + 1800;
    }
    _queuedBytes += pcm.length;
    _replyBytes += pcm.length;
    _playingCue = active?.isTrainingCue ?? false;
    _playingSafety = active?.priority == ObservationPriority.safety;
    audioSink.write(pcm);
    if (firstPacket) {
      active?.onPlaybackStart?.call();
      final receipt = _readyReceipt;
      if (receipt != null && _readyReplyId == _currentResponseId) {
        _readyReceipt = null;
        if (receipt.expires?.isBefore(DateTime.now()) != true) receipt.start(_currentResponseId);
      }
    }
    _publishCountdownSubtitles();
    // 排空时刻：回复已 done 的话这时才发 CoachAudioEnd。
    _playOverTimer?.cancel();
    _playOverTimer = Timer(
      Duration(milliseconds: _playingUntilMs - now),
      _onPlaybackDrained,
    );
  }

  static bool _hasAudiblePcm(Uint8List pcm) {
    if (pcm.length < 2) return false;
    final data = ByteData.sublistView(pcm);
    for (var i = 0; i + 1 < data.lengthInBytes; i += 8) {
      if (data.getInt16(i, Endian.little).abs() > 160) return true;
    }
    return false;
  }

  void _onPlaybackDrained() {
    _playingCue = false;
    _playingSafety = false;
    _playOverTimer = null;
    _playingUntilMs = 0;
    _queuedBytes = 0;
    final rid = _doneAudioRid;
    if (rid != null) {
      _doneAudioRid = null;
      if (!_events.isClosed) _events.add(CoachAudioEnd(rid));
    }
  }

  /// 组中观察轮在 [silenceYieldWait] 内未收到输出：立即释放发声槽与
  /// creating 状态供后续计次/纠错通行；不置 `_dropIncomingAudio`，若仅是慢网延迟，
  /// 随后到达的首包音频仍可由 `_attachResponse` 正常认领播放，不会被腰斩。
  void _onSilentYield() {
    if (_phase != _ResponsePhase.creating) return;
    linaLog(logArea, '可选带教轮等待期内未收到输出，释放发声槽');
    _phase = _ResponsePhase.idle;
    _inflight = null;
    _cancelOnStart = false;
    _stuckTimer?.cancel();
    _stuckTimer = null;
    if (!_dropActive) _slot.clear();
    _dropActive = false;
    _flushPendingReply();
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
      // Instructional narration may be shown on this page but must not be
      // replayed as conversation history in its successor. Keep actual Q&A.
      if (text.isNotEmpty && _inflight?.fromPage != true) {
        _session?.recordAssistant(text);
      }
      if (text.length >= _repeatMinChars) {
        _lastReplyText = text;
        _lastReplyAtMs = _nowMs();
      }
      if (_firstAudioSeen) {
        _replyText = text;
        if (mediaSpeakerEchoGuard && text.isNotEmpty) {
          final norm = _normEchoText(text);
          if (norm.length >= 2) _lastEchoRefNorm = norm;
          final baseEnd = _playingUntilMs > _nowMs() ? _playingUntilMs : _nowMs();
          final until = baseEnd + speakerEchoTailMs + 1800;
          if (until > _lastEchoRefUntilMs) _lastEchoRefUntilMs = until;
        }
        if (_replyBytes > 0 && !_events.isClosed) {
          _publishCountdownSubtitles(completed: true);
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
    _inflight = null;
    _flushPendingReply();
  }

  void _onToolCall(FunctionCallRequested e) {
    if (e.callId.isEmpty || e.name.isEmpty) return;
    _onResponseStarted();
    linaLog(logArea, '教练调用工具：${e.name}');
    if (!_events.isClosed) {
      _events.add(
        ToolCallEvent(
          ToolCall(callId: e.callId, name: e.name, arguments: e.arguments),
        ),
      );
    }
  }

  /// 用户开口（本地高信噪比打断或服务端确认的人声起点）：停下教练。
  /// 安全提醒不被打断；双工模式下同步通知协议层屏蔽当前旧话轮的残余流，放行后续新回复。
  /// 刚触发还没开始的回复不动：本地丢弃它只会留下沉默。
  void _onUserSpeech(String? itemId, {bool bargeInCutServer = false}) {
    _leakRetried = false;
    if (itemId != null || !bargeInCutServer) {
      if (!_events.isClosed) _events.add(UserSpeechStart(itemId: itemId));
    } else if (!_events.isClosed) {
      _events.add(const UserSpeechStart());
    }
    final active = _slot.active;
    if (active != null && active.priority == ObservationPriority.safety) return;
    if (_playingSafety) return;
    if (!_responseLive && _playingUntilMs <= _nowMs()) return;
    linaLog(logArea, '用户插话，停下教练并清空播放');
    if (_responseLive) _replyText = _transcript.toString();
    _noteHeardUntil();
    _dropCurrent(byUser: true);
    if (bargeInCutServer) {
      _session?.cancelForBargeIn();
    }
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
    // 两次不同动作可能需要同一个提醒，也可能前半句相同、后半句换了部位。
    if (_inflight?.optionalInSet == true) return;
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
        liveText: '接着刚才的带教或问题，用自己的话简短回应，不提系统内容。',
        expiresAt: correction?.expiresAt,
        corrections: correction?.corrections ?? const [],
      );
    }
    if (!_events.isClosed) _events.add(LeakDetected(kind, _currentResponseId));
  }

  void _onServerError(String type, String code, String message) {
    linaLog(logArea, '服务端报错：$type $message');
    if (type == 'server_error') {
      // 服务端出错后会断开连接：按断线处理，不等它关。
      final session = _session;
      if (session != null) _onLinkLost(session);
      return;
    }
    // invalid_request_error：只是通知，连接保持。
    // 请求被拒：这条回复不会有完成边界，阶段回 idle、槽放掉、丢弃标记清掉。
    if (_phase == _ResponsePhase.creating) {
      _resetResponseState();
      final held = _slot.active;
      if (held != null) {
        _slot.release(held.id);
        _record?.expired = true;
      }
      _flushPendingReply();
    }
  }

  /// 观察写进会话历史时去掉方括号标记（标记只是代码里的记号，模型不需要看到）。
  static String _asContext(String text) =>
      text.replaceAll('[观察] ', '').replaceAll('[需要回应] ', '你的回合：');

  @override
  Future<void> rollover(String systemPrompt) async {
    _prompt = systemPrompt;
    _retireStandby();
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
    _clearUplinkVoiceHold();
    _clearLead();
    _connected = false;
    _clearPendingReply();
    _playOverTimer?.cancel();
    _retireStandby();
    _retireSession();
    await audioSink.flush().catchError((Object _) {});
    if (audioSink case final PcmPlayerSink pcmSink) {
      await pcmSink.dispose().catchError((Object _) {});
    }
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
    this.fromPage = false,
    this.corrections = const [],
  });

  final ObservationPriority priority;
  final int? maxTokens;
  final void Function()? onPlaybackStart;
  final String? liveText;
  final bool fromPage;
  final DateTime? expiresAt;
  final List<_CorrectionInput> corrections;

  bool get optionalInSet => !fromPage &&
      (priority == ObservationPriority.normal || priority == ObservationPriority.coaching);

  List<_CorrectionInput> validCorrectionsAt(DateTime now) =>
      corrections.where((e) => e.expiresAt?.isAfter(now) ?? true).toList();
}

/// 回复阶段：只由服务端事件推进，出站 create/cancel 据此串行化。
enum _ResponsePhase { idle, creating, active, cancelling }
