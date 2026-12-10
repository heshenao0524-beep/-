import '../../app/app_session.dart';
import '../../call/reminder_brief.dart';
import '../../utils/lina_log.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../../api/business/schedule_api.dart';
import '../../call/call_models.dart';
import '../../call/chat_inbox.dart';
import '../../call/incoming_call_watcher.dart';
import '../../call/plan_tools.dart';
import '../../call/reminder_notification.dart';
import '../../call/reminder_planner.dart';
import '../../call/reminder_scheduler.dart';
import '../../call/reminder_settings_store.dart';
import '../../call/reminder_system.dart';
import '../../call/ringer.dart';
import '../../memory/prefs_key_value_store.dart';
import 'call_page.dart';
import 'incoming_call_dialog.dart';

/// 提醒来电的宿主：包在 App 主界面外面，持有调度器和前台来电观察者。
///
/// 做三件事：
/// 1. 启动时、App 回到前台时、通话挂断后，按最新排期重排提醒。
/// 2. App 在前台到点时弹出来电弹窗，接听进入通话页（提醒来电模式）。
/// 3. 没人接或拒接，在对话框留一条未接来电，不重拨。
///
/// 后台和锁屏时的来电由 [ReminderBackend] 安排系统通知。
class ReminderHost extends StatefulWidget {
  const ReminderHost({
    super.key,
    required this.child,
    this.userId = '',
    this.settings,
    this.settingsStore,
    this.scheduler,
    this.system,
    this.ringer,
    this.scheduleApi,
    this.inbox,
    this.callBuilder,
    this.callBuilderWithMissed,
    this.now,
  });

  final Widget child;
  final String userId;

  /// 固定使用这份设置（测试用）。为空时从 [settingsStore] 读，并跟随用户的修改。
  final ReminderSettings? settings;

  /// 用户保存的设置。默认存本机。
  final ReminderSettingsStore? settingsStore;
  final ReminderScheduler? scheduler;

  /// 系统通知能力（后台和锁屏来电）。为空时只有 App 在前台才会响。
  final ReminderSystem? system;

  /// 应用内来电时响铃。默认用手机铃声；测试传入假的。
  final Ringer? ringer;

  /// 读排期的接口，默认走真实后端。
  final ScheduleApi? scheduleApi;
  final ChatInbox? inbox;

  /// 打开电话页。默认真实的通话页。
  final Widget Function(BuildContext, CallMode, String trainingTime)?
  callBuilder;

  /// 同 [callBuilder]，但把“接通后一直没开口”的未接回调也交给调用方（测试用）。
  final Widget Function(
    BuildContext,
    CallMode,
    String trainingTime,
    VoidCallback onMissed,
  )?
  callBuilderWithMissed;
  final DateTime Function()? now;

  @override
  State<ReminderHost> createState() => _ReminderHostState();
}

