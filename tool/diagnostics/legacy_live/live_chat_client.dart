import 'live_endpoint.dart';
import 'legacy_socket.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_lina/models/qwen_live_credential.dart';
import 'package:flutter_lina/utils/lina_log.dart';
import 'package:flutter_lina/voice/omni/coach_chat_client.dart' show CoachChatClient, CoachAudioTurn;
import 'package:flutter_lina/voice/live/credential_retry.dart';
import 'qwen_live_bridge.dart' show stripStageCues;
import 'live_session.dart';
import 'package:flutter_lina/voice/live/live_socket.dart';

/// AI 教练对话页的客户端：按住说话 + 文字提问，基于千问 Live 会话一轮一问一答。
///
/// - 建连 10 秒超时（[connectWithCredentialRetry]），凭证被拒强刷一次重试；
/// - 单轮问答 60 秒超时；超时直接作废并重置连接，防止晚到内容串进下一问；
/// - 服务端客户端错误只失败当前提问，连接保留；
/// - 连接断开或服务端错误后 [isConnected] 为 false，上层重建会话。
class LiveChatClient implements CoachChatClient {
  LiveChatClient({
    required this.instructions,
    required this.tools,
    required this.onToolCall,
    TransportFactory? transportFactory,
    Future<QwenLiveCredential> Function({bool forceRefresh})?
    credentialFetch,
    this.model = defaultLiveModel,
    this.turnTimeout = const Duration(seconds: 60),
    this.connectTimeout = liveConnectTimeout,
    this.idleTimeout = const Duration(seconds: 90),
    Iterable<({String role, String text})>? initialHistory,
  }) : _transportFactory = transportFactory ?? openQwenSocket,
       _credentialFetch = credentialFetch ?? fetchLiveCredential {
    if (initialHistory != null) {
      seedHistory(initialHistory);
    }
  }

  /// 系统提示词（带用户档案和记忆）。
  final String instructions;

  /// 工具定义，扁平格式（type/name/description/parameters），建连时转成嵌套格式。
  final List<Map<String, Object?>> tools;

  /// 模型调用工具时回调，结果回传后模型继续回答。
  final Future<Map<String, Object?>> Function(
    String name,
    Map<String, Object?> args,
  )
  onToolCall;

  final String model;

  /// 单轮问答（含工具往返）的总超时。
  final Duration turnTimeout;

  /// 握手超时；超时不重试，迟到的连接关掉。
  final Duration connectTimeout;

  /// 空闲超时：无在途问答超过该时长自动关闭底层实时连接，保留 [_history] 供下次透明重连。
  /// 传 null 关闭空闲自动休眠。
  final Duration? idleTimeout;

  final TransportFactory _transportFactory;
  final Future<QwenLiveCredential> Function({bool forceRefresh})
  _credentialFetch;

  LiveSession? _session;
  StreamSubscription<LiveEvent>? _sub;
  Timer? _idleTimer;
  bool _connected = false;
  bool _disposed = false;
  bool _singleSharedTransport = false;

  /// 最近对话历史（最多 [historyLimit] 条）：空闲休眠或重连时作为静默背景带给新会话。
  final List<Map<String, Object?>> _history = [];

  /// 正在建立的连接：并发的提问共用同一次建连。
  Future<void>? _connecting;

  /// 同一时刻只跑一轮提问：转写缓冲和 pending 是整个客户端共用的。
  Future<void> _turnTail = Future<void>.value();

  Completer<String>? _pending;
  void Function(Uint8List pcm24k)? _speakTo;
  void Function(String partial)? _onTextDelta;
  void Function(String transcript)? _onUserTranscript;

  /// 轮次代际：超时即递增，晚到的事件/音频/工具结果按代际丢弃。
  int _gen = 0;

  /// 在途回复属于哪一代（发起时记下）。
  int _ownerGen = -1;

  /// 建连代际：握手超时后迟到的会话不得装上来。
  int _connectGen = 0;

  /// 整轮问答累计的文字（工具往返可能有多条回复）。
  final _reply = StringBuffer();

