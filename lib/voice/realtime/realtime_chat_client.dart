import 'dart:async';
import 'dart:typed_data';

import '../../models/qwen_realtime_credential.dart';
import '../../utils/lina_log.dart';
import 'credential_retry.dart';
import 'qwen_realtime_bridge.dart' show stripStageCues;
import 'realtime_bridge.dart' show defaultRealtimeModel, resolveCoachVoice;
import 'realtime_session.dart';
import 'realtime_socket.dart';

/// AI 教练对话页的客户端：按住说话 + 文字提问，一轮一问一答。
///
/// 和训练/通话的全双工桥接不同，这里轮次由 App 决定（`turn_detection: null`）：
/// 写入一句文字、或把录好的音频提交之后，App 自己触发回答。文字提问只收字幕
/// 不播音频；语音提问的回复音频交给 [askAudio] 的 speak 回调播放。
///
/// - 建连 10 秒超时（[connectWithCredentialRetry]），凭证被拒强刷一次重试；
/// - 单轮问答 60 秒超时；
/// - 服务端客户端错误只失败当前提问，连接保留；
/// - 连接断开或服务端错误后 [isConnected] 为 false，上层重建会话。
class RealtimeChatClient {
  RealtimeChatClient({
    required this.instructions,
    required this.tools,
    required this.onToolCall,
    this.voice,
    TransportFactory? transportFactory,
    Future<QwenRealtimeCredential> Function({bool forceRefresh})?
    credentialFetch,
    this.model = defaultRealtimeModel,
    this.turnTimeout = const Duration(seconds: 60),
    this.connectTimeout = realtimeConnectTimeout,
  }) : _transportFactory = transportFactory ?? openQwenSocket,
       _credentialFetch = credentialFetch ?? fetchRealtimeCredential;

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

  /// null 不指定音色；空字符串采用当前协议的 Lumi 默认音色。
  final String? voice;

  final String model;

  /// 单轮问答（含工具往返）的总超时。
  final Duration turnTimeout;

  /// 握手超时；超时不重试，迟到的连接关掉。
  final Duration connectTimeout;

  final TransportFactory _transportFactory;
  final Future<QwenRealtimeCredential> Function({bool forceRefresh})
  _credentialFetch;

  RealtimeSession? _session;
  StreamSubscription<RealtimeEvent>? _sub;
  bool _connected = false;
  bool _disposed = false;

  /// 正在建立的连接：并发的提问共用同一次建连。
  Future<void>? _connecting;

  /// 同一时刻只跑一轮提问：转写缓冲和 pending 是整个客户端共用的。
  Future<void> _turnTail = Future<void>.value();

  Completer<String>? _pending;
  void Function(Uint8List pcm24k)? _speakTo;

  /// 轮次代际：超时即递增，晚到的事件/音频/工具结果按代际丢弃。
  int _gen = 0;

  /// 在途回复属于哪一代（发 create 时记下）。
  int _ownerGen = -1;

  /// 建连代际：握手超时后迟到的会话不得装上来。
  int _connectGen = 0;

  /// 整轮问答累计的文字（工具往返可能有多条回复）。
  final _reply = StringBuffer();

  /// 当前这条回复的字幕；responseDone 时并入 [_reply]。
  final _segment = StringBuffer();

  /// 回复阶段以服务端事件为准：下一问必须等它 settled 才发 create。
  _ResponsePhase _phase = _ResponsePhase.idle;

  /// 这路回复已经发过 response.cancel。
  bool _cancelSent = false;

  /// 超时丢弃时回复还没开始：等 ResponseCreated 到了再 cancel 一次。
  bool _cancelOnStart = false;

  /// 等着旧回复 settled 的下一问。
  final _settledWaiters = <Completer<void>>[];

  /// 这一轮发起过工具调用：done 时没有文字不算失败，等结果回传后的下一轮。
  bool _turnHadToolCall = false;

  /// 工具结果在回复结束前静默写回了：done 后要补触发一次生成。
  bool _pendingToolTrigger = false;

  /// 当前是否有可用的连接。断开或出错后为 false，上层据此重建会话。
  bool get isConnected => _connected && !_disposed;

  /// 文字提问：写入用户文字并触发回答，收集字幕直到本轮结束。不播音频。
  Future<String> askText(String text) => _serialized(() => _askText(text));

