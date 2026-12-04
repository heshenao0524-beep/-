import '../../app/training_activity.dart';
import '../../call/reminder_brief.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_session.dart';
import '../../call/call_models.dart';
import '../../call/call_session.dart';
import '../../call/chat_inbox.dart';
import '../../call/plan_editor.dart';
import '../../call/ringer.dart';
import '../../memory/memory_provider.dart';
import '../../memory/memory_service.dart';
import '../../memory/prefs_key_value_store.dart';
import '../../coach/coach_identity.dart';
import '../../app/lumi_design.dart';

/// 电话页：用户主动打（对话页的电话按钮）和提醒来电共用同一个页面。
///
/// 页面只负责显示和把按钮接到 [CallSession] 上；通话规则都在控制器里。
class CallPage extends StatefulWidget {
  const CallPage({
    super.key,
    this.mode = CallMode.userInitiated,
    this.trainingTime,
    this.todayPlan,
    this.reminderBrief,
    this.sessionStarter,
    this.memory,
    this.inbox,
    this.editor,
    this.trainingInProgress,
    this.onMissed,
    this.ringer,
  });

  final CallMode mode;

  /// 接通前的回铃音。默认真实播放；测试传入假的。
  final Ringer? ringer;

  /// 提醒来电里要提醒的训练时间，如“19:00”。
  final String? trainingTime;
  final String? todayPlan;

  /// 提醒来电要说的事实（部位、时长、几点、还有多久）。为空时只说该训练了。
  final Future<ReminderBrief?> Function()? reminderBrief;

  /// 创建通话。默认连真实服务；测试传入假的。
  final Future<CallSession> Function(CallPageArgs args)? sessionStarter;
  final MemoryService? memory;
  final ChatInbox? inbox;
  final PlanEditor? editor;
  final bool Function()? trainingInProgress;

  /// 提醒来电没人说话（没接）。
  final void Function()? onMissed;

  @override
  State<CallPage> createState() => _CallPageState();
}

/// 传给 [CallPage.sessionStarter] 的参数。
class CallPageArgs {
  const CallPageArgs({
    required this.mode,
    required this.callId,
    required this.memory,
    required this.inbox,
    required this.editor,
    required this.onPhase,
    required this.onSafety,
    required this.onMissed,
    this.trainingTime,
    this.todayPlan,
    this.trainingInProgress,
    this.fallbackNickname,
  });

  final CallMode mode;
  final String callId;
  final MemoryService memory;
  final ChatInbox inbox;
  final PlanEditor editor;
  final void Function(CallPhase) onPhase;
  final void Function(String) onSafety;
  final void Function() onMissed;
  final String? trainingTime;
  final String? todayPlan;
  final bool Function()? trainingInProgress;
  final String? fallbackNickname;
}

