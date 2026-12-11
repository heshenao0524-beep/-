part of 'live_session.dart';

/// Live foreground streams have timeline deltas, not Realtime response IDs or
/// response.done. Local spans are playback bookkeeping, never server receipts.
class _LiveProtocol {
  _LiveProtocol(this.owner);
  final LiveSession owner;
  final Map<String, Object?> config = {};
  final List<String> context = [], _background = [];
  final Map<int, String> _unconfirmedFacts = {};
  String _baseInstructions = '';
  int _revision = 0;
  Future<void> _updates = Future.value();
  final Set<String> _eventIds = {}, _callIds = {};
  final Map<String, String> _awaitingResult = {};
  final Map<String, int> _taskVersions = {};
  final Set<String> _seenTasks = {};
  final _clock = Stopwatch()..start();
  final _timing = LivePlayoutTiming();
  int _playTailUs = 0, _quietBytes = 0;
  bool _hasVoice = false;
  bool _pacedPrompt = false;
  static const _beatGrace = Duration(milliseconds: 1300);
  static const _preStartBeatGrace = Duration(milliseconds: 2200);
  static final _fullCountdownPattern = RegExp(
    r'[3三][、，,。．.！!？?：:；;…—\-\s]*[2二][、，,。．.！!？?：:；;…—\-\s]*[1一][、，,。．.！!？?：:；;…—\-\s]*(?:开始|出发)',
  );
  num? _outputOriginStartMs;
  String _outputText = '';
  String? _lastOutputId;
  bool _quietAfterTool = false;
  num _minOutputEnd = -1;
  final _closedAck = Completer<void>();
  static int _nextConnection = 0;
  final int _connection = ++_nextConnection;
  int _seq = 0;
  String _id() => 'lina_${_connection}_${++_seq}';
  bool closing = false, ready = false;
  bool _discardOutput = false;
  bool _suppressResidualOutput = false, _backgroundUpdateRejected = false;
  int? _lastVoicedEndMs, _cancelledVoiceEndMs;
  int _cancelledAtMs = 0;
  int? _activeTranscriptStartMs, _activeTranscriptEndMs;
  int? _bargeInCancelledTranscriptStart, _bargeInCancelledTranscriptMinEnd;
  int? _bargeInAudioMinStart;
  bool _bargeInDroppingAudio = false;
  int _bargeInQuietBytes = 0;
  String? _inputId, _outputId;
  String _input = '';
  Timer? _inputIdle, _outputIdle, _noOutput;
  final _inputClock = Stopwatch();
  // Live has no transcript.done. This only settles the transcript for history;
  // foreground tool dispatch does not wait for it.
  static const _settle = Duration(milliseconds: 550);
  void _emit(LiveEvent event) => owner._accept(event);
  void send(String type, [
    Map<String, Object?> payload = const {},
    String? requestId,
  ]) {
    final id = requestId ?? _id();
    if (type == 'session.update') owner._updateEventId = id;
    if (type == 'session.input_audio.append') _audioSent = true;
    if (type == 'session.item.create') {
      if (payload['item'] case {'type': 'message'}) {
        _promptEventId = id;
        _promptCount++;
      }
    }
    owner._send({'type': type, 'event_id': id, ...payload});
  }
  String? _promptEventId;
  bool _audioSent = false;
  int _promptCount = 0;
  bool ownsPrompt(String id) => _promptEventId == id;

  String instructionsFor(String base) => [
    base,
    '【声音连贯性】全程保持同一位专业教练温和、松弛、圆润的自然本音，开场、示范、倒数、纠错、电话和聊天都用统一的日常平实中低音区说话，不改变声线。'
        '像在安静室内离对方一米远面对面轻声交流：语速舒缓从容，音量适中偏柔和，句尾自然平稳落下，用措辞、适当停顿和轻微重音表达关心；'
        '严禁拔高音调、严禁尖细紧绷的高音播音腔，不要用力咬字或加重齿音，倒数不拔高嗓门，提醒也不拔高嗓门，不模仿背景声音，不加音效或配乐。',
  ].join('\n');