  /// 当前这条回复的字幕；ResponseFinished 时并入 [_reply]。
  final _segment = StringBuffer();

  /// 回复阶段：下一问必须等上一条 settled 才发。
  _ResponsePhase _phase = _ResponsePhase.idle;

  /// 等着旧回复 settled 的下一问。
  final _settledWaiters = <Completer<void>>[];

  /// 这一轮是否有在途工具或尚未收到工具调用后的回复续接。
  int _inFlightTools = 0;
  bool _pendingToolRoundTrip = false;
  bool _receivedPostToolText = false;
  bool _preToolSpanSettled = false;
  int? _latestTranscriptStartMs;
  int? _toolTranscriptStartMs;
  Timer? _postToolIdleTimer;

  static String formatLiveChatPrompt(String text) =>
      '[观察] 他刚在对话框发来消息：$text\n'
      '[需要回应] 请结合上下文直接回复他；若涉及查计划、改训练时间、记偏好/临时状态/生理期/体重或查记录，必须在本轮直接调用对应工具并在拿到工具结果后告诉他';

  /// 当前是否有可用的连接。断开或出错后为 false，上层据此重建会话。
  @override
  bool get isConnected => _connected && !_disposed;

  /// 文字提问：写入用户文字并触发回答，收集字幕直到本轮结束。不播音频。
  /// [onTextDelta] 非空时，每收到一段字幕增量就回调当前已累计的纯文本（已去舞台提示）。
  @override
  Future<String> askText(
    String text, {
    void Function(String partial)? onTextDelta,
  }) => _serialized(() => _askText(text, onTextDelta: onTextDelta));

  /// 预置已有对话上下文（如恢复当天本地历史或重建客户端时保留屏幕上的最近问答）。
  @override
  void seedHistory(Iterable<({String role, String text})> messages) {
    for (final m in messages) {
      final t = m.text.trim();
      if (t.isEmpty || (m.role != 'user' && m.role != 'assistant')) continue;
      _history.add({
        'type': 'message',
        'role': m.role,
        'content': [
          {
            'type': m.role == 'assistant' ? 'output_text' : 'input_text',
            'text': t,
          },
        ],
      });
      if (_history.length > historyLimit) _history.removeAt(0);
    }
  }

  /// 边录边传的实时流式语音提问：录音开始即调用，麦克风分片通过 [StreamingAudioTurn.addAudio]
  /// 实时送入千问 Live；用户松手调用 [StreamingAudioTurn.finish] 即可在数百毫秒内收到回复，
  /// 无需在松手后再按 1x 倍速重放整段录音。
  @override
  StreamingAudioTurn startAudioTurn({
    required void Function(Uint8List pcm24k) speak,
    void Function(String partial)? onTextDelta,
    void Function(String transcript)? onUserTranscript,
  }) {
    if (_disposed) throw StateError('LiveChatClient 已释放');
    _idleTimer?.cancel();
    final turn = StreamingAudioTurn._(speak, onTextDelta, onUserTranscript);
    unawaited(
      _serialized(() => _runStreamingAudioTurn(turn)).catchError((Object _) {}),
    );
    return turn;
  }

  /// 语音提问：把录好的 16kHz PCM16 按实时帧率流式上传，回复音频边收边交给
  /// [speak] 播放（24kHz PCM16），同时收集文字转录作为返回值。
  @override
  Future<String> askAudio(
    Uint8List pcm16, {
    required void Function(Uint8List pcm24k) speak,
    void Function(String partial)? onTextDelta,
  }) {
    if (pcm16.length.isOdd) throw const FormatException('录音不是完整的 16 位 PCM');
    if (pcm16.isEmpty) {
      throw const FormatException('录音为空');
    }
    return _serialized(
      () => _askAudio(pcm16, speak, onTextDelta: onTextDelta),
    );
  }

  Future<T> _serialized<T>(Future<T> Function() body) {
    final previous = _turnTail;
    final done = Completer<void>();
    _turnTail = done.future;
    return previous.then((_) => body()).whenComplete(done.complete);
  }

