import '../../utils/lina_log.dart';
import 'dart:async';
import 'dart:math' as math;
import 'dart:convert';
import 'dart:typed_data';

import 'audio_sink.dart';
import 'latency_log.dart';
import 'leak_detector.dart';
import 'realtime_bridge.dart';
import 'realtime_transport.dart';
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

/// 千问双工桥接实现。
///
/// 注意：`response.cancel`、工具调用相关事件名（`response.function_call_arguments.done`、
/// `function_call_output`）按 OpenAI 兼容约定编写，M0 尚未对 flash 实测，
/// 实测后如有出入只改本文件。
class QwenRealtimeBridge implements RealtimeBridge {
  QwenRealtimeBridge({
    required this.transportFactory,
    required this.audioSink,
    this.serverVad = false,
    this.halfDuplex = halfDuplexDefault,
    this.echoTail = const Duration(milliseconds: 400),
    this.voice = coachVoiceDefault,
    this.cancelWait = const Duration(milliseconds: 1500),
    LeakDetector? leakDetector,
    LatencyLog? latencyLog,
    int Function()? nowMs,
  }) : _leak = leakDetector ?? LeakDetector(),
       latency = latencyLog ?? LatencyLog(),
       _nowMs = nowMs ?? _defaultClock();

  final TransportFactory transportFactory;

  /// 取消旧回复后，等它的 response.done 最多这么久；还没等到就当它已经结束，发下一条。
  final Duration cancelWait;

  /// Lina 的音色（服务端的音色名）。为空时用服务端默认音色，这是现在的做法。
  ///
  /// 真机实测：qwen-audio-3.1-realtime-flash 不认千问 Omni 音色表里的 Tina，服务端回
  /// “Unsupported voice”，它支持的是 longanlingxin 这一类（龙安系列，完整列表在那条报错
  /// 里）。所以默认不指定，用服务端自己的声音。要换音色，构建时加
  /// `--dart-define=LINA_COACH_VOICE=<音色名>`，音色名要用服务端报错里列出的那些，
  /// 写错了会话配置会被拒绝，教练就没有声音。
  final String voice;

  static const coachVoiceDefault = String.fromEnvironment('LINA_COACH_VOICE');

  /// 服务端拒绝过这个音色：之后的会话（含重连）都不再带它。
  /// 默认不指定音色，只有手动指定了别的音色名才会用到。
  bool _voiceRejected = false;

  /// 当前连接的会话配置有没有被服务端确认（收到 session.updated）。
  bool _sessionConfirmed = false;

  bool get _sendVoice =>
      voice.isNotEmpty && voice != 'default' && !_voiceRejected;

  /// 是否让服务端检测“用户说完了”并自动回复。
  /// - false（训练页）：开口时机由编排器显式触发，服务端不自动回复。
  /// - true（电话）：自然对话，用户说完服务端自动回答，也能收到“用户开始说话”。
  final bool serverVad;

  /// Lina 的声音还在播时不收音（只对通话生效）。
  ///
  /// 真机实测（三星 S938，外放）：录音和播放都走了语音通话通道、系统回声消除已开，
  /// 她每句话开头仍有一截漏进麦克风，被当成用户说话，把她自己打断
  /// （“好嘞，我记下了”被听成用户说的）。所以外放时打开，听筒时关闭
  /// （听筒声音小、离麦克风远，用户可以随时打断她）。通话页随外放按钮切换。
  bool halfDuplex;

  static const halfDuplexDefault = bool.fromEnvironment('LINA_HALF_DUPLEX');

  /// 半双工时，Lina 播完以后再等这么久才重新收音（扬声器余音、房间混响）。
  final Duration echoTail;

  /// 用户按了「教练静音」：模型照常运行，只是不出声（计数和纠错不受影响）。
  /// 安全提醒除外，仍然播放。
  bool outputMuted = false;

  /// 设置静音。静音时停掉正在播的那一句，但安全提醒正在说时不打断它，
  /// 否则按一下静音就把「先停下休息」这类话掐掉。
  void setOutputMuted(bool muted) {
    outputMuted = muted;
    if (!muted) return;
    if (_slot.active?.priority == ObservationPriority.safety) return;
    unawaited(audioSink.flush().catchError((Object _) {}));
  }

  final AudioSink audioSink;
  final LatencyLog latency;
  final LeakDetector _leak;
  final int Function() _nowMs;

  final _events = StreamController<BridgeEvent>.broadcast();
  final _slot = VoiceSlot();
  final _transcript = StringBuffer();