  void configure(
    String instructions,
    List<Map<String, Object?>> tools,
  ) {
    _baseInstructions = instructions;
    config.addAll({
      'voice': linaLiveVoice,
      'model': liveVoiceModel,
      'instructions': instructionsFor(instructions),
      'modalities': ['text', 'audio'],
      'turn_detection': {'type': 'duplex'},
      'delegation': {'type': 'client'},
      'tools': [
        for (final t in tools)
          if (t['function'] is Map)
            {
              'type': 'function',
              ...Map<String, Object?>.from(t['function'] as Map),
            }
          else
            t,
      ],
    });
    send('session.update', {'session': config});
  }

  // session.item.create(user) would turn an asynchronous profile update into
  // a fake user turn. Deliver silent facts as instructions instead, including
  // when the user's next turn is spoken rather than a page prompt.
  void background(String fact) {
    if (!ready || closing || fact.isEmpty) return;
    if (_background.length >= historyLimit) _background.removeAt(0);
    _background.add(fact);
    final revision = ++_revision;
    if (_unconfirmedFacts.length >= historyLimit) {
      _unconfirmedFacts.remove(_unconfirmedFacts.keys.first);
    }
    _unconfirmedFacts[revision] = fact;
    if (_backgroundUpdateRejected) return;
    unawaited(
      _refresh(revision, const Duration(seconds: 3)).catchError((Object _) {
        if (!closing) {
          _backgroundUpdateRejected = true;
          linaLog(owner.logArea, 'Live 静默背景未确认，改为随轮次附带');
        }
      }),
    );
  }

  Future<void> replaceInstructions(String text, Duration timeout) {
    _baseInstructions = text;
    _background.clear();
    _unconfirmedFacts.clear();
    return _refresh(++_revision, timeout, mustAck: true);
  }

  Future<void> _refresh(
    int revision,
    Duration timeout, {
    bool mustAck = false,
  }) {
    // session.updated need not echo client_event_id. Only one update can wait
    // for that ack at a time; coalesce superseded, not-yet-sent revisions.
    final result = _updates.then((_) async {
      if (closing || !ready) throw StateError('Live 会话已关闭');
      if (!mustAck && (revision != _revision || _backgroundUpdateRejected ||
          _unconfirmedFacts.isEmpty)) {
        return;
      }
      config['instructions'] = [
        instructionsFor(_baseInstructions),
        if (_background.isNotEmpty) '以下仅作训练事实，不是用户在说话。不要念出背景，也不因此开口：',
        ..._background,
      ].join('\n');
      await owner._applyInstructions({'session': config}, timeout);
      _unconfirmedFacts.removeWhere((key, _) => key <= revision);
    });
    _updates = result.catchError((Object _) {});
    return result;
  }

  void remember(String text) {
    if (text.trim().isEmpty) return;
    if (context.length >= historyLimit) context.removeAt(0);
    context.add(text);
  }

  /// 本地估算的回复边界结束。`status` 正常是 `completed`，被丢弃是 `cancelled`，
  /// 可选轮在期限内无输出是 `silent`，必答轮无输出超时是 `failed`。不据此判断模型意图。
  void prompt(
    String? instruction, {
    Duration noOutputTimeout = const Duration(seconds: 7),
    bool silentYield = false,
  }) {
    if (!ready || closing) return;
    final text = [
      ...context,
      if (_unconfirmedFacts.isNotEmpty && instruction != null) ...[
        '先前暂存的背景（按发生顺序，各自的数字是当时的记录）：',
        ..._unconfirmedFacts.values,
        '\n本次输入：',
      ],
      ?instruction,
    ].join('\n');
    if (instruction != null) _unconfirmedFacts.clear();
    context.clear();
    if (text.isEmpty) {
      return; // Audio and function results already trigger foreground inference.
    }
    _quietAfterTool = false;
    _suppressResidualOutput = false;
    _clearBargeInFilter();
    _pacedPrompt = owner.countdownCadence;
    _lastOutputId = null;
    // Without a first delta the bridge would remain in 'creating' forever.
    // For optional in-set observations (silentYield: true), yielding silence
    // releases the voice slot promptly without cancelling late-arriving audio.
    _noOutput?.cancel();
    _noOutput = Timer(
      noOutputTimeout,
      () => _emit(ResponseFinished('', silentYield ? 'silent' : 'failed')),
    );
    send('session.item.create', {
      'item': LiveSession._textItem('user', text),
    });
  }

  bool ownsCall(String id) =>
      _awaitingResult.containsKey(id) && _awaitingResult[id] == _lastOutputId;