  /// Establish the Live session only, without sending a question or mic data.
  @override
  Future<void> warmUp() async {
    await _ensureConnected();
    _armIdleTimer();
  }

  void _armIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = null;
    final timeout = idleTimeout;
    if (timeout == null ||
        !_connected ||
        _disposed ||
        _pending != null ||
        _phase != _ResponsePhase.idle) {
      return;
    }
    _idleTimer = Timer(timeout, () {
      if (!_connected ||
          _disposed ||
          _pending != null ||
          _phase != _ResponsePhase.idle) {
        return;
      }
      linaLog('chat', '空闲超时，自动休眠实时连接（保留最近 ${_history.length} 条上下文）');
      _resetConnection();
    });
  }

  String _effectiveInstructions() {
    if (_history.isEmpty) return instructions;
    final recent = <Map<String, Object?>>[];
    for (final m in _history) {
      final content = m['content'];
      if (content is! List || content.isEmpty || content.first is! Map) {
        continue;
      }
      final text = '${(content.first as Map)['text'] ?? ''}'.trim();
      if (text.isEmpty) continue;
      recent.add({'角色': m['role'], '内容': text});
    }
    if (recent.isEmpty) return instructions;
    return '$instructions\n以下是你们刚进行的最近对话记录（不要重复念出旧回复；若用户最新消息是在回答你上一句的提问或确认修改，请直接结合前文里的目标时间和意图调用对应工具完成操作）：${jsonEncode(recent)}';
  }

  Future<void> _ensureConnected() {
    if (_disposed) throw StateError('LiveChatClient 已释放');
    _idleTimer?.cancel();
    if (_connected) return Future<void>.value();
    final inFlight = _connecting;
    if (inFlight != null) return inFlight;
    final future = _connect().whenComplete(() => _connecting = null);
    _connecting = future;
    return future;
  }

  Future<void> _connect() async {
    final gen = ++_connectGen;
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
          // 握手已超时、已释放或又开了一条：这条过时了，关掉别泄漏。
          if (_disposed || gen != _connectGen) {
            await transport.close();
            throw StateError('连接已作废');
          }
          final session = LiveSession(
            transport: transport,
            logArea: 'chat',
            history: _history,
          );
          attempt = session;
          _session = session;
          _sub = session.events.listen(_onEvent);
          session.closed.then((_) => _onLinkLost(session));
          try {
            await session.configure(
              instructions: _effectiveInstructions(),
              tools: _toLiveTools(tools),
            );
          } catch (_) {
            if (identical(_session, session)) _resetConnection();
            rethrow;
          }
          if (_disposed || gen != _connectGen) {
            unawaited(session.close().catchError((Object _) {}));
            throw StateError('连接已作废');
          }
          return session;
        },
        // 握手超时后才建成的会话：关掉，不能装上去。
        onLate: (session) {
          if (identical(_session, session)) {
            _resetConnection();
          } else {
            unawaited(session.close().catchError((Object _) {}));
          }
        },
      );
    } on TimeoutException {
      // 超时即作废本次建连：迟到的 open 不得再装上会话。
      if (gen == _connectGen) _connectGen++;
      if (attempt != null && identical(_session, attempt)) _resetConnection();
      rethrow;
    } catch (_) {
      if (attempt == null || identical(_session, attempt)) _resetConnection();
      rethrow;
    }
    if (_disposed) {
      // 建连期间被释放了：这条连接没人要，关掉。
      _resetConnection();
      throw StateError('LiveChatClient 已释放');
    }
    _connected = true;
    linaLog('chat', '实时会话已建立');
  }

  Future<void> _rotateForCleanPrompt() async {
    final oldSession = _session;
    if (oldSession == null || _disposed) return;
    var sameTransport = false;
    LiveTransport? fresh;
    await connectWithCredentialRetry<void>(
      fetch: _credentialFetch,
      timeout: connectTimeout,
      open: (credential) async {
        final t = await _transportFactory(credential: credential, model: model);
        if (identical(t, oldSession.transport)) {
          sameTransport = true;
          return;
        }
        fresh = t;
      },
      onLate: (_) {},
    );
    if (sameTransport) {
      _singleSharedTransport = true;
      return;
    }
    final nextTransport = fresh;
    if (nextTransport == null) return;
    if (_disposed) {
      await nextTransport.close();
      throw StateError('LiveChatClient 已释放');
    }
    _resetConnection();
    final gen = ++_connectGen;
    final session = LiveSession(
      transport: nextTransport,
      logArea: 'chat',
      history: _history,
    );
    _session = session;
    _sub = session.events.listen(_onEvent);
    session.closed.then((_) => _onLinkLost(session));
    try {
      await session.configure(
        instructions: _effectiveInstructions(),
        tools: _toLiveTools(tools),
      );
    } catch (_) {
      if (identical(_session, session)) _resetConnection();
      rethrow;
    }
    if (_disposed || gen != _connectGen) {
      if (identical(_session, session)) _resetConnection();
      throw StateError('连接已作废');
    }
    _connected = true;
  }

  /// 工具定义转服务端的 function 嵌套格式（页面给的是扁平 Map）。
  static List<Map<String, Object?>> _toLiveTools(
    List<Map<String, Object?>> tools,
  ) => [
    for (final t in tools)
      {
        'type': 'function',
        'function': {
          'name': t['name'],
          'description': t['description'],
          'parameters': t['parameters'],
        },
      },
  ];

  Future<String> _askText(
    String text, {
    void Function(String partial)? onTextDelta,
  }) async {
    await _ensureConnected();
    await _waitSettled();
    if (_session != null &&
        !_session!.canPromptCleanly &&
        !_singleSharedTransport) {
      await _rotateForCleanPrompt();
    }
    final completer = Completer<String>();
    final gen = _beginTurn(completer, speak: null, onTextDelta: onTextDelta);
    final session = _session!;
    session.recordUser(text);
    session.createItem(
      role: 'user',
      remember: false,
      text: formatLiveChatPrompt(text),
    );
    _startTurn(gen, noOutputTimeout: const Duration(seconds: 15));
    // Live's duplex timeline is driven by 16 kHz input even for typed turns.
    // This client never has a live mic; no fabricated speech and no idle timer
    // while warming/updating the connection or after the question completes.
    final silence = Uint8List(liveAudioFrameBytes);
    final clock = Timer.periodic(const Duration(milliseconds: 20), (timer) {
      if (gen != _gen || _pending == null || !identical(session, _session)) {
        timer.cancel();
        return;
      }
      try {
        session.appendAudio(silence);
      } catch (_) {
        timer.cancel();
        _failPending('语音连接中断');
        _resetConnection();
      }
    });
    try {
      return await completer.future.timeout(
        turnTimeout,
        onTimeout: () {
          _abortTurn(gen);
          throw TimeoutException('问答超时', turnTimeout);
        },
      );
    } finally {
      clock.cancel();
      _armIdleTimer();
    }
  }

  Future<void> _runStreamingAudioTurn(StreamingAudioTurn turn) async {
    try {
      if (turn._cancelled) {
        _armIdleTimer();
        return;
      }
      await _ensureConnected();
      await _waitSettled();
      if (turn._cancelled) {
        _armIdleTimer();
        return;
      }
      final gen = _beginTurn(
        turn._result,
        speak: turn._handleDownlinkAudio,
        onTextDelta: turn._handleTextDelta,
        onUserTranscript: turn._handleUserTranscript,
      );
      final session = _session!;
      _startTurn(gen);
      turn._bindLive(session, () => gen == _gen && identical(session, _session));

      await turn._stopSignal.future.timeout(
        const Duration(seconds: 90),
        onTimeout: () => turn.cancel(),
      );
      if (turn._cancelled) {
        _abortTurn(gen);
        return;
      }
      session.flushAudio();
      turn._releaseBufferedOutput();

      final silence = Uint8List(liveAudioFrameBytes);
      final clock = Timer.periodic(const Duration(milliseconds: 20), (timer) {
        if (gen != _gen || _pending == null || !identical(session, _session)) {
          timer.cancel();
          return;
        }
        try {
          session.appendAudio(silence);
        } catch (_) {
          timer.cancel();
          _failPending('语音连接中断');
          _resetConnection();
        }
      });
      try {
        await turn._result.future.timeout(
          turnTimeout,
          onTimeout: () {
            _abortTurn(gen);
            throw TimeoutException('问答超时', turnTimeout);
          },
        );
      } finally {
        clock.cancel();
      }
    } catch (e, st) {
      turn._failIfPending(e, st);
      rethrow;
    } finally {
      _armIdleTimer();
    }
  }

  Future<String> _askAudio(
    Uint8List pcm16,
    void Function(Uint8List pcm24k) speak, {
    void Function(String partial)? onTextDelta,
  }) async {
    await _ensureConnected();
    await _waitSettled();
    final completer = Completer<String>();
    final gen = _beginTurn(completer, speak: speak, onTextDelta: onTextDelta);
    final session = _session!;
    _startTurn(gen); // local ownership only; audio frames drive Live inference
    unawaited(
      _streamRecording(session, pcm16, gen).catchError((Object _) {
        if (!_disposed && gen == _gen) _failPending('语音输入中断');
      }),
    );
    try {
      return await completer.future.timeout(
        turnTimeout + Duration(milliseconds: pcm16.length ~/ 32),
        onTimeout: () {
          _abortTurn(gen);
          throw TimeoutException('问答超时', turnTimeout);
        },
      );
    } finally {
      _armIdleTimer();
    }
  }

  // Uploaded recordings need a realtime clock too. Streaming them all at once
  // truncates turn detection on Live.
  Future<void> _streamRecording(
    LiveSession s,
    Uint8List pcm,
    int generation,
  ) async {
    const frame = liveAudioFrameBytes;
    final clock = Stopwatch()..start();
    final silence = Uint8List(frame);
    for (int at = 0; at < pcm.length + 3 * 32000; at += frame) {
      if (_disposed ||
          generation != _gen ||
          !identical(_session, s) ||
          _pending == null) {
        return;
      }
      final chunk = at >= pcm.length
          ? silence
          : Uint8List.sublistView(pcm, at, (at + frame).clamp(at, pcm.length));
      s.appendAudio(
        chunk.length == frame ? chunk : (Uint8List(frame)..setAll(0, chunk)),
      );
      final delay =
          Duration(microseconds: (at + frame) * 1000000 ~/ 32000) -
          clock.elapsed;
      await Future<void>.delayed(delay.isNegative ? Duration.zero : delay);
    }
    s.flushAudio();
  }

  /// 上一问的回复还没确认结束：等它 settled。
  Future<void> _waitSettled() {
    if (_phase == _ResponsePhase.idle) return Future<void>.value();
    final waiter = Completer<void>();
    _settledWaiters.add(waiter);
    return waiter.future.timeout(
      turnTimeout,
      onTimeout: () {
        _settledWaiters.remove(waiter);
        throw TimeoutException('上一条回复迟迟没有结束', turnTimeout);
      },
    );
  }

  void _notifySettled() {
    final waiters = List.of(_settledWaiters);
    _settledWaiters.clear();
    for (final w in waiters) {
      if (!w.isCompleted) w.complete();
    }
  }

  void _failSettledWaiters(String message) {
    final waiters = List.of(_settledWaiters);
    _settledWaiters.clear();
    for (final w in waiters) {
      if (!w.isCompleted) w.completeError(Exception(message));
    }
  }

  int _beginTurn(
    Completer<String> completer, {
    required void Function(Uint8List pcm24k)? speak,
    void Function(String partial)? onTextDelta,
    void Function(String transcript)? onUserTranscript,
  }) {
    _idleTimer?.cancel();
    final gen = ++_gen;
    _pending = completer;
    _speakTo = speak;
    _onTextDelta = onTextDelta;
    _onUserTranscript = onUserTranscript;
    _reply.clear();
    _segment.clear();
    _inFlightTools = 0;
    _clearToolRoundTripState();
    return gen;
  }

  void _clearToolRoundTripState() {
    _postToolIdleTimer?.cancel();
    _postToolIdleTimer = null;
    _pendingToolRoundTrip = false;
    _receivedPostToolText = false;
    _preToolSpanSettled = false;
    _latestTranscriptStartMs = null;
    _toolTranscriptStartMs = null;
  }

  void _startTurn(
    int gen, {
    Duration noOutputTimeout = const Duration(seconds: 7),
  }) {
    _ownerGen = gen;
    _phase = _ResponsePhase.creating;
    _session?.promptObservation(null, noOutputTimeout: noOutputTimeout);
  }

  /// 超时即作废这一轮并重置连接：Live 无前台取消回执，旧连接的迟到音频不能串进下一问。
  void _abortTurn(int gen) {
    if (gen != _gen) return;
    _pending = null;
    _speakTo = null;
    _onTextDelta = null;
    _onUserTranscript = null;
    _reply.clear();
    _segment.clear();
    _inFlightTools = 0;
    _clearToolRoundTripState();
    _gen++;
    _resetConnection();
  }

  // ── 服务端事件 ──────────────────────────────────────────

  /// 内容事件属于当前轮才收：已 settled 或代际不符（超时后晚到）的一律丢弃。
  bool get _acceptContent => _phase != _ResponsePhase.idle && _ownerGen == _gen;

  void _onEvent(LiveEvent e) {
    switch (e) {
      case ResponseCreated():
        _phase = _ResponsePhase.active;
      case CoachTextDelta(:final text, :final startMs):
        if (!_acceptContent) return;
        _phase = _ResponsePhase.active;
        if (startMs != null) _latestTranscriptStartMs = startMs;
        if (_pendingToolRoundTrip && _inFlightTools == 0) {
          final advancedUtterance =
              _toolTranscriptStartMs == null ||
              (startMs != null && startMs != _toolTranscriptStartMs) ||
              _preToolSpanSettled;
          if (advancedUtterance) {
            _receivedPostToolText = true;
            _postToolIdleTimer?.cancel();
            _postToolIdleTimer = null;
          }
        }
        _segment.write(text);
        final onDelta = _onTextDelta;
        if (onDelta != null) {
          final preview = stripStageCues(
            '${_reply.toString()}${_segment.toString()}',
          );
          if (preview.isNotEmpty) onDelta(preview);
        }
      case CoachAudioDelta(:final pcm):
        if (!_acceptContent) return;
        _phase = _ResponsePhase.active;
        // 文字模式不播放。
        if (pcm.isNotEmpty && _speakTo != null) _speakTo!(pcm);
      case FunctionCallRequested(:final callId, :final name, :final arguments):
        if (!_acceptContent) return;
        _phase = _ResponsePhase.active;
        _onToolCall(callId, name, arguments);
      case ResponseFinished(:final status):
        _onResponseDone(status);
      case ServerError(:final type, :final code):
        // 只记错误码，不记服务端消息原文。
        linaLog('chat', '服务端报错：$type $code');
        if (type == 'server_error') {
          // 服务端错误会断连接：这一轮失败，上层重建会话。
          _failPending('语音服务出错');
          _resetConnection();
          return;
        }
        // 请求被拒：这条回复不会有 done，阶段回 idle 放行下一问。
        if (_phase == _ResponsePhase.creating) {
          _phase = _ResponsePhase.idle;
          _notifySettled();
          _failPending('语音服务出错');
          return;
        }
        // 回复正在出内容时收到的客户端报错，不能把这一轮失败掉。
        if (_phase == _ResponsePhase.active) return;
        _failPending('语音服务出错');
      case UserHeard(:final text):
        if (_ownerGen == _gen && text.trim().isNotEmpty) {
          _onUserTranscript?.call(text.trim());
        }
      case SpeechStarted():
      case SpeechStopped():
      case UnknownEvent():
        break;
    }
  }

  void _onToolCall(String callId, String name, Map<String, Object?> arguments) {
    if (callId.isEmpty || name.isEmpty) return;
    _postToolIdleTimer?.cancel();
    _postToolIdleTimer = null;
    _pendingToolRoundTrip = true;
    _receivedPostToolText = false;
    _preToolSpanSettled = false;
    _toolTranscriptStartMs = _latestTranscriptStartMs;
    final hadPreToolSpeech =
        _latestTranscriptStartMs != null || _segment.isNotEmpty;
    _inFlightTools++;
    final gen = _gen;
    final session = _session;
    linaLog('chat', '教练调用工具：$name');
    unawaited(() async {
      Map<String, Object?> result;
      try {
        result = await onToolCall(name, arguments);
      } catch (_) {
        result = {'ok': false, 'reason': '没有保存成功'};
      } finally {
        if (gen == _gen && _inFlightTools > 0) _inFlightTools--;
      }
      // 超时后晚到的结果：这一轮已作废，不再写回。
      if (_disposed ||
          session == null ||
          !identical(session, _session) ||
          gen != _gen) {
        return;
      }
      _session!.liveToolResult(
        callId,
        result,
        respond: true,
        continueVoicedSpan: hadPreToolSpeech,
      );
      if (_inFlightTools == 0 &&
          _pendingToolRoundTrip &&
          !_receivedPostToolText) {
        _armPostToolIdleFallback(gen);
      }
    }());
  }

  void _armPostToolIdleFallback(int gen) {
    _postToolIdleTimer?.cancel();
    _postToolIdleTimer = Timer(const Duration(milliseconds: 5500), () {
      _postToolIdleTimer = null;
      if (_disposed ||
          gen != _gen ||
          !_pendingToolRoundTrip ||
          _inFlightTools > 0 ||
          _receivedPostToolText) {
        return;
      }
      final existing = stripStageCues(
        '${_reply.toString()}${_segment.toString()}',
      );
      if (existing.isNotEmpty) {
        _reply.write(_segment.toString());
        _segment.clear();
        _completeTurn();
      }
    });
  }

  void _onResponseDone(String status) {
    // 迟到/重复的 done：没有跟踪中的回复。
    if (_phase == _ResponsePhase.idle) return;
    final late = _ownerGen != _gen;
    if (late) {
      _phase = _ResponsePhase.idle;
      _notifySettled();
      _segment.clear();
      return;
    }
    _reply.write(_segment.toString());
    _segment.clear();
    if (status != 'completed') {
      _inFlightTools = 0;
      _clearToolRoundTripState();
      _phase = _ResponsePhase.idle;
      _notifySettled();
      _failPending(status == 'cancelled' ? '回复被取消' : '回复未完成');
      return;
    }
    final waitingForTool =
        _inFlightTools > 0 ||
        (_pendingToolRoundTrip && !_receivedPostToolText);
    // 这条分段发起了工具调用且尚未拿到工具后的新话轮回复：保持 creating 等待后续输出或二次工具调用。
    if (waitingForTool) {
      _preToolSpanSettled = true;
      _phase = _ResponsePhase.creating;
      return;
    }
    _completeTurn();
  }

  void _completeTurn() {
    _clearToolRoundTripState();
    _phase = _ResponsePhase.idle;
    _notifySettled();

    final pending = _pending;
    _pending = null;
    _speakTo = null;
    _onTextDelta = null;
    _onUserTranscript = null;
    if (pending == null || pending.isCompleted) return;
    final text = stripStageCues(_reply.toString());
    if (text.isEmpty) {
      pending.completeError(const FormatException('教练没有返回内容'));
    } else {
      _session?.recordAssistant(text);
      pending.complete(text);
    }
  }

  void _onLinkLost(LiveSession session) {
    if (!identical(_session, session)) return;
    _failPending('连接已断开');
    _resetConnection();
  }

  void _failPending(String message) {
    final pending = _pending;
    _pending = null;
    _speakTo = null;
    _onTextDelta = null;
    _onUserTranscript = null;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(Exception(message));
    }
  }

  void _resetConnection() {
    _idleTimer?.cancel();
    _idleTimer = null;
    _connected = false;
    unawaited(_sub?.cancel());
    _sub = null;
    _reply.clear();
    _segment.clear();
    _inFlightTools = 0;
    _clearToolRoundTripState();
    _phase = _ResponsePhase.idle;
    _failSettledWaiters('连接已断开');
    final session = _session;
    _session = null;
    if (session != null) {
      unawaited(session.close().catchError((Object _) {}));
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _connected = false;
    _failPending('已关闭');
    _resetConnection();
  }
}

