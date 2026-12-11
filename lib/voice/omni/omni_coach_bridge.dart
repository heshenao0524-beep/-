import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../models/qwen_live_credential.dart';
import '../../utils/lina_log.dart';
import '../audio_route.dart';
import '../live/audio_sink.dart';
import '../live/credential_retry.dart';
import '../live/leak_detector.dart';
import '../live/live_bridge.dart';
import '../live/live_socket.dart';
import '../live/pcm_player_sink.dart';
import 'omni_socket.dart';

class _Turn {
  _Turn(
    this.text,
    this.priority, {
    this.motion = false,
    this.expires,
    this.onStart,
  });
  final String text;
  final ObservationPriority priority;
  final bool motion;
  final DateTime? expires;
  final void Function(String)? onStart;
  bool get expired => expires?.isBefore(DateTime.now()) ?? false;
}

enum CoachVoiceScene { training, call, chat }

/// One negotiated coach identity. Calls and training use semantic VAD;
/// push-to-talk/text chat explicitly commits each user turn.
class OmniCoachBridge
    implements
        LiveBridge,
        ForegroundTurnControl,
        TransientCueControl,
        SetProgressContext,
        LiveReadyContinuation {
  OmniCoachBridge({
    required this.audioSink,
    this.transportFactory = openCoachOmniSocket,
    this.credentialFetch = fetchLiveCredential,
    this.scene = CoachVoiceScene.training,
    this.onChatText,
  });
  final CoachVoiceScene scene;
  final void Function(String)? onChatText;
  bool get _manual => scene == CoachVoiceScene.chat;
  bool _chatAudio = false;
  bool _responseHadTools = false;
  final AudioSink audioSink;
  final TransportFactory transportFactory;
  final Future<QwenLiveCredential> Function({bool forceRefresh})
  credentialFetch;
  final _events = StreamController<BridgeEvent>.broadcast();
  final _clock = Stopwatch()..start();
  LiveTransport? _wire;
  StreamSubscription<String>? _sub;
  Completer<void>? _handshake;
  bool _ready = false, _closed = false, _userSpeaking = false;
  int _connection = 0, _seq = 0, _playUntil = 0;
  String _system = '', _text = '';
  List<ToolDef> _tools = const [];
  late LeakDetector _leaks;
  AudioOutputRoute currentAudioRoute = AudioOutputRoute.unknown;
  bool _muted = false, _atReadyQuestion = false;
  ListenMode _mode = ListenMode.full;
  _Turn? _queued, _requested, _activeTurn, _playbackTurn;
  String? _rid, _requestEvent, _readyCall;
  int _audioBytes = 0;
  bool _discard = false, _cancelOnCreate = false, _cancelSent = false;
  final _calls = <String, String>{};
  final _seenCalls = <String>{};
  Timer? _wake, _requestTimeout, _callAudioEnd;
  String? _playingCallId;
  void Function(String)? _countdownStarted;
  DateTime? _countdownExpires;

  @override
  Stream<BridgeEvent> get events => _events.stream;
  @override
  bool get ownsSpokenTurns => true;
  @override
  bool get recentlySentReadyAudio => false; // Native VAD precedes tool dispatch.
  @override
  bool ownsReadyCall(String id) => _calls[id] == 'confirm_ready';
  @override
  void listenForReadyAnswer() {
    if (!_ready) return;
    _atReadyQuestion = true;
    // response.instructions applies only to the generated page question.
    // Persist its phase for the separate VAD response to the athlete's answer.
    _fact(
      '现在处于准备确认页。用户接下来是在回答你刚问的准备问题。'
      '听懂本人愿意现在开始时，第一步调用 confirm_ready，等工具返回倒数安排再开口。'
      '想等一会、提问或说不舒服时，按实际意思回应，继续留在准备页。',
    );
  }

  @override
  void expectReadyAudio(
    String id,
    void Function(String)? cb,
    DateTime? expiresAt,
  ) {
    if (!ownsReadyCall(id)) return;
    _readyCall = id;
    _countdownStarted = cb;
    _countdownExpires = expiresAt;
  }

  @override
  Future<void> connect({
    required String systemPrompt,
    required List<ToolDef> tools,
  }) async {
    _tools = List.of(tools);
    _leaks = LeakDetector(
      toolNames: [
        ...tools.map((t) => t.name),
        if (scene == CoachVoiceScene.training) 'keep_watching',
      ],
    );
    await _open(systemPrompt);
  }

  Future<void> _open(String prompt) async {
    final generation = ++_connection;
    _system = prompt;
    _atReadyQuestion = false;
    _chatAudio = false;
    await _disconnect();
    await connectWithCredentialRetry<void>(
      fetch: credentialFetch,
      open: (credential) async {
        final wire = await transportFactory(
          credential: credential,
          model: coachRealtimeModel,
        );
        if (_closed || generation != _connection) {
          await wire.close();
          throw StateError('教练会话已关闭');
        }
        _wire = wire;
        final handshake = _handshake = Completer<void>();
        _sub = wire.messages.listen(
          (s) {
            if (!identical(wire, _wire)) return;
            final Object? m;
            try {
              m = jsonDecode(s);
            } on FormatException {
              return;
            }
            if (m is Map) _receive(m);
          },
          onError: (Object _) => _lost(wire),
          onDone: () => _lost(wire),
        );
        try {
          await handshake.future.timeout(const Duration(seconds: 8));
        } catch (_) {
          if (identical(wire, _wire)) await _disconnect();
          rethrow;
        }
      },
    );
  }

  String _send(String type, [Map<String, Object?> payload = const {}]) {
    final id = 'omni_${_connection}_${++_seq}';
    _wire?.send(jsonEncode({'type': type, 'event_id': id, ...payload}));
    return id;
  }

  void _lost(LiveTransport wire) {
    if (_closed || !identical(wire, _wire)) return;
    if (!_ready) {
      _failHandshake('教练连接关闭');
      return;
    }
    _ready = false;
    _events.add(const Disconnected('教练连接关闭'));
  }

  void _failHandshake(String message) {
    final h = _handshake;
    if (h != null && !h.isCompleted) h.completeError(StateError(message));
  }

  void _receive(Map m) {
    switch (m['type']) {
      case 'session.created':
        if (m['session']?['model'] != coachRealtimeModel) {
          _failHandshake('教练网关模型不匹配');
          return;
        }
        _send('session.update', {
          'session': {
            'modalities': _manual ? ['text'] : ['text', 'audio'],
            'audio': {
              'output': {'voice': coachRealtimeVoice},
            },
            'turn_detection': _manual ? null : {'type': 'semantic_vad'},
            'instructions': _system,
            'tools': [
              for (final t in _tools)
                {
                  'type': 'function',
                  'name': t.name,
                  'description': t.description,
                  'parameters': t.parameters,
                },
              if (scene == CoachVoiceScene.training)
                {
                  'type': 'function',
                  'name': 'keep_watching',
                  'description': '做组时已经看到动作，当前没有需要补充的指导。选择此工具就继续安静观察。',
                  'parameters': {'type': 'object', 'properties': {}},
                },
            ],
          },
        });
      case 'session.updated':
        final config = m['session'];
        final voice = config?['audio']?['output']?['voice'] ?? config?['voice'];
        if (config?['model'] != coachRealtimeModel ||
            voice != coachRealtimeVoice) {
          _failHandshake('教练会话确认的模型或音色不匹配');
          if (_ready && _wire != null) _lost(_wire!);
          return;
        }
        _ready = true;
        if (_handshake?.isCompleted == false) _handshake!.complete();
        linaLog(scene.name, '会话已确认 $coachRealtimeModel / $voice');
      case 'error':
        final error = m['error'];
        if (!_ready || _handshake?.isCompleted == false) {
          _failHandshake('${error?['message']}');
          return;
        }
        if (_manual) _events.add(const CoachReplyFailed('request'));
        linaLog(scene.name, 'Omni 请求错误 ${error?['code']} ${error?['message']}');
        if (_requestEvent != null && error?['event_id'] == _requestEvent) {
          _requestTimeout?.cancel();
          _requested = null;
          _requestEvent = null;
          _drain();
        }
      case 'input_audio_buffer.speech_started':
        _userSpeaking = true;
        if (_requested?.motion == true) _cancelOnCreate = true;
        if (_queued?.motion == true) _queued = null;
        // Semantic VAD owns barge-in at the gateway.
        if (_rid != null || _playUntil > _clock.elapsedMilliseconds) {
          _discard = true;
          _flush();
        }
        _events.add(UserSpeechStart(itemId: m['item_id'] as String?));
      case 'input_audio_buffer.speech_stopped':
        // The gateway creates the user's response after this event.
        _userSpeaking = m['reason'] != 'turn_invalid';
        if (!_userSpeaking) _drain();
      case 'conversation.item.input_audio_transcription.completed':
        final transcript = m['transcript'];
        if (transcript is String && transcript.isNotEmpty) {
          _events.add(
            UserTranscript(transcript, itemId: m['item_id'] as String?),
          );
        }
      case 'response.created':
        final id = m['response']?['id'];
        if (id is! String) return;
        _requestTimeout?.cancel();
        _requestEvent = null;
        _rid = id;
        _responseHadTools = false;
        _activeTurn = _requested;
        _requested = null;
        _audioBytes = 0;
        _text = '';
        _discard =
            _cancelOnCreate ||
            _activeTurn?.expired == true ||
            (_mode == ListenMode.muted && _activeTurn == null);
        _cancelSent = false;
        _cancelOnCreate = false;
        _userSpeaking = false;
        if (_discard) _cancelActive();
      case 'response.text.delta':
      case 'response.audio_transcript.delta':
        if (m['response_id'] != _rid || _discard || m['delta'] is! String) {
          return;
        }
        _text += m['delta'] as String;
        if (_leaks.check(_text) case final String kind) {
          _events.add(LeakDetected(kind, _rid!));
          cancelCurrentResponse();
        } else if (_manual) {
          onChatText?.call(_text);
        }
      case 'response.audio_transcript.done':
      case 'response.text.done':
        if (m['response_id'] == _rid && !_discard && _text.isEmpty) {
          _text = (m['transcript'] ?? m['text']) as String? ?? '';
        }
      case 'response.audio.delta':
        if (m['response_id'] != _rid || _rid == null || _discard) return;
        if (_manual && !_chatAudio) return;
        if (_muted && _activeTurn?.priority != ObservationPriority.safety) {
          return;
        }
        if (_audioBytes == 0 && _activeTurn?.expired == true) {
          _cancelActive();
          return;
        }
        final chunk = m['delta'];
        if (chunk is! String) return;
        final Uint8List pcm;
        try {
          pcm = base64Decode(chunk);
        } on FormatException {
          return;
        }
        if (pcm.isEmpty || pcm.length.isOdd) return;
        audioSink.write(pcm);
        _playbackTurn = _activeTurn;
        _playUntil =
            math.max(_clock.elapsedMilliseconds, _playUntil) +
            (pcm.length / 48).ceil();
        if (_audioBytes == 0) {
          if (scene == CoachVoiceScene.call) {
            _callAudioEnd?.cancel();
            _playingCallId = _rid;
          }
          _activeTurn?.onStart?.call(_rid!);
          _events.add(CoachAudioStart(_rid!));
        }
        _audioBytes += pcm.length;
      case 'response.function_call_arguments.done':
        _tool(m);
      case 'response.done':
        final response = m['response'];
        if (_rid == null || response?['id'] != _rid) return;
        if (!_discard && response?['status'] == 'completed') {
          if (_text.isNotEmpty) _events.add(CoachTranscript(_rid!, _text));
          if (!_manual || !_responseHadTools) {
            if (_audioBytes > 0 || _text.isNotEmpty) {
              _events.add(CoachReplyComplete(_rid!, _text, _audioBytes ~/ 48));
            } else if (_manual) {
              _events.add(CoachReplyFailed(_rid!));
            }
          }
        } else if (!_discard && (_manual || response?['status'] == 'failed')) {
          _events.add(CoachReplyFailed(_rid!));
        }
        if (_audioBytes > 0 && !_discard) {
          if (scene == CoachVoiceScene.call) {
            // The gateway can finish generating seconds before the last words play.
            final left = math.max(0, _playUntil - _clock.elapsedMilliseconds);
            _callAudioEnd = Timer(Duration(milliseconds: left), _endCallAudio);
          } else {
            _events.add(CoachAudioEnd(_rid!));
          }
        }
        _rid = null;
        _activeTurn = null;
        _audioBytes = 0;
        _text = '';
        _drain();
    }
  }

  void _tool(Map m) {
    final id = m['call_id'], name = m['name'];
    if (id is! String ||
        name is! String ||
        m['response_id'] != _rid ||
        _discard ||
        !_seenCalls.add(id)) {
      return;
    }
    if (_seenCalls.length > 128) _seenCalls.remove(_seenCalls.first);
    _responseHadTools = true;
    _calls[id] = name;
    if (name == 'keep_watching') {
      sendToolResult(id, {'observing': true}, respond: false);
      return;
    }
    // Changes of pose cannot authorize workout controls.
    if (_activeTurn?.motion == true) {
      sendToolResult(id, {'ok': false}, respond: false);
      return;
    }
    Object? args = m['arguments'];
    if (args is String) {
      try {
        args = jsonDecode(args);
      } on FormatException {
        args = null;
      }
    }
    if (args is! Map) {
      sendToolResult(id, {'ok': false}, respond: false);
      return;
    }
    _events.add(
      ToolCallEvent(
        ToolCall(
          callId: id,
          name: name,
          arguments: Map<String, Object?>.from(args),
        ),
      ),
    );
  }

  @override
  void sendToolResult(
    String id,
    Map<String, Object?> result, {
    bool respond = true,
  }) {
    if (_calls.remove(id) == null || !_ready) return;
    _send('conversation.item.create', {
      'item': {
        'type': 'function_call_output',
        'call_id': id,
        'output': jsonEncode(result),
      },
    });
    if (!respond || (_manual && _calls.isNotEmpty)) return;
    final countdown = id == _readyCall;
    _queue(
      _Turn(
        countdown ? '${result['next']}' : '依据刚才执行的工具结果，接着回应用户。',
        ObservationPriority.high,
        onStart: countdown ? _countdownStarted : null,
        expires: countdown ? _countdownExpires : null,
      ),
    );
    if (countdown) {
      _readyCall = null;
      _countdownStarted = null;
      _countdownExpires = null;
    }
  }

  Future<void> setChatOutput({required bool audio}) async {
    if (!_manual || !_ready) throw StateError('对话连接尚未就绪');
    if (_chatAudio == audio) return;
    final ack = _handshake = Completer<void>();
    _send('session.update', {
      'session': {
        'modalities': audio ? ['text', 'audio'] : ['text'],
      },
    });
    await ack.future.timeout(const Duration(seconds: 4));
    _chatAudio = audio;
  }

  void submitChatText(String text) {
    if (!_manual || !_ready) throw StateError('对话连接尚未就绪');
    _send('conversation.item.create', {
      'item': {
        'type': 'message',
        'role': 'user',
        'content': [
          {'type': 'input_text', 'text': text},
        ],
      },
    });
    _queue(_Turn('', ObservationPriority.normal));
  }

  void commitChatAudio() {
    if (!_manual || !_ready) throw StateError('对话连接尚未就绪');
    _send('input_audio_buffer.commit');
    _queue(_Turn('', ObservationPriority.normal));
  }

  void _fact(String text) {
    _send('conversation.item.create', {
      'item': {
        'type': 'message',
        'role': 'system',
        'content': [
          {'type': 'input_text', 'text': text},
        ],
      },
    });
  }

  /// Sensor progress is context even while the coach speaks. Meaningful
  /// changes (including normal movement) offer one decision, with backpressure.
  bool get acceptsMotion => _ready && _mode == ListenMode.full && !_closed;

  void appendMotion(String progress, {String? change, bool confirmed = false}) {
    if (!acceptsMotion) return;
    _fact('动作传感器：$progress');
    if (change != null) {
      _queue(
        _Turn(
          '现场动作：$change。你在旁边带这一组。需要当下指导就直接用自己的一句中文指引；'
          '觉得无需开口就调用 keep_watching。',
          confirmed ? ObservationPriority.coaching : ObservationPriority.normal,
          motion: true,
          expires: DateTime.now().add(const Duration(milliseconds: 2000)),
        ),
      );
    }
  }

  @override
  void stageSetProgress(String fact) => sendObservation(fact, respond: false);
  @override
  void sendObservation(
    String text, {
    required bool respond,
    bool fromPage = false,
    ObservationPriority priority = ObservationPriority.normal,
    int? maxOutputTokens,
    DateTime? expiresAt,
    void Function(String id)? onPlaybackStart,
  }) {
    if (!_ready || _closed || text.isEmpty) return;
    if (!respond) {
      _fact(text);
      return;
    }
    if (priority == ObservationPriority.safety) cancelCurrentResponse();
    _queue(_Turn(text, priority, expires: expiresAt, onStart: onPlaybackStart));
  }

  void _queue(_Turn turn) {
    if (!_ready || turn.expired) return;
    if (_queued == null ||
        _queued!.expired ||
        turn.priority.index <= _queued!.priority.index) {
      _queued = turn;
    }
    _drain();
  }

  void _drain() {
    if (!_ready ||
        _closed ||
        _rid != null ||
        _requested != null ||
        (_manual && _calls.isNotEmpty) ||
        _userSpeaking) {
      return;
    }
    final turn = _queued;
    if (turn == null) return;
    if (turn.expired) {
      _queued = null;
      return;
    }
    final delay = _playUntil - _clock.elapsedMilliseconds;
    if (turn.motion && delay > 0) {
      _wake?.cancel();
      _wake = Timer(Duration(milliseconds: delay), _drain);
      return;
    }
    _queued = null;
    _requested = turn;
    _cancelOnCreate = false;
    _requestEvent = _send('response.create', {
      'response': {if (turn.text.isNotEmpty) 'instructions': turn.text},
    });
    _requestTimeout?.cancel();
    _requestTimeout = Timer(const Duration(seconds: 8), () {
      if (_requested == null || _wire == null) return;
      _lost(
        _wire!,
      ); // A late response must never be assigned to a different turn.
    });
  }

  @override
  void pushMicAudio(Uint8List pcm16) {
    if (!_ready ||
        _mode == ListenMode.muted ||
        pcm16.isEmpty ||
        pcm16.length.isOdd) {
      return;
    }
    final echo =
        scene == CoachVoiceScene.training &&
        currentAudioRoute == AudioOutputRoute.speaker &&
        _playUntil > 0 &&
        _clock.elapsedMilliseconds < _playUntil + 180;
    _send('input_audio_buffer.append', {
      'audio': base64Encode(echo ? Uint8List(pcm16.length) : pcm16),
    });
  }

  void _endCallAudio() {
    _callAudioEnd?.cancel();
    final id = _playingCallId;
    _playingCallId = null;
    if (id != null && !_closed) _events.add(CoachAudioEnd(id));
  }

  void _flush() {
    _endCallAudio();
    _playUntil = 0;
    _playbackTurn = null;
    unawaited(audioSink.flush());
  }

  void _cancelActive() {
    _discard = true;
    if (_rid != null && !_cancelSent) {
      _cancelSent = true;
      _send('response.cancel');
    }
  }

  @override
  void cancelCurrentResponse() {
    _queued = null;
    _wake?.cancel();
    if (_requested != null) _cancelOnCreate = true;
    _cancelActive();
    _flush();
  }

  @override
  void discardTrainingCues() {
    if (_queued?.motion == true) _queued = null;
    if (_requested?.motion == true) _cancelOnCreate = true;
    if (_activeTurn?.motion == true) {
      _cancelActive();
    }
    if (_playbackTurn?.motion == true) _flush();
  }

  @override
  void discardStageSpeech() {
    if (_activeTurn?.priority != ObservationPriority.safety &&
        _requested?.priority != ObservationPriority.safety) {
      cancelCurrentResponse();
    }
  }

  @override
  void setListenMode(ListenMode mode) {
    _mode = mode;
    if (_atReadyQuestion && mode != ListenMode.full) {
      _atReadyQuestion = false;
      if (_ready) _fact('刚才那轮准备确认已经结束，以当前训练阶段为准。');
    }
    if (mode != ListenMode.full) discardTrainingCues();
    if (mode == ListenMode.muted) _userSpeaking = false;
  }

  void setOutputMuted(bool value) {
    _muted = value;
    if (value && _activeTurn?.priority != ObservationPriority.safety) _flush();
  }

  @override
  Future<void> rollover(String systemPrompt) async {
    if (!_ready) {
      await _open(systemPrompt);
      return;
    }
    _system = systemPrompt;
    final ack = _handshake = Completer<void>();
    _send('session.update', {
      'session': {'instructions': systemPrompt},
    });
    await ack.future.timeout(const Duration(seconds: 3));
  }

  Future<void> _disconnect() async {
    _ready = false;
    _wake?.cancel();
    _requestTimeout?.cancel();
    _calls.clear();
    _seenCalls.clear();
    _queued = _requested = _activeTurn = null;
    _requestEvent = _rid = _readyCall = null;
    _userSpeaking = _cancelOnCreate = false;
    _countdownStarted = null;
    final sub = _sub, wire = _wire;
    _sub = null;
    _wire = null;
    await sub?.cancel();
    await wire?.close();
    _flush();
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _connection++;
    await _disconnect();
    if (audioSink case final PcmPlayerSink pcm) await pcm.dispose();
    await _events.close();
  }
}