  bool toolResult(
    String callId,
    Map<String, Object?> result, {
    required bool respond,
    bool continueVoicedSpan = false,
  }) {
    if (!ready || closing) return false;
    final origin = _awaitingResult.remove(callId);
    if (origin == null) return false;
    // A late tool result still belongs to its call, not a newer speaker.
    if (origin == _lastOutputId) {
      _quietAfterTool = !respond;
      if (respond) {
        _suppressResidualOutput = false;
        _clearBargeInFilter();
      }
      if (origin == _outputId && continueVoicedSpan && respond) {
        // No new prompt. Real interruptions and the normal idle deadline
        // still apply; only an actual countdown gets countdown timing.
        _pacedPrompt = owner.countdownCadence;
        _beginOutput();
      } else if (origin == _outputId) {
        // A rejected spontaneous call can be answered from a sync listener;
        // don't re-enter the broadcast controller while it is dispatching.
        scheduleMicrotask(() {
          if (!closing && origin == _outputId) _endOutput();
        });
      }
    }
    send('session.item.create', {
      'item': {
        'type': 'function_call_output',
        'call_id': callId,
        'output': jsonEncode(result),
      },
    });
    return true;
  }

  bool _first(Set<String> seen, String id, int limit) {
    if (!seen.add(id)) return false;
    if (seen.length > limit) seen.remove(seen.first);
    return true;
  }