enum _ResponsePhase { idle, creating, active }

/// 边录边传的实时流式语音回合句柄。
class StreamingAudioTurn implements CoachAudioTurn {
  StreamingAudioTurn._(this._speak, this._onTextDelta, this._onUserTranscript);

  final void Function(Uint8List pcm24k) _speak;
  final void Function(String partial)? _onTextDelta;
  final void Function(String transcript)? _onUserTranscript;

  final _stopSignal = Completer<void>();
  final _result = Completer<String>();
  final _preConnect = BytesBuilder(copy: false);
  final List<Uint8List> _heldDownlinkAudio = [];
  String? _heldLatestDelta;

  LiveSession? _session;
  bool Function()? _activeSession;
  bool _recordingStopped = false;
  bool _cancelled = false;
  int _recordedBytes = 0;

  /// 已累计写入的 16kHz PCM16 录音字节数。
  @override
  int get recordedBytes => _recordedBytes;

  void _bindLive(LiveSession session, bool Function() activeSession) {
    _session = session;
    _activeSession = activeSession;
    final buffered = _preConnect.takeBytes();
    if (buffered.isNotEmpty && !_cancelled && activeSession()) {
      session.appendAudio(buffered);
    }
  }

  /// 录音过程中实时送入麦克风分片。建连尚未完成时自动暂存，建连完成瞬间补推。
  @override
  void addAudio(Uint8List chunk) {
    if (_cancelled || _recordingStopped || chunk.isEmpty) return;
    _recordedBytes += chunk.length;
    final s = _session;
    if (s != null && (_activeSession?.call() ?? false)) {
      s.appendAudio(chunk);
    } else {
      _preConnect.add(chunk);
    }
  }