  /// An isolated, read-only classifier may return a self-delimiting result.
  /// Do not reuse its socket: the corresponding spoken audio may still be in
  /// flight. Plain chat and incomplete frames still wait for normal completion.
  Future<String> askTextOnce(
    String text, {
    required bool Function(String) isCompleteFrame,
  }) => _serialized(() async {
    try {
      return await _askText(text, isCompleteFrame: isCompleteFrame);
    } finally {
      await dispose();
    }
  });

  bool Function(String)? _frameComplete;

  /// 语音提问：把录好的 16kHz PCM16 上传并提交，触发回答；回复音频边收边
  /// 交给 [speak] 播放（24kHz PCM16），同时收集文字转录作为返回值。
  Future<String> askAudio(
    Uint8List pcm16, {
    required void Function(Uint8List pcm24k) speak,
  }) {
    if (pcm16.length.isOdd) throw const FormatException('录音不是完整的 16 位 PCM');
    if (pcm16.isEmpty) {
      throw const FormatException('录音为空');
    }
    return _serialized(() => _askAudio(pcm16, speak));
  }

  Future<T> _serialized<T>(Future<T> Function() body) {
    final previous = _turnTail;
    final done = Completer<void>();
    _turnTail = done.future;
    return previous.then((_) => body()).whenComplete(done.complete);
  }

  /// Establish the session only. No question, mic data or response.create.
  Future<void> warmUp() => _ensureConnected();

  Future<void> _ensureConnected() {
    if (_disposed) throw StateError('RealtimeChatClient 已释放');
    if (_connected) return Future<void>.value();
    final inFlight = _connecting;
    if (inFlight != null) return inFlight;
    final future = _connect().whenComplete(() => _connecting = null);
    _connecting = future;
    return future;
  }

