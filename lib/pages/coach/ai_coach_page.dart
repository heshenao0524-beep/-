import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';

import '../../app/app_session.dart';
import '../../app/training_activity.dart';
import '../../call/call_models.dart';
import '../../call/chat_inbox.dart';
import '../../call/plan_editor.dart';
import '../../call/plan_tools.dart';
import '../../utils/lina_log.dart';
import '../../coach/persona_prompts.dart';
import '../../memory/memory_models.dart';
import '../../memory/memory_provider.dart';
import '../../memory/memory_service.dart';
import '../../memory/prefs_key_value_store.dart';
import '../../memory/profile_loader.dart';
import '../call/call_page.dart';
import '../../voice/realtime/audio_sink.dart';
import '../../voice/realtime/pcm_player_sink.dart';
import '../../voice/realtime/realtime_chat_client.dart';
import '../../voice/realtime/realtime_bridge.dart';
import '../../coach/coach_identity.dart';

/// AI 教练：对话式入口，参考商用设计稿的 coach 页面，
/// 配色与首页一致（深色 Hero + 薄荷绿点缀）。
class AiCoachPage extends StatefulWidget {
  const AiCoachPage({
    super.key,
    this.embedded = false,
    this.memory,
    this.profileLoader,
    this.clientFactory,
    this.inbox,
    this.callBuilder,
    this.voiceSink,
    this.planEditor,
  });

  /// 改计划用的。默认真实后端；测试传入假的。
  final PlanEditor? planEditor;

  /// 播放 Lumi 语音的地方。默认真实播放；测试传入假的。
  final AudioSink? voiceSink;

  /// 对话框通知（通话改了计划、未接来电）。默认读本机，测试可注入。
  final ChatInbox? inbox;

  /// 打开电话页。默认打开真实的通话页；测试可替换。
  final Widget Function(BuildContext context, CallMode mode)? callBuilder;

  /// 记忆服务。默认取当前登录用户的；测试传入内存版。
  final MemoryService? memory;

  /// 档案加载器。默认读后端；测试传入替身。
  final ProfileLoader? profileLoader;

  /// 创建对话客户端。默认连真实服务；测试传入假的。
  final RealtimeChatClient Function({
    required String instructions,
    required List<Map<String, Object?>> tools,
    required Future<Map<String, Object?>> Function(String, Map<String, Object?>)
    onToolCall,
    String? voice,
  })?
  clientFactory;

  /// 作为底部 Tab 内嵌时隐藏返回键（由 MainShell 负责切换）。
  final bool embedded;

  /// 注入测试客户端时，空或 `default` 表示不传显式音色覆盖。
  @visibleForTesting
  static String? clientVoice(String configured) {
    final v = configured.trim();
    return v.isEmpty || v == 'default' ? null : v;
  }

  @override
  State<AiCoachPage> createState() => _AiCoachPageState();
}

/// system：App 自己给出的状态提示（没连上、没发出去），不是教练说的话。
enum _ChatRole { user, coach, system }

class _ChatMessage {
  const _ChatMessage({required this.role, required this.text, this.retryText});

  final _ChatRole role;
  final String text;

  /// 仅 system 提示用：点「重试」时重新发送的那句话。
  final String? retryText;
}

class _AiCoachPageState extends State<AiCoachPage> {
  static const _bg = Color(0xFFF4F7FB);
  static const _ink = Color(0xFF0E1726);
  static const _hint = Color(0xFF97A5BB);
  static const _line = Color(0xFFE6EBF3);
  static const _brand = Color(0xFF00C48C);
  static const _brandInk = Color(0xFF00A87A);
  static const _danger = Color(0xFFF2495C);
  static const _mintBg = Color(0xFFDDF6EC);
  static const _heroGradient = LinearGradient(
    colors: [Color(0xFF0B1424), Color(0xFF132238), Color(0xFF16304A)],
    stops: [0, 0.58, 1],
    begin: Alignment(-0.2, -1),
    end: Alignment(0.2, 1),
  );

  static const _suggestions = ['今天有点累，训练怎么调整？', '换一个在家能练的动作', '帮我看看今天的计划'];

  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();
  RealtimeChatClient? _clientInstance;
  Future<RealtimeChatClient>? _clientFuture;
  AudioSink? _sinkInstance;

  /// 语音提问的回复用 Lumi 本人的声音（千问，和训练、电话同一个音色）。
  AudioSink get _voice => _sinkInstance ??= widget.voiceSink ?? PcmPlayerSink();