class _CallPageState extends State<CallPage> {
  CallSession? _session;
  CallPhase _phase = CallPhase.connecting;
  bool _muted = false;
  bool _started = false;
  Duration _elapsed = Duration.zero;
  Timer? _tick;
  DateTime? _since;
  String? _failure;
  String? _safetyNote;
  List<AppliedChange> _applied = const [];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    unawaited(_begin());
  }

  Ringer get _ringer => widget.ringer ?? const SystemRinger();

  Future<void> _begin() async {
    // 主动打电话：接通前放回铃音。提醒来电是用户接起来的，不用再响。
    if (widget.mode == CallMode.userInitiated) {
      unawaited(_ringer.startRingback());
    }
    String userId = '';
    String? name;
    try {
      final s = AppSessionScope.of(context);
      userId = s.id;
      name = s.name;
    } catch (_) {}

    final memory = widget.memory ?? MemoryProvider.forUser(userId);
    final inbox =
        widget.inbox ?? ChatInbox(store: PrefsKeyValueStore(), userId: userId);
    final args = CallPageArgs(
      mode: widget.mode,
      callId: DateTime.now().microsecondsSinceEpoch.toString(),
      memory: memory,
      inbox: inbox,
      editor: widget.editor ?? PlanEditor(),
      trainingTime: widget.trainingTime,
      todayPlan: widget.todayPlan,
      trainingInProgress:
          widget.trainingInProgress ?? () => TrainingActivity.inProgress.value,
      fallbackNickname: name,
      onPhase: _onPhase,
      onSafety: (t) {
        if (mounted) {
          setState(() => _safetyNote = '听你说不舒服，先停下来歇一歇。要是一直不好，去看看医生。');
        }
      },
      onMissed: () => widget.onMissed?.call(),
    );
    ReminderBrief? brief;
    try {
      brief = await widget.reminderBrief?.call();
    } catch (_) {}
    try {
      final starter = widget.sessionStarter;
      final session = starter != null
          ? await starter(args)
          : await CallSession.start(
              mode: args.mode,
              callId: args.callId,
              memory: args.memory,
              inbox: args.inbox,
              editor: args.editor,
              trainingTime: args.trainingTime,
              todayPlan: args.todayPlan,
              reminderBrief: brief,
              trainingInProgress: args.trainingInProgress,
              fallbackNickname: args.fallbackNickname,
              onPhase: args.onPhase,
              onSafety: args.onSafety,
              onMissed: args.onMissed,
            );
      if (!mounted) {
        await session.dispose();
        return;
      }
      _session = session;
      if (session.controller.phase != CallPhase.connecting) {
        unawaited(_ringer.stopRingback());
      }
      setState(() => _phase = session.controller.phase);
      if (session.controller.phase == CallPhase.ended) {
        _onPhase(CallPhase.ended);
      }
    } catch (_) {
      unawaited(_ringer.stopRingback());
      if (mounted) {
        setState(() {
          _phase = CallPhase.ended;
          _failure = '电话没打通，你看看网络，我们再试一次';
        });
      }
    }
  }

  void _onPhase(CallPhase p) {
    if (p != CallPhase.connecting) unawaited(_ringer.stopRingback());
    if (!mounted) return;
    if (p == CallPhase.active) _everConnected = true;
    if (p == CallPhase.active && _since == null) {
      _since = DateTime.now();
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted && _since != null) {
          setState(() => _elapsed = DateTime.now().difference(_since!));
        }
      });
    }
    if (p == CallPhase.ended) {
      _tick?.cancel();
      final c = _session?.controller;
      _applied = c?.applied ?? const [];
      if (!_everConnected) _failure = '电话没打通，你看看网络，我们再试一次';
    }
    setState(() => _phase = p);
    // 通话结束直接回到上一页，不停在结束页等用户点“完成”。
    // 改了计划的说明已经落到 AI 教练对话里。没打通时留在这里说明原因。
    if (p == CallPhase.ended && _everConnected) {
      // 挂断音，像真电话一样。没接通的不放。
      if (!_hungUpTone) {
        _hungUpTone = true;
        unawaited(_ringer.hangUp());
      }
      unawaited(_leave());
    }
  }

  bool _left = false;

  /// 电话接通过没有。没接通就结束（连不上）时留在页面上说明原因，不自动退出。
  /// 不能靠结束原因判断：连不上时“已结束”在会话对象交回来之前就报上来了。
  bool _everConnected = false;
  bool _hungUpTone = false;

  Future<void> _leave() async {
    if (_left) return;
    _left = true;
    await WidgetsBinding.instance.endOfFrame; // 等 canPop 变为 true
    if (mounted) await Navigator.of(context).maybePop();
  }

  @override
  void dispose() {
    unawaited(_ringer.stopRingback());
    _tick?.cancel();
    unawaited(_session?.dispose() ?? Future<void>.value());
    super.dispose();
  }

  Future<void> _hangUp() async {
    final s = _session;
    if (s == null || _phase == CallPhase.ended) {
      if (mounted) await _leave();
      return;
    }
    await s.hangUp();
    if (!mounted) return;
    _onPhase(CallPhase.ended);
  }

  bool _leaving = false;

  /// 通话中按返回：先挂断，让约定的改动落下去，再离开页面。
  ///
  /// 挂断完成后页面状态变为已结束，canPop 随之为 true，再 pop 就会真的离开。
  /// 用 [_leaving] 防止连续按返回时重复挂断。
  Future<void> _hangUpThenLeave() async {
    if (_leaving) return;
    _leaving = true;
    try {
      final s = _session;
      if (s != null && _phase != CallPhase.ended) {
        await s.hangUp();
        if (!mounted) return;
        _onPhase(CallPhase.ended);
      }
      if (!mounted) return;
      // 只离开一次：挂断时 _onPhase 已经发起离开，这里不能再 pop 一次，
      // 否则会把通话页下面的页面也关掉。
      await _leave();
    } finally {
      _leaving = false;
    }
  }

  void _toggleMute() {
    final s = _session;
    if (s == null) return;
    setState(() {
      _muted = !_muted;
      s.setMuted(_muted);
    });
  }

  String get _statusText {
    if (_failure != null) return _failure!;
    return switch (_phase) {
      CallPhase.connecting =>
        widget.mode == CallMode.reminder ? '来电中…' : '正在拨号…',
      CallPhase.active =>
        _muted ? '你已静音，$coachDisplayName 听不到你' : _clock(_elapsed),
      CallPhase.ending => '马上挂电话了…',
      CallPhase.ended => '通话已结束',
    };
  }

  static String _clock(Duration d) {
    final m = (d.inSeconds ~/ 60).toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final ended = _phase == CallPhase.ended;
    return PopScope(
      // 通话中返回等同挂断，先挂断再离开，保证约定的改动不丢。
      canPop: ended,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        // 已经结束时 canPop 为 true，不会走到这里；这里只处理通话中的返回。
        unawaited(_hangUpThenLeave());
      },
      child: Scaffold(
        backgroundColor: Lumi.darkCanvas,
        body: AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle.light.copyWith(
            statusBarColor: Colors.transparent,
          ),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Column(
                children: [
                  const SizedBox(height: 40),
                  _avatar(),
                  const SizedBox(height: 22),
                  const Text(
                    coachDisplayName,
                    key: ValueKey('call-name'),
                    style: TextStyle(
                      color: Lumi.darkInk,
                      fontSize: 26,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.3,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _statusText,
                    key: const ValueKey('call-status'),
                    style: TextStyle(
                      color: _failure != null ? Lumi.warm : Lumi.darkAccent,
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      fontFeatures: Lumi.numFontFeatures,
                    ),
                  ),
                  if (_safetyNote != null) ...[
                    const SizedBox(height: 18),
                    Container(
                      key: const ValueKey('call-safety'),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0x33D96B27),
                        borderRadius: BorderRadius.circular(Lumi.radiusMd),
                      ),
                      child: Text(
                        _safetyNote!,
                        style: const TextStyle(
                          color: Color(0xFFFFB27F),
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                  const Spacer(),
                  if (ended) _summary() else _controls(),
                  const SizedBox(height: 36),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 通话状态对应的姿态：接通后认真听；静音 / 刚连上时活动一下；挂断中打气。
  String get _mascotPose => switch (_phase) {
    CallPhase.active => _muted ? 'curl' : 'listen',
    CallPhase.ending => 'press',
    CallPhase.ended => 'curl',
    _ => 'press',
  };

  Widget _avatar() => SizedBox(
    width: 220,
    height: 220,
    child: Stack(
      alignment: Alignment.center,
      children: [
        for (final d in const [210.0, 176.0])
          Container(
            width: d,
            height: d,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: Lumi.darkAccent.withValues(alpha: 0.22),
              ),
            ),
          ),
        LumiMedallion(pose: _mascotPose, size: 150, dark: true),
      ],
    ),
  );

  Widget _controls() {
    final canAct = _phase == CallPhase.active || _phase == CallPhase.ending;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _round(
          key: const ValueKey('call-mute'),
          icon: _muted ? Icons.mic_off : Icons.mic,
          label: _muted ? '取消静音' : '静音',
          onTap: canAct ? _toggleMute : null,
          color: const Color(0x2EFFFFFF),
        ),
        _round(
          key: const ValueKey('call-hangup'),
          icon: Icons.call_end,
          label: '挂断',
          onTap: _hangUp,
          color: Lumi.danger,
          big: true,
        ),
        _round(
          key: const ValueKey('call-speaker'),
          icon: _speaker ? Icons.volume_up_rounded : Icons.phone_in_talk,
          label: _speaker ? '外放' : '听筒',
          onTap: canAct ? _toggleSpeaker : null,
          color: _speaker ? const Color(0x47FFFFFF) : const Color(0x2EFFFFFF),
        ),
      ],
    );
  }

  /// 默认外放（用户多数把手机放下说话）。点一下切到听筒，贴耳听。
  bool _speaker = true;

  Future<void> _toggleSpeaker() async {
    final next = !_speaker;
    setState(() => _speaker = next);
    final ok = await _ringer.setSpeaker(next);
    final actual = ok ? next : !next;
    _session?.setSpeaker(actual);
    if (!ok && mounted) setState(() => _speaker = actual);
  }

  Widget _round({
    required Key key,
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
    required Color color,
    bool big = false,
  }) {
    final size = big ? 76.0 : 64.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          key: key,
          color: onTap == null ? color.withValues(alpha: 0.4) : color,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: size,
              height: size,
              child: Icon(icon, color: Colors.white, size: big ? 34 : 28),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          label,
          style: const TextStyle(color: Lumi.darkInkSoft, fontSize: 13),
        ),
      ],
    );
  }

  /// 通话结束后：如果有计划改动，说明改了什么；没有改动就只有一个关闭按钮。
  Widget _summary() {
    final changes = _applied;
    return Column(
      key: const ValueKey('call-summary'),
      children: [
        if (changes.isNotEmpty) ...[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Lumi.darkSurface,
              border: Border.all(color: Lumi.darkBorder),
              borderRadius: BorderRadius.circular(Lumi.radiusMd),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '这通电话里，我们改了计划',
                  style: TextStyle(
                    color: Lumi.darkInk,
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 8),
                for (final r in changes)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      r.ok ? r.change.summary : '没改成：${r.change.summary}',
                      key: ValueKey('call-change-${r.change.scheduleId}'),
                      style: TextStyle(
                        color: r.ok
                            ? Lumi.darkInkSoft
                            : const Color(0xFFFFB27F),
                        height: 1.4,
                      ),
                    ),
                  ),
                const SizedBox(height: 4),
                const Text(
                  '详情我已经发到和 $coachDisplayName 的对话里了',
                  style: TextStyle(color: Lumi.darkInkSoft, fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
        ],
      ],
    );
  }
}