  RealtimeTransport? _transport;
  StreamSubscription<String>? _sub;
  ListenMode _mode = ListenMode.full;
  List<ToolDef> _tools = const [];
  String _prompt = '';
  int _nextId = 0;
  bool _leaked = false;
  bool _firstAudioSeen = false;
  LatencyRecord? _record;

  String get _area => serverVad ? 'call' : 'train';

  static int Function() _defaultClock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsedMilliseconds;
  }

  @override
  Stream<BridgeEvent> get events => _events.stream;

  @override
  Future<void> connect({
    required String systemPrompt,
    required List<ToolDef> tools,
  }) async {
    _prompt = systemPrompt;
    _tools = tools;
    await _open();
  }

  Future<void> _open() async => _attach(await transportFactory());

  void _attach(RealtimeTransport transport) {
    // 新连接从干净状态开始。断线时正在说的那句永远等不到 response.done，
    // 不清掉的话发声槽一直被占着：如果那是一句安全回复，之后重连衔接、
    // 回答用户、报数全会被当成低优先级丢掉。静音状态属于用户的选择，不在这里重置。
    _slot.clear();
    _sessionConfirmed = false;
    _responseInProgress = false;
    _toolReplyPending = false;
    _clearPendingReply();
    _createInFlight = false;
    _transportAlive = true;
    _leakRetried = false;
    _transcript.clear();
    _leaked = false;
    _record = null;
    _firstAudioSeen = false;
    _speechStartMs = null;
    _lastLoudMs = null;
    _bufferSinceMs = null;
    _peakLevel = 0;
    _loudFrames = 0;
    _heldWhileLoud.clear();
    _audioEndTimer?.cancel();
    _transport = transport;
    linaLog(_area, '已建立连接');
    _sub = transport.messages.listen(
      _onMessage,
      onError: (Object e) {
        linaLog(_area, '连接出错：$e');
        _markDisconnected('$e');
      },
      onDone: () {
        linaLog(_area, '连接关闭');
        _markDisconnected('closed');
      },
    );
    _send({'type': 'session.update', 'session': _sessionConfig()});
  }

  Map<String, Object?> _sessionConfig() => {
    'modalities': ['audio', 'text'],
    if (_sendVoice) 'voice': voice,
    'instructions': _prompt,
    // 训练页关闭服务端 VAD：开口时机由编排器显式触发。电话打开，自然对话。
    'turn_detection': serverVad
        ? {'type': 'server_vad', 'threshold': 0.5, 'silence_duration_ms': 600}
        : null,
    'input_audio_transcription': {'language': 'zh'},
    if (_tools.isNotEmpty)
      'tools': [
        for (final t in _tools)
          {
            'type': 'function',
            'name': t.name,
            'description': t.description,
            'parameters': t.parameters,
          },
      ],
  };

  /// 当前连接还能写。断开（对端关闭、出错、写失败）后为 false，之后的发送直接丢弃。
  bool _transportAlive = false;

  /// 通知上层断线，同一条连接只通知一次。
  void _markDisconnected(String reason) {
    if (!_transportAlive) return;
    _transportAlive = false;
    if (!_events.isClosed) _events.add(Disconnected(reason));
  }

  void _send(Map<String, Object?> event) {
    final transport = _transport;
    if (transport == null || !_transportAlive) return;
    try {
      transport.send(jsonEncode(event));
    } catch (e) {
      // 通道已经关了：不往外抛（麦克风每 100ms 调一次），走统一的断线处理。
      linaLog(_area, '发送失败：$e');
      _markDisconnected('send failed: $e');
    }
  }

  @override
  void sendObservation(
    String text, {
    required bool respond,
    ObservationPriority priority = ObservationPriority.normal,
    int? maxOutputTokens,
    DateTime? expiresAt,
  }) {
    final id = ++_nextId;
    final t1 = _nowMs();

    // 观察一律作为上下文写入会话。
    _send({
      'type': 'conversation.item.create',
      'item': {
        'type': 'message',
        'role': 'user',
        'content': [
          {'type': 'input_text', 'text': _asContext(text)},
        ],
      },
    });
    if (!respond) return;

    // 补发的回复正等着取消的那条结束：这时槽是空的，平常的回合（报数）拿到槽会
    // 在服务端还有回复时再 create，两条撞车，补发的那条（回他的话）就丢了。只进上下文。
    if (_toolReplyPending && priority == ObservationPriority.normal) {
      latency.start(id, 'dropped', t0: t1)
        ..t1 = t1
        ..expired = true;
      return;
    }

    // 等着补发的是安全回复：低一级的请求不能顶掉它。
    if (_toolReplyPending && priority.index > _pendingReplyPriority.index) {
      latency.start(id, 'dropped', t0: t1)
        ..t1 = t1
        ..expired = true;
      return;
    }

    final request = SlotRequest(
      id: id,
      priority: priority,
      createdAt: DateTime.now(),
      expiresAt: expiresAt,
    );
    // 服务端发音频比实时快几十倍，上一句生成完了，手机上可能还在播。平常的回合在这时
    // 再 create，新的话会接在旧话后面，第 5 下的话到第 7 下才播出来。只进上下文。
    if (priority == ObservationPriority.normal && _nowMs() < _playingUntilMs) {
      latency.start(id, 'dropped', t0: t1)
        ..t1 = t1
        ..expired = true;
      return;
    }
    if (!_slot.canPreempt(request)) {
      // 安全语音正在说，报数不打断，直接作废。
      latency.start(id, 'dropped', t0: t1)
        ..t1 = t1
        ..expired = true;
      return;
    }
    final replaced = _slot.acquire(request);
    if (replaced != null) {
      cancelCurrentResponse();
    }
    _activeMaxTokens = maxOutputTokens;
    if (priority != ObservationPriority.normal) {
      // 一条新的、要回答的请求自己会带着上下文回答：等着补发的那条不用了，
      // 并且这一轮的泄露补发机会重新算（休息提醒、收尾这类回合之间没有用户转写）。
      _toolReplyPending = false;
      _clearPendingReply();
      _leakRetried = false;
    }
    if (_responseBusy) {
      // 服务端上一条回复还没结束（刚取消的也要等它的 response.done）：现在再 create
      // 会报 “Cannot create response while another response is in progress”，新的这条就丢了。
      // 槽先空出来（和泄露补发一致），等结束后用 _startToolReply 发；安全回复照样优先，
      // 取消已经发出，通常几百毫秒内就结束，超过 [cancelWait] 就不再等。
      _slot.release(id);
      _toolReplyPending = true;
      _pendingReplyPriority = priority;
      _pendingReplyMaxTokens = maxOutputTokens;
      _pendingReplyExpiresAt = expiresAt;
      _armPendingTimeout();
      return;
    }

    _record = latency.start(id, priority.name, t0: t1)
      ..t1 = t1
      ..t2 = _nowMs();
    _firstAudioSeen = false;
    _responseCreatedForSlot = false;
    _transcript.clear();
    _leaked = false;
    _sendCreate(maxOutputTokens);
  }

  void _sendCreate(int? maxOutputTokens) {
    _createInFlight = true;
    _send({
      'type': 'response.create',
      if (maxOutputTokens != null)
        'response': {'max_output_tokens': maxOutputTokens},
    });
  }

  @override
  void cancelCurrentResponse() {
    // 服务端没有进行中的回复时发 cancel 只会换回一条报错，而那条报错迟到后
    // 会被误当成新请求被拒绝。
    if (_responseBusy) _send({'type': 'response.cancel'});
    unawaited(audioSink.flush());
    _playingUntilMs = 0; // 播放已经清空，立刻恢复收音
    final rec = _record;
    if (rec != null && rec.t4 == null) rec.cancelled = true;
  }

  @override
  void setListenMode(ListenMode mode) {
    _mode = mode;
  }

  // ── 通话防回声 ────────────────────────────────────────
  //
  // 真机实测（三星 S938，外放）：Lina 一开口，0.1 到 1 秒内服务端就报“用户开口”，
  // 转写出来正是 Lina 自己的话（“喂，木青，是我，李娜”）。系统回声消除在这台机器上
  // 没有消掉扬声器的声音，于是她把自己打断、再回答自己，反复说同一句。
  //
  // 千问实时接口没有服务端回声消除或降噪参数（官方 session.update 参数表），
  // 所以在客户端处理。首选方案是系统回声消除：录音和播放都走语音通话通道
  // （RecordMicInput、PcmPlayerSink 的 voiceCommunication）。[halfDuplex] 是备用方案：
  // Lina 的声音还在播（含播完后 [echoTail]），麦克风不往服务端送。

  /// 已经交给播放器、按实时速度估算还没播完的音频，播完的时刻。
  int _playingUntilMs = 0;

  bool get _coachAudible =>
      halfDuplex &&
      serverVad &&
      _playingUntilMs > 0 &&
      _nowMs() < _playingUntilMs + echoTail.inMilliseconds;

  void _notePlayed(int bytes) {
    // 24kHz、16 位、单声道：每毫秒 48 字节。服务端发得比实时快几十倍，
    // 所以按“上一段还没播完就接在后面”累加。
    final now = _nowMs();
    final start = _playingUntilMs > now ? _playingUntilMs : now;
    _playingUntilMs = start + bytes ~/ 48;
  }

  /// 她说话期间，麦克风音量连续超过这个值（PCM16 有效值）这么多帧，才算他在插话。
  /// 她的回声在外放时一般在 200 到 1500 之间（三星 S938 实测后再调）；人对着手机说话
  /// 通常在 2000 以上。
  static const bargeInLevel = 2500;
  static const bargeInFrames = 3;

  int _loudFrames = 0;
  final List<Uint8List> _heldWhileLoud = [];
  int _levelLogAt = 0;

  /// 一段 PCM16 的有效值（音量）。
  static int levelOf(Uint8List pcm16) {
    final d = ByteData.sublistView(pcm16);
    final n = pcm16.length ~/ 2;
    if (n == 0) return 0;
    var sum = 0.0;
    for (var i = 0; i < n; i++) {
      final v = d.getInt16(i * 2, Endian.little);
      sum += v * v;
    }
    return math.sqrt(sum / n).round();
  }

  // ── 训练页：听用户说话 ────────────────────────────────
  //
  // 训练页关了服务端 VAD（开口时机由编排器控制），音频只追加不提交，服务端就
  // 永远不转写，教练听不到他说的任何话：问问题、说“暂停”、甚至说“疼”都没反应。
  // 这里用音量在本地判断他说了一句话（响了一阵、又安静 0.6 秒），提交给服务端
  // 转写，转写结果走 UserTranscript，由教练会话决定怎么回应。

  /// 训练页认为他在说话的音量（PCM16 有效值）。环境噪音、器械声一般低于这个值。
  static const speechLevel = 1200;

  /// 说话至少这么长才算一句（过滤器械碰撞这类短促的响声）。
  /// 一个字（比如「疼」）常常只有 300 毫秒左右，所以不能设得太高。
  static const minUtteranceMs = 250;

  /// 安静这么久算说完。
  static const endSilenceMs = 600;

  int? _speechStartMs;
  int? _lastLoudMs;

  /// 这一段说话里最大的音量，只用于校准日志。
  int _peakLevel = 0;

  /// 服务端的收音缓冲超过 30 秒不提交就会报错。安静时没人说话、不会提交，
  /// 缓冲一直涨：真机上连续报错几十次。安静超过这么久就清空一次。
  static const idleClearMs = 10000;
  int? _bufferSinceMs;

  void _trackUtterance(Uint8List pcm16) {
    if (serverVad) return; // 通话：服务端自己判断
    final now = _nowMs();
    final level = levelOf(pcm16);
    final loud = level >= speechLevel;
    if (loud) {
      // 时间戳是这一片音频到达的时刻，也就是它的结尾。开头要往前推一片的长度，
      // 否则说话时长会少算一片：100 毫秒一片时，300 毫秒的一个字只算 200。
      // 16 kHz、16 位、单声道，每毫秒 32 字节。
      _speechStartMs ??= now - pcm16.length ~/ 32;
      _lastLoudMs = now;
      if (level > _peakLevel) _peakLevel = level;
      return;
    }
    final start = _speechStartMs;
    final last = _lastLoudMs;
    if (start == null || last == null) return;
    if (now - last < endSilenceMs) return;
    _speechStartMs = null;
    _lastLoudMs = null;
    _bufferSinceMs = null; // 提交或清空后缓冲从头算
    final peak = _peakLevel;
    _peakLevel = 0;
    // 只记数字用来在真机上校准阈值：时长、峰值音量、每片长度。不记音频和文字。
    final chunkMs = pcm16.length ~/ 32;
    if (last - start < minUtteranceMs) {
      linaLog(_area, '一声响动，不算说话（${last - start}ms，峰值 $peak，每片 ${chunkMs}ms）');
      _send({'type': 'input_audio_buffer.clear'}); // 一声响动，不是说话
      return;
    }
    linaLog(_area, '他说了一句话（${last - start}ms，峰值 $peak，每片 ${chunkMs}ms），提交转写');
    _send({'type': 'input_audio_buffer.commit'});
  }

  @override
  void pushMicAudio(Uint8List pcm16) {
    if (_mode == ListenMode.muted) return;
    if (_coachAudible) {
      // 她在说话：回声不往服务端送；但他明显大声、连续说了几帧，算插话。
      final level = levelOf(pcm16);
      final now = _nowMs();
      if (now - _levelLogAt > 1000) {
        _levelLogAt = now;
        linaLog(_area, '她说话时麦克风音量 $level（插话门槛 $bargeInLevel）');
      }
      if (level >= bargeInLevel) {
        _loudFrames++;
        _heldWhileLoud.add(pcm16);
        if (_loudFrames >= bargeInFrames) {
          linaLog(_area, '他大声插话（音量 $level），停下教练');
          final held = [..._heldWhileLoud];
          _loudFrames = 0;
          _heldWhileLoud.clear();
          _interruptForUser();
          // 先把这几帧补发出去，服务端才能听到他开头那几个字。
          for (final b in held) {
            _send({
              'type': 'input_audio_buffer.append',
              'audio': base64Encode(b),
            });
          }
        }
      } else {
        _loudFrames = 0;
        _heldWhileLoud.clear();
      }
      return;
    }
    final now = _nowMs();
    if (!serverVad && _speechStartMs == null) {
      final since = _bufferSinceMs ??= now;
      if (now - since >= idleClearMs) {
        _bufferSinceMs = now;
        _send({'type': 'input_audio_buffer.clear'});
      }
    }
    _send({'type': 'input_audio_buffer.append', 'audio': base64Encode(pcm16)});
    _trackUtterance(pcm16);
  }

  @override
  void sendToolResult(
    String callId,
    Map<String, Object?> result, {
    bool respond = true,
  }) {
    _send({
      'type': 'conversation.item.create',
      'item': {
        'type': 'function_call_output',
        'call_id': callId,
        'output': jsonEncode(result),
      },
    });
    if (!respond) return;
    // 实测：调用工具的那条回复这时还没结束（response.done 在后面），马上再发
    // response.create，服务端会报 “Cannot create response while another response is in
    // progress”，这次回复就丢了，发声槽还被占着。等那条回复结束再发。
    if (_responseBusy) {
      _toolReplyPending = true;
      _armPendingTimeout();
      return;
    }
    _startToolReply();
  }

  /// 有一条回复正在服务端生成（收到 response.created、还没收到 response.done）。
  bool _responseInProgress = false;

  /// response.create 已发出，还没等到 response.created 或报错。
  bool _createInFlight = false;

  bool get _responseBusy => _responseInProgress || _createInFlight;

  /// 占着槽的这条请求，服务端有没有开始生成（收到过 response.created）。
  /// 没有的话，收到 error 就说明它被拒绝了。
  bool _responseCreatedForSlot = false;

  /// 工具结果已经交给了服务端，等当前回复结束后再让教练说一句。
  bool _toolReplyPending = false;

  /// 观察写进会话历史时去掉方括号标记。
  ///
  /// 真机：历史里每一条用户轮都以“[观察]”开头，模型开口就接着念“[观察]”“[工具]”，
  /// 被泄露检测拦掉，用户的话没人回。标记只是我们代码里区分事实和回合的记号，
  /// 模型不需要看到方括号。
  static String _asContext(String text) =>
      text.replaceAll('[观察] ', '').replaceAll('[需要回应] ', '你的回合：');

  /// 这句用户的话已经因为泄露被拦过一次并补发过回复，不再补第二次，免得循环。
  bool _leakRetried = false;

  /// 当前占着槽的请求的输出上限，泄露补发时沿用。
  int? _activeMaxTokens;

  /// 补发回复沿用被拦那条的优先级和长度上限：安全回复补发后还是安全回复，
  /// 收尾和休息提醒补发后仍然很短。
  ObservationPriority _pendingReplyPriority = ObservationPriority.high;
  int? _pendingReplyMaxTokens;
  DateTime? _pendingReplyExpiresAt;
  Timer? _pendingTimer;

  void _clearPendingReply() {
    _pendingTimer?.cancel();
    _pendingTimer = null;
    _pendingReplyPriority = ObservationPriority.high;
    _pendingReplyMaxTokens = null;
    _pendingReplyExpiresAt = null;
  }

  /// 等旧回复结束的时间上限：response.done 一直不来（连接卡住）就当它已经结束，
  /// 不能让安全提醒永远发不出去。
  void _armPendingTimeout() {
    _pendingTimer?.cancel();
    _pendingTimer = Timer(cancelWait, () {
      _pendingTimer = null;
      if (!_toolReplyPending) return;
      linaLog(_area, '旧回复迟迟没有结束，不再等');
      _responseInProgress = false;
      _createInFlight = false;
      _flushPendingReply();
    });
  }

  /// 等着补发的回复：旧回复结束了，现在发。
  void _flushPendingReply() {
    if (!_toolReplyPending) return;
    _toolReplyPending = false;
    final priority = _pendingReplyPriority;
    final tokens = _pendingReplyMaxTokens;
    final expiresAt = _pendingReplyExpiresAt;
    _clearPendingReply();
    _startToolReply(
      priority: priority,
      maxOutputTokens: tokens,
      expiresAt: expiresAt,
    );
  }

  void _startToolReply({
    ObservationPriority priority = ObservationPriority.high,
    int? maxOutputTokens,
    DateTime? expiresAt,
  }) {
    // 实测：回传工具结果后模型不会自己开口，必须再触发一次生成。
    final id = ++_nextId;
    final request = SlotRequest(
      id: id,
      priority: priority,
      createdAt: DateTime.now(),
      expiresAt: expiresAt,
    );
    // 槽里是更高优先级的请求（安全提醒正在说）：不能顶掉它。
    if (!_slot.canPreempt(request)) {
      linaLog(_area, '发声槽被更高优先级占着，这条补发的回复作废');
      return;
    }
    _activeMaxTokens = maxOutputTokens;
    _slot.acquire(request);
    _record = latency.start(id, 'tool_result', t0: _nowMs())
      ..t1 = _nowMs()
      ..t2 = _nowMs();
    _firstAudioSeen = false;
    _responseCreatedForSlot = false;
    _transcript.clear();
    _leaked = false;
    _sendCreate(maxOutputTokens);
  }

  void _onMessage(String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (decoded is! Map) return;
    final type = '${decoded['type']}';
    final rid = '${decoded['response_id'] ?? _slot.active?.id ?? ''}';

    switch (type) {
      case 'error':
        // 服务端拒绝了请求（参数错、凭证错、超限）。之前被静默丢掉，教练就一直不说话。
        final err = decoded['error'];
        linaLog(
          _area,
          '服务端报错：${err is Map ? '${err['code'] ?? ''} ${err['message'] ?? ''}' : err}',
        );
        // 刚发出去的回复被服务端拒绝了（已有回复在进行、限流、参数错）：这一条永远不会有
        // response.done。槽不放掉，后面每一下都会以为她还在说，只能干等 8 秒。
        // 取消之后迟到的 error 不算：那时槽已经易主或已经空了。
        // 只有“刚发出 response.create、还没等到 response.created”时的报错才算这条请求
        // 被拒绝；对 response.cancel 的报错（回复已经结束）或迟到的报错不能放掉新请求的槽。
        final msg = err is Map ? '${err['message'] ?? ''}'.toLowerCase() : '';
        final aboutCancel =
            msg.contains('cancel') || msg.contains('no active response');
        if (!aboutCancel && _createInFlight) {
          _createInFlight = false;
          final held = _slot.active;
          if (held != null && !_responseCreatedForSlot) {
            _slot.release(held.id);
            _record?.expired = true;
          }
          // 被拒绝的 create 不会有 response.done：别让等着它的补发回复干等。
          if (!_responseInProgress) _flushPendingReply();
        }
        // 会话配置还没生效就报错，而且带了音色：多半是这个模型不认这个音色。
        // 去掉音色再配一次，教练用默认声音也要能说话。
        if (!_sessionConfirmed && _sendVoice) {
          _voiceRejected = true;
          linaLog(_area, '音色 $voice 不可用，改用默认音色');
          // 只重发和音色有关的配置：服务端开始处理音频以后不让再改 turn_detection，
          // 整份重发会多出一条 “Cannot update turn_detection” 的报错。
          final retry = _sessionConfig()..remove('turn_detection');
          _send({'type': 'session.update', 'session': retry});
        }
      case 'session.updated':
        _sessionConfirmed = true;
        linaLog(_area, '会话配置已生效${_sendVoice ? '，音色 $voice' : '，默认音色'}');
      case 'input_audio_buffer.speech_stopped':
        linaLog(_area, '用户说完了');
      case 'response.created':
        _createInFlight = false;
        _responseInProgress = true;
        _responseCreatedForSlot = true;
        linaLog(_area, '开始一条回复${_slot.active == null ? '（服务端自发）' : ''}');
        _adoptServerResponse();
      case 'response.audio.delta':
        _onAudioDelta(decoded, rid);
      case 'response.audio_transcript.delta':
        _transcript.write('${decoded['delta'] ?? ''}');
        _checkLeak(rid);
      case 'response.audio_transcript.done':
        break; // 整句转写在 response.done 时统一处理
      case 'response.done':
        final response = decoded['response'];
        final status = response is Map ? '${response['status']}' : '';
        _responseInProgress = false;
        _createInFlight = false;
        if (status == 'cancelled') {
          // 取消的回复：不发结束事件，也不释放发声槽（槽可能已被新请求占用）。
          _cancelledDone();
        } else {
          _finishResponse(rid);
        }
        // 等这条回复结束才能发的工具结果回复，现在发。
        _flushPendingReply();
      case 'conversation.item.input_audio_transcription.completed':
        final text = '${decoded['transcript'] ?? ''}'.trim();
        linaLog(_area, '听到用户：$text');
        if (text.isNotEmpty) _leakRetried = false;
        if (text.isNotEmpty) _events.add(UserTranscript(text));
      case 'input_audio_buffer.speech_started':
        linaLog(_area, '检测到用户开口${_slot.active != null ? '（教练正在说）' : ''}');
        _leakRetried = false;
        _events.add(const UserSpeechStart());
        _bargeIn();
      case 'response.function_call_arguments.done':
        _onToolCall(decoded);
    }
  }

  void _onAudioDelta(Map decoded, String rid) {
    final active = _slot.active;
    if (active == null || _leaked) return;
    // 过期作废：首包到达时已超过有效期，不再播放。
    if (!_firstAudioSeen && active.isExpired(DateTime.now())) {
      linaLog(_area, '回复来得太晚，作废不播');
      _record?.expired = true;
      // 这条回复自己还没写过音频，没有什么要清的；播放器里是上一句，不能连它一起掐断。
      _send({'type': 'response.cancel'});
      _slot.release(active.id);
      return;
    }
    final delta = decoded['delta'];
    if (delta is! String || delta.isEmpty) return;
    final now = _nowMs();
    if (!_firstAudioSeen) {
      _firstAudioSeen = true;
      _record?.t3 = now;
      _record?.t4 = now; // 写入播放缓冲即视为开始播放；蓝牙延迟另计。
      _events.add(CoachAudioStart(rid));
    }
    if (outputMuted && active.priority != ObservationPriority.safety) return;
    final pcm = base64Decode(delta);
    _notePlayed(pcm.length);
    audioSink.write(pcm);
  }

  void _checkLeak(String rid) {
    if (_leaked) return;
    final kind = _leak.check(_transcript.toString());
    if (kind == null) return;
    _leaked = true;
    final said = _transcript.toString();
    linaLog(
      _area,
      '拦截：教练要念系统内容（$kind），已取消：${said.length > 40 ? said.substring(0, 40) : said}',
    );
    cancelCurrentResponse();
    final active = _slot.active;
    if (active != null) _slot.release(active.id);
    // 这条是在回答用户的话：通话里由服务端自发生成，训练里是他说话那一轮（高优先级）。
    // 拦下来以后他的话就没人回了（实测：他说“开始吧”，教练要念 [观察]，被拦，
    // 他只好再说一遍，连说三次）。每句用户的话只补一次，等取消的这条结束后重新生成。
    // 组中报数（普通优先级）过期就过期，不补。
    final answeringUser =
        serverVad ||
        (active != null && active.priority != ObservationPriority.normal);
    if (answeringUser && !_leakRetried) {
      _leakRetried = true;
      _toolReplyPending = true;
      _pendingReplyPriority = active?.priority == ObservationPriority.safety
          ? ObservationPriority.safety
          : ObservationPriority.high;
      _pendingReplyMaxTokens = _activeMaxTokens;
    }
    _events.add(LeakDetected(kind, rid));
  }

  /// 服务端自己发起的回复（通话里用户说完后自动回答）：给它占一个发声槽。
  ///
  /// 训练页的每一次开口都由我们显式触发，槽一定先被占好。通话里服务端 VAD
  /// 检测到用户说完就直接生成回复，我们并没有发过请求，槽是空的；不占槽，
  /// 音频会被当成“没人要的”整段丢掉，教练一个字也播不出来（实测复现）。
  /// 槽里已经有人（我们自己发起的回复、或工具结果之后的回复）就不动。
  void _adoptServerResponse() {
    // 训练页的回复全部由我们触发；槽是空的说明这条已经作废，不能再放出来。
    if (!serverVad || _slot.active != null) return;
    final id = ++_nextId;
    _slot.acquire(
      SlotRequest(
        id: id,
        priority: ObservationPriority.normal,
        createdAt: DateTime.now(),
      ),
    );
    _firstAudioSeen = false;
    _transcript.clear();
    _leaked = false;
  }

  /// 用户在教练说话时开口：立刻停下教练。
  ///
  /// 只在通话（服务端 VAD）里生效。实测服务端会把整段回复比实时快几十倍地发过来，
  /// 手机端播放队列里常积压十几秒到几十秒；服务端虽然会在约 0.4 秒内自己取消，
  /// 但已经发到手机的音频不会被收回，不清空本地队列，教练就会接着念完。
  /// 训练页关闭了服务端 VAD，不会收到这个事件；就算收到也不该打断报数。
  void _bargeIn() {
    if (!serverVad) return;
    final active = _slot.active;
    if (active == null) return;
    // 安全提醒不被用户开口打断：用户说话的同时她还要把话说完。
    if (active.priority == ObservationPriority.safety) return;
    linaLog(_area, '用户插话，停下教练并清空播放');
    cancelCurrentResponse();
    _slot.release(active.id);
  }

  /// 客户端判断他在插话（外放时用音量判断）：停下她，后面的声音正常送。
  void _interruptForUser() {
    final active = _slot.active;
    if (active != null && active.priority == ObservationPriority.safety) return;
    cancelCurrentResponse(); // 会清空播放并把 _playingUntilMs 归零，恢复收音
    if (active != null) _slot.release(active.id);
  }

  void _cancelledDone() {
    // 旧回复的转写缓冲不能带进新回复。
    // 新请求在 sendObservation 里已经清空过一次；这里只处理没有后续请求的情况。
    if (_slot.active == null) _transcript.clear();
  }

  void _finishResponse(String rid) {
    final active = _slot.active;
    if (active != null) _slot.release(active.id);
    final text = stripStageCues(_transcript.toString());
    linaLog(
      _area,
      '教练说完：${text.isEmpty ? '（没有文字）' : text}${_firstAudioSeen ? '' : '（没有收到音频）'}',
    );
    if (!_leaked && text.isNotEmpty) {
      _events.add(CoachTranscript(rid, text));
    }
    if (_firstAudioSeen) _endAudioWhenPlayed(rid);
    _transcript.clear();
  }

  Timer? _audioEndTimer;

  /// 通话里，“说完了”要等声音真的播完再发：服务端早就发完了，手机还在播。
  /// 之前一收到 response.done 就算说完，挂断会把还没播完的结束语掐掉，
  /// 静默计时也从她还在说话时就开始算。训练页保持原来的时机（报数靠它对齐）。
  void _endAudioWhenPlayed(String rid) {
    _audioEndTimer?.cancel();
    final wait = serverVad ? _playingUntilMs - _nowMs() : 0;
    if (wait <= 0) {
      _events.add(CoachAudioEnd(rid));
      return;
    }
    _audioEndTimer = Timer(Duration(milliseconds: wait), () {
      if (!_events.isClosed) _events.add(CoachAudioEnd(rid));
    });
  }

  void _onToolCall(Map decoded) {
    final callId = '${decoded['call_id'] ?? ''}';
    final name = '${decoded['name'] ?? ''}';
    if (callId.isEmpty || name.isEmpty) return;
    Map<String, Object?> args = const {};
    try {
      final parsed = jsonDecode('${decoded['arguments'] ?? '{}'}');
      if (parsed is Map) args = Map<String, Object?>.from(parsed);
    } catch (_) {}
    linaLog(_area, '教练调用工具：$name $args');
    _events.add(
      ToolCallEvent(ToolCall(callId: callId, name: name, arguments: args)),
    );
  }

  @override
  Future<void> rollover(String systemPrompt) async {
    final old = _transport;
    final oldSub = _sub;
    // 先建新连接：工厂失败时旧连接和旧状态原样保留，不会留下半死的桥接。
    final transport = await transportFactory();
    _prompt = systemPrompt;
    // 再停掉旧连接的监听：旧连接迟到的 response.done 不能去释放新连接的发声槽。
    await oldSub?.cancel();
    _attach(transport);
    try {
      // 旧通道可能已经断了，关闭失败不能让重连被判为失败。
      await old?.close();
    } catch (_) {}
  }

  @override
  Future<void> close() async {
    _audioEndTimer?.cancel();
    _pendingTimer?.cancel();
    _transportAlive = false;
    await _sub?.cancel();
    await _transport?.close();
    _transport = null;
    _slot.clear();
    await audioSink.flush();
    await _events.close();
  }
}