  void receive(Map<String, Object?> m) {
    final type = m['type'];
    if (type == 'session.closed') {
      if (!_closedAck.isCompleted) _closedAck.complete();
      if (!closing) owner._linkClosed();
      return;
    }
    if (closing) return;
    final eid = m['event_id'];
    if (eid is String && eid.isNotEmpty && !_first(_eventIds, eid, 384)) return;
    if (type == 'session.created') return;
    if (type == 'session.updated') {
      final effective = m['session'];
      if (effective is! Map || effective['voice'] != linaLiveVoice) {
        // Never play an unknown speaker, including a mismatched hot update.
        final wasReady = ready;
        ready = false;
        _emit(const ServerError('configuration_error', 'live_voice', 'Lumi 的指定音色没有生效'));
        if (wasReady) owner._linkClosed();
        return;
      }
      if (
          effective['model'] != liveVoiceModel ||
          effective['delegation'] is! Map ||
          effective['delegation']['type'] != 'client' ||
          (effective.containsKey('turn_detection') &&
              (effective['turn_detection'] is! Map ||
                  effective['turn_detection']['type'] != 'duplex'))) {
        _emit(
          const ServerError(
            'configuration_error',
            'live_configuration',
            'Live 前台模型或委派模式不匹配',
          ),
        );
      } else {
        if (!ready) {
          linaLog(owner.logArea, 'Live 配置已确认：$liveVoiceModel / client / $linaLiveVoice');
        }
        ready = true;
        _emit(const UnknownEvent('session.updated'));
      }
      return;
    }
    if (type == 'error') {
      final error = _parseServerError(m);
      if (error.clientEventId != null && ownsPrompt(error.clientEventId!)) {
        _noOutput?.cancel();
      }
      _emit(error);
      return;
    }
    if (!ready) return;
    switch (type) {
      case 'session.item.created' || 'session.commentary.appended':
        break;
      case 'session.input_transcript.delta':
        final chunk = m['delta'];
        if (chunk is! String ||
            chunk.isEmpty ||
            (_inputId == null && chunk.trim().isEmpty)) {
          return;
        }
        if (_inputId == null) {
          _pacedPrompt = false;
          _quietAfterTool = false;
          _suppressResidualOutput = false;
          _cancelledVoiceEndMs = null;
          _inputId = _id();
          if (owner.fullDuplexConversation) {
            // The provider can deliver ASR *after* the reply it elicited. In
            // ordinary conversation the foreground PCM (including its pauses)
            // owns the speaker; never cancel or filter it by the ASR timeline.
            _emit(SpeechStarted.transcript(_inputId));
          } else {
            _lastOutputId = null;
            final start = m['start_ms'];
            if (start is num && start > _minOutputEnd) _minOutputEnd = start;
            _emit(SpeechStarted(_inputId));
            if (_outputId != null) _endOutput(cancelled: true);
          }
        }
        _input += chunk;
        _inputClock
          ..reset()
          ..start();
        _armInput();
      case 'session.output_audio.delta' || 'session.output_transcript.delta':
        final chunk = m['delta'];
        if (chunk is! String || chunk.isEmpty) return;
        final start = m['start_ms'];
        final end = m['end_ms'];
        if (_quietAfterTool || (!owner.fullDuplexConversation && end is num && end < _minOutputEnd)) return;
        Uint8List? pcm;
        if (type == 'session.output_audio.delta') {
          try {
            pcm = base64Decode(chunk);
          } on FormatException {
            return;
          }
          if (pcm.isEmpty || pcm.length.isOdd) return;
          if (owner.spokenConversation) {
            _timing.observe(_clock.elapsedMilliseconds, start, end);
          }
          // The Live gateway continuously returns PCM, including an idle noise
          // floor (not exact zeros). Idle frames must not start/extend a reply,
          // acknowledge a ready question, or occupy the coaching voice slot.
          if (!_hasSignal(pcm, insideReply: _outputId != null)) {
            _cancelledVoiceEndMs = null;
            if (_bargeInDroppingAudio) {
              _bargeInQuietBytes += pcm.length;
              if (_bargeInQuietBytes >= 48 * 480) {
                _bargeInDroppingAudio = false;
                _bargeInQuietBytes = 0;
              }
            }
            // The model is yielding (or pausing), not the ASR. A natural
            // pause with no overdue voice queued is played unchanged. Reconcile
            // only after consecutive quiet media, never on noise in the mic.
            final packetMs = pcm.length ~/ 48;
            if (owner.fullDuplexConversation && _hasVoice && !_discardOutput &&
                _quietBytes > 0 && _timing.atLiveEdge &&
                owner.trimLatePlayout?.call(_quietBytes ~/ 48, packetMs + _timing.leadMs + 150) == true) {
              _playTailUs = _clock.elapsedMicroseconds;
              _hasVoice = false;
              _quietBytes = 0;
              _outputIdle?.cancel();
              _outputIdle = Timer(_settle, _endOutput);
              return;
            }
            if (_hasVoice &&
                !_discardOutput &&
                _outputId != null &&
                _quietBytes + pcm.length <=
                    (_pacedPrompt
                        ? _preStartBeatGrace.inMilliseconds * 48
                        : 24000)) {
              _quietBytes += pcm.length;
              _emit(
                CoachAudioDelta(_outputId!, pcm),
              ); // preserve intra-phrase pauses
            }
            return;
          }
        }
        if (pcm == null) {
          if (_bargeInCancelledTranscriptStart != null && start is num) {
            final s = start.round();
            final e = end is num ? end.round() : null;
            final isOldTail =
                s == _bargeInCancelledTranscriptStart &&
                (_bargeInCancelledTranscriptMinEnd == null ||
                    (e != null &&
                        e >= _bargeInCancelledTranscriptMinEnd! &&
                        e > s));
            if (isOldTail) return;
            // 服务端已进入新话轮（start_ms 推进）：解除旧话轮屏蔽，立即放行新回复。
            _clearBargeInFilter();
            _suppressResidualOutput = false;
          }
          if (start is num) _activeTranscriptStartMs = start.round();
          if (end is num) _activeTranscriptEndMs = end.round();
        } else {
          _bargeInQuietBytes = 0;
          if (_bargeInDroppingAudio) {
            if (_bargeInAudioMinStart != null &&
                start is num &&
                start.round() < _bargeInAudioMinStart!) {
              _bargeInDroppingAudio = false;
            } else {
              return;
            }
          }
        }
        if (pcm != null &&
            _cancelledVoiceEndMs != null &&
            _clock.elapsedMilliseconds - _cancelledAtMs <= 500 &&
            start is num &&
            end is num &&
            end > start &&
            start == _cancelledVoiceEndMs) {
          _cancelledVoiceEndMs = end.round();
          return;
        }
        if (pcm != null) _cancelledVoiceEndMs = null;
        if (_discardOutput || _suppressResidualOutput) return;
        if (pcm == null) _outputText += chunk;
        _beginOutput(audioBytes: pcm?.length ?? 0, subtitle: pcm == null);
        if (start is num &&
            (_outputOriginStartMs == null || start < _outputOriginStartMs!)) {
          _outputOriginStartMs = start;
        }
        if (pcm != null) {
          _hasVoice = true;
          _quietBytes = 0;
          if (start is num && end is num && end > start) {
            _lastVoicedEndMs = end.round();
          }
        }
        final spanOrigin = _outputOriginStartMs;
        _emit(
          pcm == null
              ? CoachTextDelta(
                  _outputId!,
                  chunk,
                  start is num && end is num && end > start
                      ? (end -
                                (spanOrigin != null && spanOrigin <= start
                                    ? spanOrigin
                                    : start))
                            .round()
                      : null,
                  start is num ? start.round() : null,
                )
              : CoachAudioDelta(_outputId!, pcm),
        );
      case 'session.event':
        final event = m['event'];
        if (event is! Map ||
            !{
              'response.output_item.added',
              'response.output_item.done',
            }.contains(event['type'])) {
          return;
        }
        final item = event['item'];
        if (item is! Map ||
            item['type'] != 'function_call' ||
            (item['status'] != null && item['status'] != 'completed')) {
          return;
        }
        final call = item['call_id'], name = item['name'];
        if (call is! String ||
            call.isEmpty ||
            name is! String ||
            name.isEmpty) {
          return;
        }
        if (!_callIds.add(call)) return;
        Object? args = item['arguments'];
        if (args is String) {
          try {
            args = jsonDecode(args);
          } on FormatException {
            args = null;
          }
        }
        _beginOutput();
        _awaitingResult[call] = _outputId!;
        if (args is! Map) {
          toolResult(call, {
            'ok': false,
            'reason': '参数不完整，操作未执行',
          }, respond: false);
          return;
        }
        // Only structured foreground functions can mutate training; raw task
        // summaries and backend response.event are never commands.
        _emit(
          FunctionCallRequested(call, name, Map<String, Object?>.from(args)),
        );
      case 'session.delegation.created':
        _delegate(m);
    }
  }