  void _handleDownlinkAudio(Uint8List pcm24k) {
    if (_cancelled || pcm24k.isEmpty) return;
    // 麦克风尚未关闭时不外放，杜绝默认录音通道无 AEC 时把教练自己的声音录回去。
    if (!_recordingStopped) {
      _heldDownlinkAudio.add(Uint8List.fromList(pcm24k));
      return;
    }
    _speak(pcm24k);
  }

  void _handleTextDelta(String partial) {
    if (_cancelled) return;
    if (!_recordingStopped) {
      _heldLatestDelta = partial;
      return;
    }
    _onTextDelta?.call(partial);
  }

  void _handleUserTranscript(String transcript) {
    if (_cancelled) return;
    _onUserTranscript?.call(transcript);
  }

  void _releaseBufferedOutput() {
    if (_cancelled) return;
    final delta = _heldLatestDelta;
    _heldLatestDelta = null;
    if (delta != null && delta.isNotEmpty) {
      _onTextDelta?.call(delta);
    }
    if (_heldDownlinkAudio.isNotEmpty) {
      for (final chunk in _heldDownlinkAudio) {
        _speak(chunk);
      }
      _heldDownlinkAudio.clear();
    }
  }

  void _failIfPending(Object error, StackTrace st) {
    if (!_stopSignal.isCompleted) _stopSignal.complete();
    if (!_cancelled && !_result.isCompleted) {
      _result.completeError(error, st);
    }
  }

  /// 停止录音并等待本轮教练完整回复。
  @override
  Future<String> finish() {
    if (_cancelled) {
      return Future<String>.error(StateError('语音回合已取消'));
    }
    if (!_recordingStopped) {
      _recordingStopped = true;
      _releaseBufferedOutput();
      if (!_stopSignal.isCompleted) _stopSignal.complete();
    }
    return _result.future;
  }

  /// 取消本次录音（如说话时长不足 200ms），不展示也不播放任何内容。
  @override
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _preConnect.clear();
    _heldDownlinkAudio.clear();
    _heldLatestDelta = null;
    if (!_stopSignal.isCompleted) _stopSignal.complete();
  }
}