class _ReminderHostState extends State<ReminderHost>
    with WidgetsBindingObserver {
  late final ReminderScheduler _scheduler;
  late final ChatInbox _inbox;
  late final IncomingCallWatcher _watcher;
  bool _dialogOpen = false;
  late final ReminderSettingsStore _settingsStore;
  ReminderSettings _settings = const ReminderSettings();
  StreamSubscription<ReminderSettings>? _settingsSub;
  StreamSubscription<TappedReminder>? _tapSub;
  StreamSubscription<void>? _scheduleSub;
  bool _callOpen = false;
  Timer? _tapTimeout;

  Ringer get _ringer => widget.ringer ?? const SystemRinger();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scheduler =
        widget.scheduler ??
        ReminderScheduler(
          backend: widget.system?.backend ?? NoopReminderBackend(),
          api: widget.scheduleApi,
        );
    _inbox =
        widget.inbox ??
        ChatInbox(store: PrefsKeyValueStore(), userId: widget.userId);
    _watcher = IncomingCallWatcher(
      now: widget.now,
      onIncoming: _showIncoming,
      onMissed: _recordMissed,
    );
    final initialState = WidgetsBinding.instance.lifecycleState;
    _watcher.setForeground(initialState == null || initialState == AppLifecycleState.resumed);
    _settingsStore =
        widget.settingsStore ?? ReminderSettingsStore.forUser(widget.userId);
    // 用户在设置里改了，立刻按新设置重排，不用等下次回到前台。
    _settingsSub = _settingsStore.changes.listen((v) {
      _settings = v;
      unawaited(refresh());
    });
    _tapSub = widget.system?.taps.listen(_onTap);
    // 别处改了排期（对话里改时间、通话挂断后）：立刻按新时间重排来电。
    _scheduleSub = ScheduleChanges.stream.listen((_) {
      linaLog('remind', '排期变了，重排来电');
      unawaited(refresh());
    });
    // 退出登录：取消已排好的系统来电通知，不能让上一个人的提醒在登出后还响。
    AppSession.onClearSession.add(_scheduler.cancelAll);
    unawaited(_start());
  }

  Future<void> _start() async {
    if (widget.settings != null) {
      _settings = widget.settings!;
    } else {
      try {
        _settings = await _settingsStore.load();
      } catch (_) {
        _settings = const ReminderSettings();
      }
    }
    if (mounted) await refresh();
    // 点通知冷启动 App：等排期和界面就绪后再处理那次点击。
    final sys = widget.system;
    if (sys != null) {
      TappedReminder? tap;
      try {
        tap = await sys.launchTap();
      } catch (_) {}
      if (tap != null && mounted) _onTap(tap);
    }
  }

  /// 用户点了系统来电通知。还来得及就接听，太晚了记未接，不打开通话。
  void _onTap(TappedReminder t) {
    if (!mounted) return;
    linaLog('remind', '用户点了来电通知（训练 ${t.trainingAt}）');
    final r = PlannedReminder(
      id: t.id,
      fireAt: t.fireAt,
      trainingAt: t.trainingAt,
      scheduleId: null,
    );
    if (_callOpen) return;
    final now = (widget.now ?? DateTime.now)();
    switch (decideTap(t, now: now)) {
      case TapDecision.answer:
        // 点通知只是“看到来电了”，不等于接听：和 App 在前台时一样，显示来电
        // 界面，接着响铃，按“接听”才接通，按“挂断”算拒接。
        // 应用内来电已经在响（App 在前台时两条路都会到）：_showIncoming 不会重复弹。
        _watcher.markHandled(r);
        _showIncoming(r, fromTap: true);
      case TapDecision.missed:
        _watcher.markHandled(r);
        _recordMissed(r);
    }
  }

  @override
  void dispose() {
    AppSession.onClearSession.remove(_scheduler.cancelAll);
    _tapTimeout?.cancel();
    unawaited(_ringer.stop());
    _tapSub?.cancel();
    _scheduleSub?.cancel();
    _settingsSub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _watcher.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _watcher.setForeground(state == AppLifecycleState.resumed);
    if (state == AppLifecycleState.resumed) {
      unawaited(refresh());
      _watcher.resume();
    }
  }

  /// 按最新排期重排提醒，并更新前台观察者。排期变化（改计划、通话改期、
  /// 训练完成）后调用。
  Future<void> refresh() async {
    await _scheduler.reconcile(_settings);
    if (!mounted) return;
    _watcher.update(_scheduler.current);
  }

  void _recordMissed(PlannedReminder r) {
    linaLog('remind', '记一条未接来电（训练 ${r.trainingAt}）');
    // 响铃超时：弹窗还开着就关掉（关掉时会停铃）。
    if (_dialogOpen && mounted) {
      Navigator.of(context, rootNavigator: true).pop();
    }
    unawaited(_inbox.recordMissedCall(callId: r.id, scheduledAt: r.trainingAt));
  }

  /// 显示来电界面（接听 / 挂断）。到点时（App 在前台）和点通知进来时都走这里。
  ///
  /// [fromTap] 时这个来电不归前台观察者管（它已标记处理过），接听、拒接、超时
  /// 都在这里自己处理。
  void _showIncoming(PlannedReminder r, {bool fromTap = false}) {
    linaLog('remind', fromTap ? '点通知进来，显示来电界面' : '到点了，App 在前台，弹应用内来电');
    if (!mounted || _dialogOpen || _callOpen) return;
    // App 在前台，用应用内弹窗；同一个来电的系统通知取消，免得又响一次。
    unawaited(_scheduler.backend.cancel(r.id).catchError((_) {}));
    _dialogOpen = true;
    unawaited(_ringer.start());
    final time =
        '${r.trainingAt.hour.toString().padLeft(2, '0')}:'
        '${r.trainingAt.minute.toString().padLeft(2, '0')}';
    final dialog = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => IncomingCallDialog(
        trainingTime: time,
        callbackOnly: r.isCallback,
        onAnswer: () {
          Navigator.of(ctx).pop();
          _dialogOpen = false;
          _tapTimeout?.cancel();
          if (!fromTap) _watcher.answered();
          unawaited(_openCall(time, reminder: r));
        },
        onDecline: () {
          // 先关弹窗再记未接：记未接时如果弹窗还开着会再关一次，关两次会把
          // 下面的页面也关掉。
          Navigator.of(ctx).pop();
          _dialogOpen = false;
          _tapTimeout?.cancel();
          if (fromTap) {
            _recordMissed(r);
          } else {
            _watcher.declined();
          }
        },
      ),
    );
    // 点通知进来的来电，响 30 秒没人理也算未接（和到点响铃一样）。
    if (fromTap) {
      _tapTimeout?.cancel();
      _tapTimeout = Timer(const Duration(seconds: 30), () {
        if (_dialogOpen) _recordMissed(r);
      });
    }
    dialog.whenComplete(() {
      _dialogOpen = false;
      // 接听、拒接、超时、点通知：只要弹窗关了就停铃。
      unawaited(_ringer.stop());
    });
  }

  /// 这次提醒要说的事实。查排期和计划详情，查不到的部分留空。
  Future<ReminderBrief> _brief(DateTime trainingAt) async {
    final now = (widget.now ?? DateTime.now)();
    final today = DateTime(trainingAt.year, trainingAt.month, trainingAt.day);
    final schedules = await (widget.scheduleApi ?? ScheduleApi.instance)
        .listMine(
          beginDate: today,
          endDate: today.add(const Duration(days: 1)),
        );
    return ReminderBrief.load(
      trainingAt: trainingAt,
      now: now,
      schedules: schedules,
    );
  }

  Future<void> _openCall(String time, {PlannedReminder? reminder}) async {
    if (!mounted || _callOpen) return;
    final trainingAt = reminder?.trainingAt;
    // 接通后用户一直没开口：记未接。每通电话最多记一次（收件箱里同一来电也按 id 去重）。
    var missedRecorded = false;
    void onMissed() {
      if (reminder == null || missedRecorded) return;
      missedRecorded = true;
      _recordMissed(reminder);
    }

    _callOpen = true;
    try {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (ctx) =>
              widget.callBuilderWithMissed?.call(
                ctx,
                CallMode.reminder,
                time,
                onMissed,
              ) ??
              widget.callBuilder?.call(ctx, CallMode.reminder, time) ??
              CallPage(
                mode: CallMode.reminder,
                trainingTime: reminder?.isCallback == true ? null : time,
                reminderBrief: trainingAt == null || reminder?.isCallback == true
                    ? null
                    : () => _brief(trainingAt),
                onMissed: onMissed,
              ),
        ),
      );
    } finally {
      _callOpen = false;
    }
    // 通话里可能改了时间：重排提醒。
    if (mounted) unawaited(refresh());
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