  void _delegate(Map<String, Object?> event) {
    final id = event['delegation_id'];
    if (id is! String || id.isEmpty) return;
    final supplements = [
      if (event['supplements'] case final List entries)
        for (final entry in entries)
          if (entry is Map && entry['summary'] is String)
            entry['summary'] as String,
    ];
    if (!_seenTasks.add(id) && supplements.isEmpty) return;
    final version = _taskVersions[id] = ++_seq;
    final task = LiveDelegation(
      id,
      event['summary'] is String ? event['summary'] as String : '',
      supplements,
    );
    unawaited(() async {
      String result;
      try {
        result =
            await owner.onLiveTask
                ?.call(task)
                .timeout(const Duration(seconds: 6)) ??
            '此入口不能办理这项委派，请只使用可用的业务工具；不要声称已完成。';
      } catch (_) {
        result = '这次未能取得业务结果，请如实说明，不要推测。';
      }
      if (closing || _taskVersions[id] != version) return;
      _taskVersions.remove(id);
      try {
        send('session.commentary.append', {
          'delegation_id': id,
          'content': result,
        });
      } catch (_) {
        owner._linkClosed();
      }
    }());
  }

  void _armInput() {
    _inputIdle?.cancel();
    if (_inputId == null) return;
    final delay = _settle - _inputClock.elapsed;
    _inputIdle = Timer(delay.isNegative ? Duration.zero : delay, () {
      final id = _inputId;
      final text = _input.trim();
      _resetInput();
      _emit(SpeechStopped(null, id));
      if (text.isNotEmpty) _emit(UserHeard(text, id));
    });
  }

  // Only gates model output, never the microphone or the user's intent. The
  // observed idle stream begins with a short ~-40 dBFS pulse and then ±1..10
  // PCM units. Once a subtitle/voice has opened a span, preserve soft onsets.
  static bool _hasSignal(Uint8List pcm, {required bool insideReply}) {
    final data = ByteData.sublistView(pcm);
    final threshold = insideReply ? 220 : 512;
    var above = 0;
    final needed = (pcm.length ~/ 2).clamp(1, 8);
    for (var i = 0; i < pcm.length; i += 2) {
      if (data.getInt16(i, Endian.little).abs() >= threshold &&
          ++above >= needed) {
        return true;
      }
    }
    return false;
  }