  Future<void> _connect() async {
    final gen = ++_connectGen;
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
          // 握手已超时、已释放或又开了一条：这条过时了，关掉别泄漏。
          if (_disposed || gen != _connectGen) {
            await transport.close();
            throw StateError('连接已作废');
          }
          final session = RealtimeSession(
            transport: transport,
            logArea: 'chat',
          );
          attempt = session;
          _session = session;
          _sub = session.events.listen(_onEvent);
          session.closed.then((_) => _onLinkLost(session));
          try {
            await session.configure(
              instructions: instructions,
              tools: _toRealtimeTools(tools),
              turnDetection: null,
              voice: resolveCoachVoice(voice, isLive: session.isLive),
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
      throw StateError('RealtimeChatClient 已释放');
    }
    _connected = true;
    linaLog('chat', '实时会话已建立');
  }

  /// 工具定义转服务端的 function 嵌套格式（页面给的是扁平 Map）。
  static List<Map<String, Object?>> _toRealtimeTools(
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

  Future<String> _askText(String text, {bool Function(String)? isCompleteFrame}) async {
    await _ensureConnected();
    await _waitSettled();
    final completer = Completer<String>();
    final gen = _beginTurn(completer, speak: null);
    final session = _session!;
    _frameComplete = session.isLive && tools.isEmpty ? isCompleteFrame : null;
    session.createItem(role: 'user', text: text);
    _createResponse(gen);
    // Live's duplex timeline is driven by 16 kHz input even for typed turns.
    // This client never has a live mic; no fabricated speech and no idle timer
    // while warming/updating the connection or after the question completes.
    Timer? clock;
    if (session.isLive) {
      final silence = Uint8List(640);
      clock = Timer.periodic(const Duration(milliseconds: 20), (timer) {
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
    }
    try {
      return await completer.future.timeout(
        turnTimeout,
        onTimeout: () {
          _abortTurn(gen);
          throw TimeoutException('问答超时', turnTimeout);
        },
      );
    } finally {
      clock?.cancel();
      _frameComplete = null;
    }
  }

  Future<String> _askAudio(
    Uint8List pcm16,
    void Function(Uint8List pcm24k) speak,
  ) async {
    await _ensureConnected();
    await _waitSettled();
    final completer = Completer<String>();
    final gen = _beginTurn(completer, speak: speak);
    final session = _session!;
    if (session.isLive) {
      _createResponse(
        gen,
      ); // local ownership only, no foreground response.create
      unawaited(
        _streamRecording(session, pcm16, gen).catchError((Object _) {
          if (!_disposed && gen == _gen) _failPending('语音输入中断');
        }),
      );
    } else {
      session.appendAudio(pcm16);
      session.commitAudio();
      _createResponse(gen);
    }
    return completer.future.timeout(
      turnTimeout +
          (session.isLive
              ? Duration(milliseconds: pcm16.length ~/ 32)
              : Duration.zero),
      onTimeout: () {
        _abortTurn(gen);
        throw TimeoutException('问答超时', turnTimeout);
      },
    );
  }

  // Uploaded recordings need a realtime clock too. Streaming them all at once
  // (or committing like Realtime) truncates turn detection on Live.
  Future<void> _streamRecording(
    RealtimeSession s,
    Uint8List pcm,
    int generation,
  ) async {
    const frame = 640;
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

  /// 上一问的回复还没被服务端确认结束：等它 settled，免得 create 被拒。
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
  }) {
    final gen = ++_gen;
    _pending = completer;
    _speakTo = speak;
    _reply.clear();
    _segment.clear();
    _turnHadToolCall = false;
    _pendingToolTrigger = false;
    return gen;
  }

  /// 出站 create 只在 idle 发，并记下它属于哪一代。
  void _createResponse(int gen) {
    _ownerGen = gen;
    _phase = _ResponsePhase.creating;
    _cancelSent = false;
    _session?.responseCreate();
  }

  /// 超时即作废这一轮：清 pending/speak、递增代际，晚到事件不再串进来。
  void _abortTurn(int gen) {
    if (gen != _gen) return;
    _pending = null;
    _speakTo = null;
    _reply.clear();
    _segment.clear();
    _turnHadToolCall = false;
    _pendingToolTrigger = false;
    _gen++;
    if (_session?.isLive == true) {
      // Live has no foreground cancel acknowledgement or server turn ID.
      // A late answer from this connection cannot own the next question.
      _resetConnection();
      return;
    }
    // 超时属 App 主动丢弃：回复还在生成时发一次 cancel 促它结束。
    if (_phase == _ResponsePhase.creating) _cancelOnStart = true;
    _cancelResponse();
  }

  void _cancelResponse() {
    if (_cancelSent || _phase != _ResponsePhase.active) return;
    _cancelSent = true;
    _phase = _ResponsePhase.cancelling;
    _session?.responseCancel();
  }

  // ── 服务端事件 ──────────────────────────────────────────

  /// 内容事件属于当前轮才收：已 settled 或代际不符（超时后晚到）的一律丢弃。
  bool get _acceptContent => _phase != _ResponsePhase.idle && _ownerGen == _gen;

  void _markActive() {
    if (_phase != _ResponsePhase.cancelling) _phase = _ResponsePhase.active;
  }

  void _onEvent(RealtimeEvent e) {
    switch (e) {
      case ResponseCreated():
        _phase = _ResponsePhase.active;
        _cancelSent = false;
        if (_cancelOnStart) {
          _cancelOnStart = false;
          _cancelResponse();
        }
      case CoachTextDelta(:final text):
        if (!_acceptContent) return;
        _markActive();
        _segment.write(text);
        final complete = _frameComplete;
        final pending = _pending;
        if (complete != null && pending != null && !pending.isCompleted) {
          final frame = _segment.toString();
          if (complete(frame)) pending.complete(frame);
        }
      case CoachTextDone(:final text):
        if (!_acceptContent) return;
        _markActive();
        _segment
          ..clear()
          ..write(text);
      case CoachAudioDelta(:final pcm):
        if (!_acceptContent) return;
        _markActive();
        // 文字模式不播放。
        if (pcm.isNotEmpty && _speakTo != null) _speakTo!(pcm);
      case FunctionCallRequested(:final callId, :final name, :final arguments):
        if (!_acceptContent) return;
        _markActive();
        _onToolCall(callId, name, arguments);
      case ResponseFinished(:final status):
        _onResponseDone(status);
      case ServerError(:final type, :final code, :final message):
        // 只记错误码，不记服务端消息原文。
        linaLog('chat', '服务端报错：$type $code');
        if (type == 'server_error') {
          // 服务端错误会断连接：这一轮失败，上层重建会话。
          _failPending('语音服务出错');
          _resetConnection();
          return;
        }
        // create 被拒：这条回复不会有 done，阶段回 idle 放行下一问。
        if (_phase == _ResponsePhase.creating) {
          _phase = _ResponsePhase.idle;
          _cancelOnStart = false;
          _notifySettled();
          _failPending('语音服务出错');
          return;
        }
        // cancel 被拒「没有进行中的回复」：服务端早已结束，当作 settled。
        if (_phase == _ResponsePhase.cancelling &&
            message.toLowerCase().contains('no active response')) {
          _onResponseDone('cancelled');
          return;
        }
        // 回复正在出内容时收到的报错，多半是重复触发被拒：不能把这一轮失败掉。
        if (_phase == _ResponsePhase.active) return;
        _failPending('语音服务出错');
      case SpeechStarted():
      case SpeechStopped():
      case UserHeard():
      case AmbientTranscript():
      case UnknownEvent():
        break;
    }
  }

  void _onToolCall(String callId, String name, Map<String, Object?> arguments) {
    if (callId.isEmpty || name.isEmpty) return;
    _turnHadToolCall = true;
    final gen = _gen;
    final session = _session;
    linaLog('chat', '教练调用工具：$name');
    unawaited(() async {
      Map<String, Object?> result;
      try {
        result = await onToolCall(name, arguments);
      } catch (_) {
        result = {'ok': false, 'reason': '没有保存成功'};
      }
      // 超时后晚到的结果：这一轮已作废，不再写回、不再触发。
      if (_disposed ||
          session == null ||
          !identical(session, _session) ||
          gen != _gen) {
        return;
      }
      if (_session!.isLive) {
        _session!.liveToolResult(callId, result, respond: true);
        return;
      }
      _session!.createItem(
        type: 'function_call_output',
        callId: callId,
        output: result,
      );
      // 发起调用的那条回复还没结束：结果先静默写回，done 后补触发。
      if (_phase != _ResponsePhase.idle) {
        _pendingToolTrigger = true;
      } else {
        _createResponse(gen);
      }
    }());
  }

  void _onResponseDone(String status) {
    // 迟到/重复的 done：没有跟踪中的回复。
    if (_phase == _ResponsePhase.idle) return;
    final late = _ownerGen != _gen;
    _phase = _ResponsePhase.idle;
    _cancelOnStart = false;
    // 服务端确认结束：放行等着的下一问。
    _notifySettled();
    if (late) {
      // 超时那一轮的回复：不进本轮结果，也不补触发。
      _segment.clear();
      return;
    }
    _reply.write(_segment.toString());
    _segment.clear();
    if (status != 'completed') {
      _failPending(status == 'cancelled' ? '回复被取消' : '回复未完成');
      return;
    }
    if (_pendingToolTrigger) {
      // 工具结果已写回：触发基于结果的回答，这一轮还没完。
      _pendingToolTrigger = false;
      _createResponse(_gen);
      return;
    }
    final hadTool = _turnHadToolCall;
    _turnHadToolCall = false;
    // 这条回复只是发起了工具调用，没有文字：等结果回传后的下一轮再完成。
    if (hadTool && (_session?.isLive == true || _reply.isEmpty)) return;

    final pending = _pending;
    _pending = null;
    _speakTo = null;
    if (pending == null || pending.isCompleted) return;
    final text = stripStageCues(_reply.toString());
    if (text.isEmpty) {
      pending.completeError(const FormatException('教练没有返回内容'));
    } else {
      pending.complete(text);
    }
  }

  void _onLinkLost(RealtimeSession session) {
    if (!identical(_session, session)) return;
    _failPending('连接已断开');
    _resetConnection();
  }

  void _failPending(String message) {
    final pending = _pending;
    _pending = null;
    _speakTo = null;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(Exception(message));
    }
  }

  void _resetConnection() {
    _connected = false;
    unawaited(_sub?.cancel());
    _sub = null;
    _reply.clear();
    _segment.clear();
    _phase = _ResponsePhase.idle;
    _cancelSent = false;
    _cancelOnStart = false;
    _failSettledWaiters('连接已断开');
    final session = _session;
    _session = null;
    if (session != null) {
      unawaited(session.close().catchError((Object _) {}));
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _connected = false;
    _failPending('已关闭');
    _resetConnection();
  }
}

/// 回复阶段：只由服务端事件推进，出站 create/cancel 据此串行化。
enum _ResponsePhase { idle, creating, active, cancelling }
