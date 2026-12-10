import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import '../../app/lumi_design.dart';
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
import '../../voice/live/audio_sink.dart';
import '../../voice/live/pcm_player_sink.dart';
import '../../voice/omni/coach_chat_client.dart';
import '../../call/coach_reminder.dart';
import '../../coach/care_cue_builder.dart';
import '../../coach/chat_history_store.dart';
import '../../coach/coach_identity.dart';
import '../../coach/period_record_store.dart';
import '../../coach/today_call_state_store.dart';
import '../../coach/user_data_tools.dart';
import '../mine/training_profile_store.dart';

/// AI 教练：对话式入口，参考商用设计稿的 coach 页面，
/// 配色与首页一致（深色 Hero + 薄荷绿点缀）。
class AiCoachPage extends StatefulWidget {
  const AiCoachPage({
    super.key,
    this.embedded = false,
    this.active = true,
    this.memory,
    this.profileLoader,
    this.clientFactory,
    this.inbox,
    this.callBuilder,
    this.voiceSink,
    this.planEditor,
    this.dataTools,
    this.todayState,
    this.periodStore,
    this.historyStore,
    this.clock,
  });

  /// 改计划用的。默认真实后端；测试传入假的。
  final PlanEditor? planEditor;
  final CoachDataTools? dataTools;
  final TodayCallStateStore? todayState;
  final PeriodRecordStore? periodStore;
  final ChatHistoryStore? historyStore;
  final DateTime Function()? clock;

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
  final CoachChatClient Function({
    required String instructions,
    required List<Map<String, Object?>> tools,
    required Future<Map<String, Object?>> Function(String, Map<String, Object?>)
    onToolCall,
  })?
  clientFactory;

  /// 作为底部 Tab 内嵌时隐藏返回键（由 MainShell 负责切换）。
  final bool embedded;
  final bool active;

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
  static const _bg = Lumi.canvas;
  static const _ink = Lumi.ink;
  static const _hint = Lumi.inkMuted;
  static const _brand = Lumi.accent;
  static const _brandInk = Lumi.skyTintInk;
  static const _danger = Lumi.danger;
  static const _mintBg = Lumi.bubbleUser;

  HeroCareCopy _heroCare = HeroCareCopy.defaults;
  DateTime _now() => (widget.clock ?? DateTime.now)();

  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();
  CoachChatClient? _clientInstance;
  Future<CoachChatClient>? _clientFuture;
  AudioSink? _sinkInstance;

  /// 语音提问的回复用 Lumi 本人的声音（媒体外放通道，不进系统通话模式，保证不戴耳机时正常大音量外放）。
  AudioSink get _voice =>
      _sinkInstance ??= widget.voiceSink ?? PcmPlayerSink(voiceCommunication: false);

  // Only the foreground chat turn can send audio to the shared phone speaker.
  bool _callOpen = false;
  int _playEpoch = 0;

  void Function(Uint8List) _newVoiceOutput() {
    final epoch = ++_playEpoch;
    return (pcm) {
      if (epoch == _playEpoch && mounted && widget.active && !_callOpen && ModalRoute.of(context)?.isCurrent != false) _playVoice(pcm);
    };
  }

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
  BytesBuilder _pcm = BytesBuilder(copy: false);
  CoachAudioTurn? _voiceTurn;
  void Function(String)? _voiceDeltaSink;
  void Function(String)? _voiceUserTranscriptSink;
  int _voiceRecordGen = 0;

  bool _sending = false;
  bool _streaming = false;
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

  // ── Lumi 吉祥物姿态：空闲时每 8.4 秒轮换，录音时认真听，发出消息后短暂打气 ──
  static const _idlePoses = ['curl', 'lateral', 'press', 'listen'];
  int _poseIdx = 0;
  bool _cheering = false;
  Timer? _poseTimer;
  Timer? _cheerTimer;