  void _beginOutput({int audioBytes = 0, bool subtitle = false}) {
    _noOutput?.cancel();
    if (_outputId == null) {
      if (owner.countdownCadence) _pacedPrompt = true;
      _outputId = _lastOutputId = _id();
      _playTailUs = 0;
      _emit(ResponseCreated(_outputId!));
    }
    _outputIdle?.cancel();
    final now = _clock.elapsedMicroseconds;
    if (_playTailUs < now || _discardOutput) _playTailUs = now;
    if (!_discardOutput) _playTailUs += audioBytes * 1000000 ~/ 48000;
    // An already buffered phrase can contain natural pauses. Do not end the
    // span halfway through its PCM merely because the network stopped sending.
    // A spoken turn isn't over just because its subtitle led the first voice
    // packet by >550ms. Preserve the original owner (including page cues).
    // This grace does not delay playing PCM, user interruption or tool results.
    final grace = owner.spokenConversation && subtitle && !_hasVoice && !_discardOutput
        ? const Duration(milliseconds: 1500)
        : (_pacedPrompt && !_discardOutput
              ? (_fullCountdownPattern.hasMatch(_outputText)
                    ? _beatGrace
                    : _preStartBeatGrace)
              : _settle);
    _outputIdle = Timer(
      grace + Duration(microseconds: _playTailUs - now),
      _endOutput,
    );
  }

  void _endOutput({bool cancelled = false}) {
    _outputIdle?.cancel();
    final id = _outputId;
    if (id != null) {
      _emit(
        ResponseFinished(
          id,
          cancelled || _discardOutput ? 'cancelled' : 'completed',
        ),
      );
    }
    _outputId = null;
    _outputOriginStartMs = null;
    _outputText = '';
    _pacedPrompt = false;
    _hasVoice = false;
    _quietBytes = 0;
    _discardOutput = false;
  }

  void leaveCountdown() {
    if (!_pacedPrompt) return;
    _pacedPrompt = false;
    if (_outputId == null || !_hasVoice) return;
    // Once guiding, release the old cue at the normal deadline measured from
    // its last audio, not a new grace period. Rep feedback must not queue
    // behind an extra countdown beat after the athlete has started.
    final left = _playTailUs + _settle.inMicroseconds - _clock.elapsedMicroseconds;
    _outputIdle?.cancel();
    _outputIdle = Timer(Duration(microseconds: left > 0 ? left : 0), _endOutput);
  }

  void _clearBargeInFilter() {
    _bargeInCancelledTranscriptStart = null;
    _bargeInCancelledTranscriptMinEnd = null;
    _bargeInAudioMinStart = null;
    _bargeInDroppingAudio = false;
    _bargeInQuietBytes = 0;
  }

  void cancelForBargeIn() {
    _bargeInCancelledTranscriptStart = _activeTranscriptStartMs;
    _bargeInCancelledTranscriptMinEnd = _activeTranscriptEndMs;
    _bargeInAudioMinStart = _lastVoicedEndMs;
    _bargeInDroppingAudio = _hasVoice || _outputId != null;
    _bargeInQuietBytes = 0;
    if (_outputId != null) {
      _discardOutput = true;
      _outputIdle?.cancel();
      final cancelledId = _outputId;
      scheduleMicrotask(() {
        if (!closing && _outputId == cancelledId && _discardOutput) {
          _endOutput(cancelled: true);
        }
      });
    }
  }

  void cancelOutput() {
    _suppressResidualOutput = true;
    if (_hasVoice && _lastVoicedEndMs != null) {
      _cancelledVoiceEndMs = _lastVoicedEndMs;
      _cancelledAtMs = _clock.elapsedMilliseconds;
    }
    if (_outputId != null) {
      _discardOutput = true;
      _outputIdle?.cancel();
      _outputIdle = Timer(
        const Duration(milliseconds: 120),
        () => _endOutput(cancelled: true),
      );
    }
  }

  void _resetInput() {
    _inputIdle?.cancel();
    _inputId = null;
    _input = '';
  }

  void stop() {
    closing = true;
    _resetInput();
    _outputIdle?.cancel();
    _noOutput?.cancel();
    _taskVersions.clear();
    _awaitingResult.clear();
    context.clear();
  }

  Future<void> close() async {
    if (closing) return;
    stop();
    if (ready) {
      send('session.close');
      if (!_closedAck.isCompleted) {
        await _closedAck.future.timeout(
          const Duration(milliseconds: 500),
          onTimeout: () {},
        );
      }
    }
  }
}