  /// 播放失败（没有音频设备、插件异常）只是没声音，文字气泡照常。
  void _playVoice(Uint8List pcm) {
    try {
      _voice.write(pcm);
    } catch (_) {}
  }

  void _stopVoice() {
    // 还没播过就不用清，也避免页面一打开就初始化播放器。
    if (_sinkInstance == null) return;
    unawaited(_voice.flush().catchError((Object _) {}));
  }

  final List<_ChatMessage> _messages = [];

  AudioRecorder? _recorder;
  StreamSubscription<Uint8List>? _micSub;
  BytesBuilder _pcm = BytesBuilder();

  bool _sending = false;
  bool _recording = false;

  bool get _hasConversation => _messages.isNotEmpty;

  /// 系统通知：通话改了计划、未接来电。显示在对话最上面。
  List<InboxNotice> _notices = const [];
  ChatInbox? _inboxInstance;

  ChatInbox get _inbox {
    if (_inboxInstance != null) return _inboxInstance!;
    var id = '';
    try {
      id = AppSessionScope.of(context).id;
    } catch (_) {}
    return _inboxInstance =
        widget.inbox ?? ChatInbox(store: PrefsKeyValueStore(), userId: id);
  }

  bool _loadedNotices = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loadedNotices) {
      _loadedNotices = true;
      unawaited(_loadNotices());
    }
  }

  Future<void> _loadNotices() async {
    try {
      // 取收件箱也放在保护里：本机存储不可用时只是没有通知，不能影响聊天。
      final list = await _inbox.all();
      if (!mounted) return;
      setState(() => _notices = list);
      // 展示出来就算读过。
      if (list.any((n) => !n.read)) unawaited(_inbox.markAllRead());
    } catch (_) {}
  }

  /// 气泡里显示纯文字。模型偶尔会写 **加粗** 这类格式，气泡不渲染，会露出星号。
  static String _plain(String text) => text
      .replaceAll(RegExp(r'\*\*|__|`'), '')
      .replaceAll(RegExp(r'^#+\s*', multiLine: true), '')
      .trim();

  /// 点掉一条通知：先从界面上去掉，再从本机删除。删除失败下次打开还会在。
  void _dismissNotice(InboxNotice n) {
    setState(
      () => _notices = [
        for (final x in _notices)
          if (x.id != n.id) x,
      ],
    );
    unawaited(_inbox.remove(n.id).catchError((Object _) {}));
  }

  /// 打电话。从电话页回来后重新读通知，通话里改了计划的消息就会出现在这里。
  Future<void> _call() async {
    FocusScope.of(context).unfocus();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (ctx) =>
            widget.callBuilder?.call(ctx, CallMode.userInitiated) ??
            const CallPage(mode: CallMode.userInitiated),
      ),
    );
    if (mounted) await _loadNotices();
  }

  @override
  void dispose() {
    unawaited(_micSub?.cancel());
    unawaited(_recorder?.dispose());
    unawaited(_clientInstance?.dispose() ?? Future<void>.value());
    _stopVoice();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  MemoryService? _memorySvc;

  MemoryService get _mem {
    if (_memorySvc != null) return _memorySvc!;
    MemoryService? svc = widget.memory;
    if (svc == null) {
      try {
        svc = MemoryProvider.forUser(AppSessionScope.of(context).id);
      } catch (_) {
        svc = MemoryProvider.forUser('');
      }
    }
    return _memorySvc = svc;
  }

  /// 建立客户端时记下的“外部记忆指纹”，见 [_memoryMark]。
  Object? _builtMemoryMark;

  /// 记忆里不是这个对话自己写的那部分的指纹：训练、通话写的摘要和每组历史，
  /// 在记忆页里删改的条目，记忆开关。
  /// 对话页在 IndexedStack 里不销毁，提示词里的记忆只在建客户端时读一次，
  /// 训练结束后回到这里，教练会不知道刚练完的事。每次发送前比一下指纹，
  /// 变了才重建；没变就沿用，不丢当前对话的上下文。读不到时返回 null，当作没变。
  Future<Object?> _memoryMark() async {
    try {
      final m = await _mem.raw();
      return Object.hashAll([
        m.enabled,
        ...m.preferences.map((n) => n.text),
        ...m.bodyStatus.map((n) => n.text),
        ...m.summaries.map((s) => '${s.at.microsecondsSinceEpoch}${s.text}'),
        ...m.history.map(
          (h) =>
              '${h.date.microsecondsSinceEpoch}${h.exerciseCode}${h.setIndex}',
        ),
      ]);
    } catch (_) {
      return null;
    }
  }

  /// 取客户端。没有就新建：先读档案和记忆，拼好提示词，再连千问。
  /// 已有的客户端，如果记忆在外面被改过（训练、通话写了新摘要），丢掉重建，
  /// 让教练带着最新的记忆说话。档案或记忆读取失败只是少一部分信息，聊天照常。
  Future<RealtimeChatClient> _getClient() async {
    if (_clientFuture != null) {
      final now = await _memoryMark();
      final built = _builtMemoryMark;
      if (now != null && built != null && now != built) {
        linaLog('chat', '记忆在对话外被更新，重建会话');
        _dropClient();
      }
    }
    return _clientFuture ??= _buildClient();
  }

  Future<RealtimeChatClient> _buildClient() async {
    // context 只能在第一个 await 之前用，所以先取名字再读别的。
    String? fallback;
    try {
      fallback = AppSessionScope.of(context).name;
    } catch (_) {}
    // 先记指纹再读快照：读的过程中又变了，下一次发送会再重建，不会漏。
    _builtMemoryMark = await _memoryMark();
    UserProfile profile = const UserProfile();
    try {
      profile = await (widget.profileLoader ?? ProfileLoader()).load(
        fallbackNickname: fallback,
      );
    } catch (_) {}
    MemorySnapshot memory = const MemorySnapshot(firstTimeUser: false);
    try {
      memory = await _mem.snapshot();
    } catch (_) {}

    final prompt = buildChatPrompt(profile: profile, memory: memory);
    final voice = AiCoachPage.clientVoice(coachVoiceDefault);
    final factory = widget.clientFactory;
    final client = factory != null
        ? factory(
            instructions: prompt,
            tools: _chatTools,
            onToolCall: _onToolCall,
            voice: voice,
          )
        : RealtimeChatClient(
            instructions: prompt,
            tools: _chatTools,
            onToolCall: _onToolCall,
            voice: coachVoiceDefault,
          );
    _clientInstance = client;
    return client;
  }

  /// 丢掉当前客户端，下一次发送会新建会话（重新读档案和记忆）。
  /// 只在连接已断或超时后才用：普通的服务端错误不该把对话上下文一起丢掉。
  void _dropClient() {
    final old = _clientInstance;
    _clientInstance = null;
    _clientFuture = null;
    if (old != null) unawaited(old.dispose().catchError((Object _) {}));
  }

  /// 失败后是否要重建会话：超时，或连接已经断了。
  bool _shouldDropClient(Object error) {
    return error is TimeoutException ||
        !(_clientInstance?.isConnected ?? false);
  }

  /// 教练要求记住偏好或身体状况。写本地记忆；记忆关闭时会被忽略。
  static const _chatTools = [
    ...memoryToolSchemas,
    recallExerciseToolSchema,
    ...chatPlanToolSchemas,
  ];

  late final PlanTools _plan = PlanTools(widget.planEditor ?? PlanEditor());

  Future<Map<String, Object?>> _onToolCall(
    String name,
    Map<String, Object?> args,
  ) async {
    linaLog('chat', '教练调用 $name');
    switch (name) {
      case 'get_plan':
        try {
          return await _plan.getPlan();
        } catch (e) {
          linaLog('chat', '读计划失败：$e');
          return {'ok': false, 'reason': '计划暂时读不到'};
        }
      case 'change_training_time':
        return _changeTime(args);
      case 'change_preferred_time':
        return _changePreferredTime(args);
      case 'recall_exercise_history':
        return recallExerciseResult(_mem.exerciseHistory, args);
    }
    final text = '${args['text'] ?? ''}'.trim();
    if (text.isEmpty) return {'ok': false, 'reason': '没有要记的内容'};
    if (!await _mem.isEnabled()) {
      return {'ok': false, 'reason': '他关闭了记忆功能，没有保存'};
    }
    switch (name) {
      case 'save_preference':
        await _mem.addPreference(text, source: MemorySource.chat);
      case 'save_body_status':
        await _mem.addBodyStatus(text, source: MemorySource.chat);
      default:
        return {'ok': false, 'reason': '不支持这个操作'};
    }
    // 这条是对话自己写的，模型已经在上下文里知道了：更新指纹，
    // 不然下一次发送会误判成“外部改动”而重建会话、丢掉上下文。
    _builtMemoryMark = await _memoryMark();
    return {'ok': true};
  }

  /// 改训练时间：用户在对话里已经明确同意，立刻写入，并让提醒来电按新时间重排。
  Future<Map<String, Object?>> _changeTime(Map<String, Object?> args) async {
    try {
      final r = await _plan.planChange(
        args,
        trainingInProgress: () => TrainingActivity.inProgress.value,
      );
      final c = r.change;
      if (c == null) {
        linaLog('chat', '改时间被拒绝：${r.result['reason']}');
        return r.result;
      }
      final applied = await _plan.editor.apply(c);
      if (!applied.ok) {
        linaLog('chat', '改时间保存失败：${applied.reason}');
        return {'ok': false, 'reason': applied.reason ?? '没存上'};
      }
      linaLog('chat', '已改时间：${c.summary}');
      ScheduleChanges.notify();
      return {'ok': true, 'summary': c.summary, 'note': '已经改好，提醒来电也按新时间'};
    } catch (e) {
      linaLog('chat', '改时间出错：$e');
      return {'ok': false, 'reason': '这次没存上，你到计划页自己改一下'};
    }
  }

  /// 长期改训练时间：以后每天在这个时间练，已排好的训练一起挪，提醒来电跟着重排。
  Future<Map<String, Object?>> _changePreferredTime(
    Map<String, Object?> args,
  ) async {
    try {
      final r = await _plan.planLongTerm(
        args,
        trainingInProgress: () => TrainingActivity.inProgress.value,
      );
      final c = r.change;
      if (c == null) {
        linaLog('chat', '长期改时间被拒绝：${r.result['reason']}');
        return r.result;
      }
      final applied = await _plan.editor.apply(c);
      linaLog(
        'chat',
        '长期改时间：${c.summary}${applied.ok ? '' : '，失败：${applied.reason}'}',
      );
      ScheduleChanges.notify();
      if (!applied.ok) return {'ok': false, 'reason': applied.reason ?? '没存上'};
      return {
        'ok': true,
        'summary': c.summary,
        if (applied.reason != null) 'note': applied.reason,
      };
    } catch (e) {
      linaLog('chat', '长期改时间出错：$e');
      return {'ok': false, 'reason': '这次没存上，你到计划页自己改一下'};
    }
  }

  Future<void> _send([String? preset]) async {
    final text = (preset ?? _input.text).trim();
    if (text.isEmpty || _sending || _recording) return;

    FocusScope.of(context).unfocus();
    _stopVoice();
    setState(() {
      _messages.add(_ChatMessage(role: _ChatRole.user, text: text));
      _sending = true;
      // 重试和建议按钮发的是预设的话，不能把他正在输入的另一句清掉。
      if (preset == null) _input.clear();
    });
    _scrollToBottom();

    try {
      final client = await _getClient();
      final reply = await client.askText(text);
      // 只记长度不记内容：用来确认这条消息真的走了模型。
      linaLog('chat', '教练回复 ${reply.length} 字');
      if (!mounted) return;
      setState(() {
        _messages.add(_ChatMessage(role: _ChatRole.coach, text: _plain(reply)));
      });
    } catch (e) {
      // 失败时不能用本地话术顶替教练：只告诉用户没发出去，由他决定重试。
      linaLog('chat', '文字提问失败：${e.runtimeType}: $e');
      if (_shouldDropClient(e)) _dropClient();
      if (!mounted) return;
      setState(() {
        _messages.add(
          _ChatMessage(
            role: _ChatRole.system,
            text: '我这边没连上，这条没发出去，你再发一次',
            retryText: text,
          ),
        );
      });
    } finally {
      if (mounted) setState(() => _sending = false);
      _scrollToBottom();
    }
  }

  Future<void> _toggleRecording() async {
    if (_sending) return;
    if (_recording) {
      await _stopRecording();
      return;
    }

    final recorder = _recorder ??= AudioRecorder();
    var granted = await recorder.hasPermission();
    if (!granted) {
      granted = (await Permission.microphone.request()).isGranted;
    }
    if (!granted) {
      _showComingSoon('要用语音问我，得先允许麦克风');
      return;
    }

    try {
      final stream = await recorder.startStream(
        // 按住说话期间没有播放，不需要回声消除：录音用默认音源（DEFAULT），
        // 不走语音通话通道、不开系统 AEC/降噪以免损伤音质。
        // 16kHz 16bit 单声道推给实时会话。
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: 16000,
          numChannels: 1,
        ),
      );
      _pcm = BytesBuilder();
      _micSub = stream.listen(_pcm.add);
      if (mounted) setState(() => _recording = true);
    } catch (error) {
      _showComingSoon('麦克风没打开：$error');
    }
  }

  Future<void> _stopRecording() async {
    if (!_recording) return;
    setState(() => _recording = false);

    await _micSub?.cancel();
    _micSub = null;
    try {
      await _recorder?.stop();
    } catch (_) {
      // 停止录音失败也继续尝试发送已收到的数据。
    }

    final pcm = _pcm.takeBytes();
    if (pcm.length < 6400) {
      _showComingSoon('说话时间太短，再试一次');
      return;
    }
    await _sendVoice(pcm);
  }

  Future<void> _sendVoice(Uint8List pcm) async {
    setState(() {
      _messages.add(const _ChatMessage(role: _ChatRole.user, text: '🎤 语音提问'));
      _sending = true;
    });
    _scrollToBottom();

    try {
      final client = await _getClient();
      // 语音提问：回复边生成边用 Lumi 的声音播出来。
      _stopVoice();
      linaLog('chat', '语音提问：录到 ${pcm.length ~/ 32} 毫秒');
      final reply = await client.askAudio(pcm, speak: _playVoice);
      linaLog('chat', '教练回复 ${reply.length} 字');
      if (!mounted) return;
      setState(() {
        _messages.add(_ChatMessage(role: _ChatRole.coach, text: _plain(reply)));
      });
    } catch (e) {
      linaLog('chat', '语音提问失败：${e.runtimeType}: $e');
      // 失败前可能已经播出了半句回复，先停掉。
      _stopVoice();
      if (_shouldDropClient(e)) _dropClient();
      if (!mounted) return;
      setState(() {
        _messages.add(
          const _ChatMessage(
            role: _ChatRole.system,
            text: '这段语音我没收到，再说一次，或者直接打字',
          ),
        );
      });
    } finally {
      if (mounted) setState(() => _sending = false);
      _scrollToBottom();
    }
  }

  /// 点系统提示上的「重试」：去掉这条提示和它前面那条没发出去的用户消息，再发一次。
  void _retry(_ChatMessage notice) {
    final text = notice.retryText;
    if (text == null || _sending || _recording) return;
    final at = _messages.indexOf(notice);
    if (at < 0) return;
    setState(() {
      _messages.removeAt(at);
      if (at > 0 && _messages[at - 1].role == _ChatRole.user) {
        _messages.removeAt(at - 1);
      }
    });
    unawaited(_send(text));
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    });
  }

  void _showComingSoon(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      resizeToAvoidBottomInset: true,
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
        ),
        child: Column(
          children: [
            _buildHero(context),
            Expanded(child: _buildConversation()),
            _buildComposer(context),
          ],
        ),
      ),
    );
  }

  Widget _buildHero(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(
        14,
        MediaQuery.paddingOf(context).top + 6,
        14,
        22,
      ),
      decoration: const BoxDecoration(
        gradient: _heroGradient,
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(26)),
      ),
      child: Column(
        children: [
          Row(
            children: [
              if (widget.embedded)
                const SizedBox(width: 38, height: 38)
              else
                _HeroIconButton(
                  icon: Icons.arrow_back_rounded,
                  tooltip: '返回',
                  onTap: () => Navigator.of(context).pop(),
                ),
              const Expanded(
                child: Text(
                  coachDisplayName,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              _HeroIconButton(
                icon: Icons.call_rounded,
                tooltip: '打电话给 $coachDisplayName',
                onTap: _call,
              ),
              const SizedBox(width: 8),
              _HeroIconButton(
                icon: Icons.history_rounded,
                tooltip: '历史对话',
                onTap: () => _showComingSoon('历史对话还在做，过阵子就有'),
              ),
            ],
          ),
          const SizedBox(height: 14),
          const _CoachOrb(),
          const SizedBox(height: 13),
          const Text(
            '练之前，先聊聊你的状态。',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Colors.white,
              fontSize: 21,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.4,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 7),
          const Text(
            '计划、动作，或今天的小小疲惫，都可以告诉我。',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Color(0xB3FFFFFF),
              fontSize: 11.5,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildConversation() {
    if (!_hasConversation && !_sending) {
      return ListView(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 18),
        children: [
          for (final n in _notices)
            _NoticeCard(notice: n, onDismiss: () => _dismissNotice(n)),
          const Text(
            'ALWAYS IN YOUR CORNER',
            style: TextStyle(
              color: _hint,
              fontSize: 9,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.8,
            ),
          ),
          const SizedBox(height: 10),
          for (final question in _suggestions) ...[
            _SuggestionButton(text: question, onTap: () => _send(question)),
            const SizedBox(height: 9),
          ],
        ],
      );
    }

    return ListView(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
      children: [
        for (final n in _notices)
          _NoticeCard(notice: n, onDismiss: () => _dismissNotice(n)),
        for (final message in _messages)
          _MessageBubble(
            message: message,
            // 只有最后一条失败提示能重试：之后又聊了别的，再重发旧的会乱序。
            onRetry:
                message.retryText != null &&
                    !_sending &&
                    !_recording &&
                    identical(message, _messages.last)
                ? () => _retry(message)
                : null,
          ),
        if (_sending) const _TypingBubble(),
      ],
    );
  }

  Widget _buildComposer(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: _line)),
      ),
      child: SafeArea(
        top: false,
        bottom: !widget.embedded,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              IconButton(
                tooltip: _recording ? '停止录音并发送' : '语音提问',
                onPressed: _sending ? null : _toggleRecording,
                icon: Icon(
                  _recording ? Icons.stop_rounded : Icons.mic_none_rounded,
                  color: _recording ? Colors.white : _brandInk,
                ),
                style: IconButton.styleFrom(
                  backgroundColor: _recording
                      ? _danger
                      : const Color(0xFFE8F9F3),
                  fixedSize: const Size(40, 40),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _input,
                  enabled: !_recording,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _send(),
                  style: const TextStyle(fontSize: 13, color: _ink),
                  decoration: InputDecoration(
                    hintText: '和 $coachDisplayName 说点什么…',
                    hintStyle: const TextStyle(color: _hint, fontSize: 13),
                    filled: true,
                    fillColor: const Color(0xFFF4F7FB),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(22),
                      borderSide: BorderSide.none,
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(22),
                      borderSide: BorderSide.none,
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(22),
                      borderSide: const BorderSide(color: _brand, width: 1.2),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Material(
                color: (_sending || _recording) ? _hint : _brand,
                shape: const CircleBorder(),
                child: InkWell(
                  onTap: (_sending || _recording) ? null : _send,
                  customBorder: const CircleBorder(),
                  child: const SizedBox(
                    width: 40,
                    height: 40,
                    child: Icon(
                      Icons.arrow_upward_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HeroIconButton extends StatelessWidget {
  const _HeroIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: onTap,
      tooltip: tooltip,
      icon: Icon(icon, size: 19, color: Colors.white),
      style: IconButton.styleFrom(
        fixedSize: const Size(38, 38),
        backgroundColor: const Color(0x14FFFFFF),
        side: const BorderSide(color: Color(0x33FFFFFF)),
        shape: const CircleBorder(),
      ),
    );
  }
}

class _CoachOrb extends StatelessWidget {
  const _CoachOrb();

  @override
  Widget build(BuildContext context) {
    return Transform.rotate(
      angle: -8 * 3.1415926 / 180,
      child: Container(
        width: 62,
        height: 62,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(21),
          gradient: const LinearGradient(
            begin: Alignment(-0.6, -0.7),
            end: Alignment(0.8, 0.9),
            colors: [Color(0xFFE8F9F3), Color(0xFF00C48C)],
          ),
          boxShadow: const [
            BoxShadow(
              color: Color(0x6600C48C),
              blurRadius: 24,
              offset: Offset(0, 10),
              spreadRadius: -8,
            ),
          ],
        ),
        child: const Icon(
          Icons.auto_awesome_rounded,
          size: 30,
          color: Color(0xFF0B3B2E),
        ),
      ),
    );
  }
}

class _SuggestionButton extends StatelessWidget {
  const _SuggestionButton({required this.text, required this.onTap});

  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: _AiCoachPageState._line),
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          child: Row(
            children: [
              const Icon(
                Icons.chat_bubble_outline_rounded,
                size: 16,
                color: _AiCoachPageState._brandInk,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  text,
                  style: const TextStyle(
                    color: _AiCoachPageState._ink,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const Icon(
                Icons.chevron_right_rounded,
                size: 17,
                color: _AiCoachPageState._hint,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({required this.message, this.onRetry});

  final _ChatMessage message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final isUser = message.role == _ChatRole.user;

    // 系统提示：居中灰字，没有教练头像和气泡，一眼看出不是教练说的。
    if (message.role == _ChatRole.system) {
      return Padding(
        key: const ValueKey('chat-system-notice'),
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(
          children: [
            Text(
              message.text,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: _AiCoachPageState._hint,
                fontSize: 12,
                height: 1.6,
              ),
            ),
            if (message.retryText != null && onRetry != null)
              TextButton(onPressed: onRetry, child: const Text('重试')),
          ],
        ),
      );
    }

    if (isUser) {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          margin: const EdgeInsets.only(bottom: 12, left: 46),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: const BoxDecoration(
            color: _AiCoachPageState._mintBg,
            borderRadius: BorderRadius.only(
              topLeft: Radius.circular(14),
              topRight: Radius.circular(14),
              bottomLeft: Radius.circular(14),
              bottomRight: Radius.circular(4),
            ),
          ),
          child: Text(
            message.text,
            style: const TextStyle(
              color: _AiCoachPageState._ink,
              fontSize: 12.5,
              height: 1.65,
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              gradient: const LinearGradient(
                colors: [Color(0xFFE8F9F3), Color(0xFF00C48C)],
              ),
            ),
            child: const Icon(
              Icons.auto_awesome_rounded,
              size: 15,
              color: Color(0xFF0B3B2E),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(4),
                  topRight: Radius.circular(14),
                  bottomLeft: Radius.circular(14),
                  bottomRight: Radius.circular(14),
                ),
                border: Border.all(color: _AiCoachPageState._line),
              ),
              child: Text(
                message.text,
                style: const TextStyle(
                  color: _AiCoachPageState._ink,
                  fontSize: 12.5,
                  height: 1.75,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TypingBubble extends StatelessWidget {
  const _TypingBubble();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              gradient: const LinearGradient(
                colors: [Color(0xFFE8F9F3), Color(0xFF00C48C)],
              ),
            ),
            child: const Icon(
              Icons.auto_awesome_rounded,
              size: 15,
              color: Color(0xFF0B3B2E),
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: _AiCoachPageState._line),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.8,
                    color: _AiCoachPageState._brand,
                  ),
                ),
                SizedBox(width: 8),
                Text(
                  '$coachDisplayName 正在想…',
                  style: TextStyle(
                    color: _AiCoachPageState._hint,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 对话框里来自系统的一条通知：通话里改了计划、未接来电。
class _NoticeCard extends StatelessWidget {
  const _NoticeCard({required this.notice, required this.onDismiss});

  final InboxNotice notice;

  /// 点一下就消掉。
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final missed = notice.kind == InboxNotice.missedCall;
    return GestureDetector(
      key: ValueKey('notice-tap-${notice.id}'),
      behavior: HitTestBehavior.opaque,
      onTap: onDismiss,
      child: _card(missed),
    );
  }

  Widget _card(bool missed) {
    return Container(
      key: ValueKey('notice-${notice.id}'),
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: missed ? const Color(0xFFFFF4E5) : const Color(0xFFE8F5EE),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                missed
                    ? Icons.phone_missed_rounded
                    : Icons.phone_in_talk_rounded,
                size: 16,
                color: missed
                    ? const Color(0xFFB26A00)
                    : const Color(0xFF00A87A),
              ),
              const SizedBox(width: 6),
              Text(
                missed ? '未接来电' : '电话',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: missed
                      ? const Color(0xFFB26A00)
                      : const Color(0xFF00A87A),
                ),
              ),
              const Spacer(),
              Text(
                _time(notice.at),
                style: const TextStyle(fontSize: 11, color: Color(0xFF97A5BB)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            notice.text,
            style: const TextStyle(
              fontSize: 14,
              color: Color(0xFF0E1726),
              height: 1.4,
            ),
          ),
          for (final line in notice.lines)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                line,
                style: const TextStyle(
                  fontSize: 13,
                  color: Color(0xFF5A6B85),
                  height: 1.4,
                ),
              ),
            ),
        ],
      ),
    );
  }

  static String _time(DateTime d) =>
      '${d.month}月${d.day}日 ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}