  String get _mascotPose {
    if (_recording) return 'listen';
    if (_cheering) return 'cheer';
    return _idlePoses[_poseIdx % _idlePoses.length];
  }

  @override
  void initState() {
    super.initState();
    _poseTimer = Timer.periodic(const Duration(milliseconds: 8400), (_) {
      if (!mounted || _recording || _cheering) return;
      setState(() => _poseIdx = (_poseIdx + 1) % _idlePoses.length);
    });
  }

  /// 用户发出消息后让 Lumi 打气约 3.8 秒。
  void _cheerBriefly() {
    _cheerTimer?.cancel();
    if (mounted) setState(() => _cheering = true);
    _cheerTimer = Timer(const Duration(milliseconds: 3800), () {
      if (mounted) setState(() => _cheering = false);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loadedNotices) {
      _loadedNotices = true;
      unawaited(_loadNotices());
      unawaited(_loadTodayHistory());
      unawaited(_loadHeroCare());
    }
  }

  Future<void> _loadHeroCare() async {
    try {
      final raw = await _mem.raw();
      UserProfile? profile;
      if (widget.profileLoader != null) {
        try {
          profile = await widget.profileLoader!.load();
        } catch (_) {}
      } else {
        try {
          final tp = await TrainingProfileStore.loadLocal();
          if (tp != null) {
            profile = UserProfile(
              gender: switch (tp.gender.trim()) {
                'female' || '女' => '女',
                'male' || '男' => '男',
                _ => null,
              },
              periodTrackingEnabled: tp.gender == 'male'
                  ? false
                  : (tp.gender == 'female' || tp.periodTrackingEnabled
                        ? tp.periodTrackingEnabled
                        : null),
            );
          }
        } catch (_) {}
      }
      PeriodStatusSummary? period;
      if (profile?.gender != '男' && profile?.periodTrackingEnabled != false) {
        try {
          period = await _periodStore.readStatus(_mem.userId, now: _now());
        } catch (_) {}
      }
      var hasUndoneToday = false;
      if (widget.planEditor != null) {
        try {
          final todayDesc = await _plan.describeToday();
          hasUndoneToday =
              todayDesc.isNotEmpty &&
              todayDesc != '未知' &&
              !todayDesc.contains('无排期') &&
              !todayDesc.contains('已完成');
        } catch (_) {}
      }
      if (!mounted) return;
      final copy = CareCueBuilder.buildHeroGreeting(
        rawMemory: raw,
        profile: profile,
        periodStatus: period,
        hasUndoneTodayPlan: hasUndoneToday,
        now: _now(),
      );
      setState(() => _heroCare = copy);
    } catch (_) {}
  }

  Future<void> _loadTodayHistory() async {
    try {
      final entries = await _history.loadToday(_mem.userId);
      if (!mounted || entries.isEmpty || _messages.isNotEmpty || _sending) {
        return;
      }
      setState(() {
        for (final e in entries) {
          _messages.add(
            _ChatMessage(
              role: e.role == 'coach' ? _ChatRole.coach : _ChatRole.user,
              text: e.text,
            ),
          );
        }
      });
    } catch (_) {}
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

  Future<void> _releaseVoiceOutput() async {
    _playEpoch++;
    final sink = _sinkInstance;
    final owned = widget.voiceSink == null;
    _sinkInstance = null;
    if (sink == null) return;
    try {
      await sink.flush();
      if (owned && sink is PcmPlayerSink) await sink.dispose();
    } catch (_) {}
  }

  @override
  void didUpdateWidget(AiCoachPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active && !widget.active) {
      ++_voiceRecordGen;
      if (_recording) {
        _recording = false;
        _voiceTurn?.cancel();
        _voiceTurn = null;
        unawaited(_micSub?.cancel());
        _micSub = null;
        unawaited(_recorder?.stop().catchError((Object _) => null));
        _pcm.clear();
      }
      unawaited(_releaseVoiceOutput());
    }
  }

  Future<void> _call() async {
    if (_callOpen) return;
    if (_recording) {
      _showComingSoon('请先结束这条语音，再打给 Lumi');
      return;
    }
    _callOpen = true;
    await _releaseVoiceOutput();
    if (!mounted) return;
    FocusScope.of(context).unfocus();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (ctx) =>
            widget.callBuilder?.call(ctx, CallMode.userInitiated) ??
            CallPage(mode: CallMode.userInitiated, editor: widget.planEditor),
      ),
    );
    _callOpen = false;
    if (mounted) {
      await _loadNotices();
      await _loadHeroCare();
    }
  }

  @override
  void dispose() {
    _poseTimer?.cancel();
    _cheerTimer?.cancel();
    _voiceTurn?.cancel();
    _voiceTurn = null;
    unawaited(_micSub?.cancel());
    unawaited(_recorder?.dispose());
    unawaited(_clientInstance?.dispose() ?? Future<void>.value());
    unawaited(_releaseVoiceOutput());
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
      final p = await _periodStore.readRecord(_mem.userId);
      return Object.hashAll([
        m.enabled,
        p?.startDate,
        p?.endDate,
        p?.note,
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
  CoachDataTools? _clientData;
  Future<CoachChatClient> _getClient() async {
    if (_clientData != null && !_clientData!.sameOwner) {
      _dropClient();
      _memorySvc = null;
      _periodStoreInstance = null;
      _todayStateInstance = null;
      _historyInstance = null;
    }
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

  Future<CoachChatClient> _buildClient() async {
    // context 只能在第一个 await 之前用，所以先取名字再读别的。
    final data = widget.dataTools ?? CoachDataTools();
    _clientData = data;
    Future<Map<String, Object?>> dispatch(String name, Map<String, Object?> args) async {
      if (!mounted || !identical(data, _clientData) || !data.sameOwner) {
        return {'ok': false, 'status': 'unavailable', 'reason': '会话已变更'};
      }
      if (CoachDataTools.handles(name)) {
        return data.handle(name, args, active: () => mounted && identical(data, _clientData));
      }
      return _onToolCall(name, args);
    }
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
    UserMemory? rawMemory;
    try {
      memory = await _mem.snapshot();
      rawMemory = await _mem.raw();
    } catch (_) {}
    String todayPlan = '未知';
    try {
      todayPlan = await _plan.describeToday();
    } catch (_) {}
    PeriodStatusSummary? periodSummary;
    if (profile.gender != '男' && profile.periodTrackingEnabled != false) {
      try {
        periodSummary = await _periodStore.readStatus(_mem.userId, now: _now());
      } catch (_) {}
    }
    final careCues = CareCueBuilder.buildCareCues(
      rawMemory: rawMemory,
      profile: profile,
      periodStatus: periodSummary,
      now: _now(),
    );

    if (!mounted || !identical(data, _clientData) || !data.sameOwner) {
      throw StateError('会话已变更');
    }
    final prompt = buildChatPrompt(
      profile: profile,
      memory: memory,
      todayPlan: todayPlan,
      periodStatus: periodSummary?.promptSummary,
      careCues: careCues,
      now: _now(),
    );
    final factory = widget.clientFactory;
    final client = factory != null
        ? factory(
            instructions: prompt,
            tools: _chatTools,
            onToolCall: dispatch,
          )
        : OmniChatClient(
            instructions: prompt,
            tools: _chatTools,
            onToolCall: dispatch,
          );
    if (memory.enabled && _messages.isNotEmpty) {
      client.seedHistory([
        for (final m in _messages)
          if (m.role == _ChatRole.user)
            (role: 'user', text: m.text)
          else if (m.role == _ChatRole.coach)
            (role: 'assistant', text: m.text),
      ]);
    }
    _clientInstance = client;
    return client;
  }

  /// 丢掉当前客户端，下一次发送会新建会话（重新读档案和记忆）。
  /// 只在连接已断或超时后才用：普通的服务端错误不该把对话上下文一起丢掉。
  void _dropClient() {
    _clientData = null;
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
  static final _chatTools = [
    for (final t in coachDataTools)
      {'type': 'function', 'name': t.name, 'description': t.description, 'parameters': t.parameters},
    ...memoryToolSchemas,
    noteTodayStateToolSchema,
    recordPeriodToolSchema,
    recallExerciseToolSchema,
    ...chatPlanToolSchemas,
    {'type': 'function', 'name': scheduleReminderTool.name, 'description': scheduleReminderTool.description, 'parameters': scheduleReminderTool.parameters},
  ];

  PlanTools? _planInstance;
  PlanTools get _plan =>
      _planInstance ??= PlanTools(widget.planEditor ?? PlanEditor());

  TodayCallStateStore? _todayStateInstance;
  TodayCallStateStore get _todayState =>
      _todayStateInstance ??= TodayCallStateStore.forMemory(
        _mem,
        override: widget.todayState,
        clock: widget.clock,
      );

  PeriodRecordStore? _periodStoreInstance;
  PeriodRecordStore get _periodStore =>
      _periodStoreInstance ??= PeriodRecordStore.forMemory(
        _mem,
        override: widget.periodStore,
        clock: widget.clock,
      );

  ChatHistoryStore? _historyInstance;
  ChatHistoryStore get _history =>
      _historyInstance ??= ChatHistoryStore.forMemory(
        _mem,
        override: widget.historyStore,
        clock: widget.clock,
      );

  /// 静默预热 Live 连接（录音说话期间或对话进行中点输入框时提前握手，失败静默忽略）。
  void _warmUpSilently() {
    if (_sending || !mounted) return;
    unawaited(() async {
      try {
        final client = await _getClient();
        if (!mounted) return;
        await client.warmUp();
      } catch (_) {}
    }());
  }

  Future<Map<String, Object?>> _onToolCall(
    String name,
    Map<String, Object?> args,
  ) async {
    linaLog('chat', '教练调用 $name');
    switch (name) {
      case 'schedule_reminder_call':
        return CoachReminder.forUser(_mem.userId).schedule(args);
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
      case 'note_today_state':
        final stateText = '${args['text'] ?? ''}'.trim();
        if (stateText.isEmpty) {
          return {'ok': false, 'reason': '没有要记的内容'};
        }
        if (!await _todayState.save(userId: _mem.userId, text: stateText)) {
          return {'ok': false, 'reason': '当前无法记录临时状态'};
        }
        return {'ok': true};
      case 'record_period_status':
        final action = '${args['action'] ?? ''}'.trim().toLowerCase();
        if (action != 'start' && action != 'end') {
          return {'ok': false, 'reason': '未指明经期开始还是结束'};
        }
        final PeriodStatusSummary summary;
        if (action == 'start') {
          final rawDay = args['day_index'];
          final dayIndex = rawDay is num
              ? rawDay.toInt()
              : (int.tryParse('${rawDay ?? ''}') ?? 1);
          final note = '${args['note'] ?? ''}'.trim();
          summary = await _periodStore.markStart(
            userId: _mem.userId,
            dayIndex: dayIndex,
            note: note.isEmpty ? null : note,
            now: _now(),
          );
        } else {
          summary = await _periodStore.markEnd(userId: _mem.userId, now: _now());
        }
        _builtMemoryMark = await _memoryMark();
        unawaited(_loadHeroCare());
        return {'ok': true, 'status': summary.badgeLabel};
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
      return {'ok': true, 'summary': c.summary, 'note': '训练排期已保存。自动提醒还需满足提前量、开关与免打扰设置。'};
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
    _cheerBriefly();

    int? streamingIndex;
    void onDelta(String partial) {
      if (!mounted) return;
      final shown = _plain(partial);
      if (shown.isEmpty) return;
      setState(() {
        if (streamingIndex == null) {
          streamingIndex = _messages.length;
          _messages.add(_ChatMessage(role: _ChatRole.coach, text: shown));
          _streaming = true;
        } else if (streamingIndex! < _messages.length) {
          _messages[streamingIndex!] = _ChatMessage(
            role: _ChatRole.coach,
            text: shown,
          );
        }
      });
      _scrollToBottom();
    }

    try {
      final client = await _getClient();
      final reply = await client.askText(text, onTextDelta: onDelta);
      // 只记长度不记内容：用来确认这条消息真的走了模型。
      linaLog('chat', '教练回复 ${reply.length} 字');
      if (!mounted) return;
      final finalShown = _plain(reply);
      setState(() {
        if (streamingIndex != null && streamingIndex! < _messages.length) {
          _messages[streamingIndex!] = _ChatMessage(
            role: _ChatRole.coach,
            text: finalShown,
          );
        } else {
          _messages.add(_ChatMessage(role: _ChatRole.coach, text: finalShown));
        }
      });
      unawaited(
        _history.appendTurn(
          userId: _mem.userId,
          userText: text,
          coachText: finalShown,
        ),
      );
    } catch (e) {
      // 失败时不能用本地话术顶替教练：只告诉用户没发出去，由他决定重试。
      linaLog('chat', '文字提问失败：${e.runtimeType}: $e');
      if (_shouldDropClient(e)) _dropClient();
      if (!mounted) return;
      setState(() {
        if (streamingIndex != null && streamingIndex! < _messages.length) {
          _messages.removeAt(streamingIndex!);
        }
        _messages.add(
          _ChatMessage(
            role: _ChatRole.system,
            text: '我这边没连上，这条没发出去，你再发一次',
            retryText: text,
          ),
        );
      });
    } finally {
      if (mounted) {
        setState(() {
          _sending = false;
          _streaming = false;
        });
      }
      _scrollToBottom();
    }
  }

  Future<void> _toggleRecording() async {
    if (_sending) return;
    if (_recording) {
      await _stopRecording();
      return;
    }

    if (!mounted || !widget.active || _callOpen) return;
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
      // A previous reply may still be in the native queue even after its text
      // finished. Clear it before opening the chat mic, not after recording.
      await _releaseVoiceOutput();
      if (!mounted || !widget.active || _callOpen) return;
      final recGen = ++_voiceRecordGen;
      final stream = await recorder.startStream(
        // 按住说话期间没有播放，不需要回声消除：录音用默认音源（DEFAULT），
        // 不走语音通话通道、不开系统 AEC/降噪以免损伤音质。
        // 16kHz 16bit 单声道推给实时会话。
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: 16000,
          numChannels: 1,
          audioInterruption: AudioInterruptionMode.none,
          androidConfig: AndroidRecordConfig(
            audioManagerMode: AudioManagerMode.modeNormal,
            speakerphone: false,
          ),
        ),
      );
      if (!mounted || !widget.active || _callOpen || recGen != _voiceRecordGen) {
        await recorder.stop();
        return;
      }
      _pcm = BytesBuilder(copy: false);
      _voiceDeltaSink = null;
      _voiceUserTranscriptSink = null;
      _voiceTurn?.cancel();
      _voiceTurn = null;
      _micSub = stream.listen((chunk) {
        final turn = _voiceTurn;
        if (turn != null) {
          turn.addAudio(chunk);
        } else {
          _pcm.add(chunk);
        }
      });
      if (mounted) setState(() => _recording = true);
      // 录音开始同步建连并开启边录边推回合，消除松手后的 1x 倍速重放等待。
      unawaited(() async {
        try {
          final client = await _getClient();
          if (!mounted || !_recording || recGen != _voiceRecordGen) return;
          final turn = client.startAudioTurn(
            speak: _newVoiceOutput(),
            onTextDelta: (partial) => _voiceDeltaSink?.call(partial),
            onUserTranscript: (heard) => _voiceUserTranscriptSink?.call(heard),
          );
          final pending = _pcm.takeBytes();
          if (pending.isNotEmpty) turn.addAudio(pending);
          _voiceTurn = turn;
        } catch (_) {}
      }());
    } catch (error) {
      _showComingSoon('麦克风没打开：$error');
    }
  }

  Future<void> _stopRecording() async {
    if (!_recording) return;
    _voiceRecordGen++;
    setState(() => _recording = false);

    await _micSub?.cancel();
    _micSub = null;
    try {
      await _recorder?.stop();
    } catch (_) {
      // 停止录音失败也继续尝试发送已收到的数据。
    }

    final turn = _voiceTurn;
    _voiceTurn = null;
    final leftover = _pcm.takeBytes();
    if (turn != null && leftover.isNotEmpty) {
      turn.addAudio(leftover);
    }
    final totalBytes = turn != null ? turn.recordedBytes : leftover.length;
    if (totalBytes < 6400) {
      turn?.cancel();
      _showComingSoon('说话时间太短，再试一次');
      return;
    }
    await _sendVoice(leftover, streamingTurn: turn, totalBytes: totalBytes);
  }

  Future<void> _sendVoice(
    Uint8List fallbackPcm, {
    CoachAudioTurn? streamingTurn,
    int? totalBytes,
  }) async {
    late int userMsgIndex;
    var userLabel = '🎤 语音提问';
    setState(() {
      userMsgIndex = _messages.length;
      _messages.add(_ChatMessage(role: _ChatRole.user, text: userLabel));
      _sending = true;
    });
    _scrollToBottom();
    _cheerBriefly();

    int? streamingIndex;
    void onDelta(String partial) {
      if (!mounted) return;
      final shown = _plain(partial);
      if (shown.isEmpty) return;
      setState(() {
        if (streamingIndex == null) {
          streamingIndex = _messages.length;
          _messages.add(_ChatMessage(role: _ChatRole.coach, text: shown));
          _streaming = true;
        } else if (streamingIndex! < _messages.length) {
          _messages[streamingIndex!] = _ChatMessage(
            role: _ChatRole.coach,
            text: shown,
          );
        }
      });
      _scrollToBottom();
    }

    _voiceDeltaSink = onDelta;
    _voiceUserTranscriptSink = (heard) {
      if (!mounted || heard.isEmpty || userMsgIndex >= _messages.length) return;
      userLabel = '🎤 $heard';
      setState(() {
        _messages[userMsgIndex] = _ChatMessage(
          role: _ChatRole.user,
          text: userLabel,
        );
      });
    };

    try {
      // 语音提问：回复边生成边用 Lumi 的声音播出来。
      _stopVoice();
      final bytes = totalBytes ?? fallbackPcm.length;
      linaLog('chat', '语音提问：录到 ${bytes ~/ 32} 毫秒');
      final String reply;
      if (streamingTurn != null) {
        reply = await streamingTurn.finish();
      } else {
        final client = await _getClient();
        reply = await client.askAudio(
          fallbackPcm,
          speak: _newVoiceOutput(),
          onTextDelta: onDelta,
        );
      }
      linaLog('chat', '教练回复 ${reply.length} 字');
      if (!mounted) return;
      final finalShown = _plain(reply);
      setState(() {
        if (streamingIndex != null && streamingIndex! < _messages.length) {
          _messages[streamingIndex!] = _ChatMessage(
            role: _ChatRole.coach,
            text: finalShown,
          );
        } else {
          _messages.add(_ChatMessage(role: _ChatRole.coach, text: finalShown));
        }
      });
      unawaited(
        _history.appendTurn(
          userId: _mem.userId,
          userText: userLabel,
          coachText: finalShown,
        ),
      );
    } catch (e) {
      streamingTurn?.cancel();
      linaLog('chat', '语音提问失败：${e.runtimeType}: $e');
      // 失败前可能已经播出了半句回复，先停掉。
      _stopVoice();
      if (_shouldDropClient(e)) _dropClient();
      if (!mounted) return;
      setState(() {
        if (streamingIndex != null && streamingIndex! < _messages.length) {
          _messages.removeAt(streamingIndex!);
        }
        _messages.add(
          const _ChatMessage(
            role: _ChatRole.system,
            text: '这段语音我没收到，再说一次，或者直接打字',
          ),
        );
      });
    } finally {
      _voiceDeltaSink = null;
      _voiceUserTranscriptSink = null;
      if (mounted) {
        setState(() {
          _sending = false;
          _streaming = false;
        });
      }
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

  Future<void> _showHistorySheet() async {
    FocusScope.of(context).unfocus();
    final archives = await _history.listAll(_mem.userId);
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Lumi.canvas,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) {
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.65,
          minChildSize: 0.4,
          maxChildSize: 0.9,
          builder: (ctx, scrollCtrl) {
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 14, 12, 8),
                  child: Row(
                    children: [
                      const Text(
                        '历史对话',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: Lumi.ink,
                        ),
                      ),
                      const Spacer(),
                      if (_messages.isNotEmpty && !_sending && !_recording)
                        TextButton(
                          onPressed: () {
                            Navigator.of(ctx).pop();
                            setState(_messages.clear);
                            _dropClient();
                          },
                          child: const Text('开启新对话'),
                        ),
                      if (archives.isNotEmpty)
                        TextButton(
                          onPressed: () async {
                            await _history.clearAll(_mem.userId);
                            if (mounted) {
                              setState(_messages.clear);
                              _dropClient();
                            }
                            if (ctx.mounted) Navigator.of(ctx).pop();
                          },
                          child: const Text(
                            '清空记录',
                            style: TextStyle(color: _danger),
                          ),
                        ),
                    ],
                  ),
                ),
                const Divider(height: 1, color: Lumi.hairline),
                Expanded(
                  child: archives.isEmpty
                      ? const Center(
                          child: Padding(
                            padding: EdgeInsets.all(28),
                            child: Text(
                              '还没有保存的历史对话，先和 Lumi 聊两句吧',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: _hint, fontSize: 13),
                            ),
                          ),
                        )
                      : ListView.builder(
                          controller: scrollCtrl,
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                          itemCount: archives.length,
                          itemBuilder: (_, idx) {
                            final day = archives[idx];
                            final isToday = day.dateKey == _history.todayKey;
                            return Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              decoration: BoxDecoration(
                                color: Lumi.surface,
                                borderRadius: BorderRadius.circular(
                                  Lumi.radiusMd,
                                ),
                                border: Border.all(color: Lumi.hairline),
                              ),
                              child: ExpansionTile(
                                initiallyExpanded: idx == 0,
                                shape: const Border(),
                                collapsedShape: const Border(),
                                title: Text(
                                  isToday ? '今天（${day.dateKey}）' : day.dateKey,
                                  style: const TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: Lumi.ink,
                                  ),
                                ),
                                subtitle: Text(
                                  day.entries.last.text,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: Lumi.inkSecondary,
                                  ),
                                ),
                                childrenPadding: const EdgeInsets.fromLTRB(
                                  14,
                                  0,
                                  14,
                                  12,
                                ),
                                children: [
                                  for (final item in day.entries)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 8),
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            item.role == 'coach'
                                                ? '$coachDisplayName：'
                                                : '我：',
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600,
                                              color: item.role == 'coach'
                                                  ? _brandInk
                                                  : Lumi.ink,
                                            ),
                                          ),
                                          Expanded(
                                            child: Text(
                                              item.text,
                                              style: const TextStyle(
                                                fontSize: 12,
                                                color: Lumi.ink,
                                                height: 1.5,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            );
          },
        );
      },
    );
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
        value: SystemUiOverlayStyle.dark.copyWith(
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
        14,
      ),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Lumi.skyTint, Lumi.canvas],
        ),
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
                    color: Lumi.ink,
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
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
                onTap: _showHistorySheet,
              ),
            ],
          ),
          const SizedBox(height: 10),
          LumiMedallion(pose: _mascotPose, size: 120),
          Transform.translate(
            offset: const Offset(0, -12),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 3.5),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: Lumi.hairline),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x140F1C34),
                    blurRadius: 14,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: const Text(
                'Lumi',
                style: TextStyle(
                  color: Lumi.ink,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            _heroCare.title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Lumi.ink,
              fontSize: 20,
              fontWeight: FontWeight.w600,
              letterSpacing: -0.3,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _heroCare.subtitle,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Lumi.inkSecondary,
              fontSize: 12.5,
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
          for (final question in _heroCare.suggestions) ...[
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
        if (_sending && !_streaming) const _TypingBubble(),
      ],
    );
  }

  Widget _buildComposer(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: Lumi.surface,
        border: Border(top: BorderSide(color: Lumi.hairline)),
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
                  color: _recording ? Colors.white : Lumi.ink,
                ),
                style: IconButton.styleFrom(
                  backgroundColor: _recording ? _danger : Lumi.subtle,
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
                  onTap: () {
                    if (_messages.isNotEmpty &&
                        _messages.last.role == _ChatRole.coach) {
                      _warmUpSilently();
                    }
                  },
                  onSubmitted: (_) => _send(),
                  style: const TextStyle(fontSize: 13, color: _ink),
                  decoration: InputDecoration(
                    hintText: '和 $coachDisplayName 说点什么…',
                    hintStyle: const TextStyle(color: _hint, fontSize: 13),
                    filled: true,
                    fillColor: Lumi.subtle,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(Lumi.radiusPill),
                      borderSide: BorderSide.none,
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(Lumi.radiusPill),
                      borderSide: BorderSide.none,
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(Lumi.radiusPill),
                      borderSide: const BorderSide(color: _brand, width: 1.2),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Material(
                color: (_sending || _recording) ? _hint : Lumi.ctaBottom,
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
      icon: Icon(icon, size: 19, color: Lumi.ink),
      style: IconButton.styleFrom(
        fixedSize: const Size(38, 38),
        backgroundColor: Lumi.surface,
        side: const BorderSide(color: Lumi.hairline),
        shape: const CircleBorder(),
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
      color: Lumi.surface,
      clipBehavior: Clip.antiAlias,
      elevation: 0,
      shadowColor: const Color(0x10163266),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Lumi.radiusMd),
        side: const BorderSide(color: Lumi.hairline),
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
              topLeft: Radius.circular(18),
              topRight: Radius.circular(18),
              bottomLeft: Radius.circular(18),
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
          const LumiAvatar(size: 28),
          const SizedBox(width: 8),
          Flexible(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: Lumi.surface,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(4),
                  topRight: Radius.circular(18),
                  bottomLeft: Radius.circular(18),
                  bottomRight: Radius.circular(18),
                ),
                border: Border.all(color: Lumi.hairline),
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
          const LumiAvatar(size: 28),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: Lumi.hairline),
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
        color: missed ? Lumi.warmSoft : Lumi.skyTint,
        borderRadius: BorderRadius.circular(Lumi.radiusMd),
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
                color: missed ? Lumi.warm : Lumi.skyTintInk,
              ),
              const SizedBox(width: 6),
              Text(
                missed ? '未接来电' : '电话',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: missed ? Lumi.warm : Lumi.skyTintInk,
                ),
              ),
              const Spacer(),
              Text(
                _time(notice.at),
                style: const TextStyle(fontSize: 11, color: Lumi.inkMuted),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            notice.text,
            style: const TextStyle(fontSize: 14, color: Lumi.ink, height: 1.4),
          ),
          for (final line in notice.lines)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                line,
                style: const TextStyle(
                  fontSize: 13,
                  color: Lumi.inkSecondary,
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
