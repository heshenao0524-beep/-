import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_session.dart';
import '../../call/reminder_planner.dart';
import '../../call/reminder_settings_store.dart';
import '../../memory/memory_provider.dart';
import '../../memory/prefs_key_value_store.dart';
import '../../models/v1/lina_settings.dart';
import '../../coach/coach_identity.dart';

/// 提醒来电设置：开关、提前多久、免打扰时段。保存后立即生效（宿主会重排提醒）。
///
/// 开关与提前量即契约设置 `LinaSettings.reminder_call_enabled /
/// reminder_advance_minutes`（PUT /api/v1/user/settings），保存后镜像到本机
/// 存储供提醒宿主使用；免打扰时段不在契约内，仍只存本机。
class ReminderSettingsPage extends StatefulWidget {
  const ReminderSettingsPage({
    super.key,
    this.store,
    this.pickTime,
    this.permissionStatus,
    this.openSystemSettings,
    this.requestPermission,
    this.settingsLoader,
    this.settingsSaver,
  });

  /// 设置存储。默认存本机；测试可注入。
  final ReminderSettingsStore? store;

  /// 选时间。默认弹系统时间选择器；测试可替换。
  final Future<TimeOfDay?> Function(BuildContext, TimeOfDay initial)? pickTime;

  /// 系统是否允许弹提醒（通知权限）。没有接入原生通知时为 null，不显示这一块。
  final Future<bool> Function()? permissionStatus;

  /// 打开系统设置页，让用户开通知权限。
  final Future<void> Function()? openSystemSettings;

  /// 用户打开提醒时请求通知权限（弹系统授权框）。返回是否已授权。
  final Future<bool> Function()? requestPermission;

  /// 设置读取；默认走 [MemoryProvider.loadSettings]（本机优先）。
  final Future<LinaSettings> Function()? settingsLoader;

  /// 设置保存；默认走 [MemoryProvider.saveSettings]（本机优先）。
  final Future<void> Function(LinaSettings)? settingsSaver;

  @override
  State<ReminderSettingsPage> createState() => _ReminderSettingsPageState();
}

class _ReminderSettingsPageState extends State<ReminderSettingsPage> {
  ReminderSettingsStore? _store;
  ReminderSettings _s = const ReminderSettings();
  LinaSettings _settings = const LinaSettings();
  bool _loading = true;
  bool? _permitted;
  String? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_store != null) return;
    var id = '';
    try {
      id = AppSessionScope.of(context).id;
    } catch (_) {}
    _store = widget.store ?? ReminderSettingsStore.forUser(id);
    _load();
  }

  Future<void> _load() async {
    try {
      final local = await _store!.load();
      LinaSettings? contract;
      try {
        contract = await (widget.settingsLoader ?? MemoryProvider.loadSettings)();
      } catch (_) {
        contract = null; // 拉取失败：沿用本机值，不用默认值覆盖用户的选择
      }
      var merged = local;
      if (contract != null) {
        contract = await _migrateLocal(contract, local);
        // 契约值镜像到本机：提醒宿主读本机存储并据此重排。
        merged = local.copyWith(
          enabled: contract.reminderCallEnabled,
          leadTime: Duration(minutes: contract.reminderAdvanceMinutes),
        );
        if (merged != local) await _store!.save(merged);
      }
      final settings =
          contract ??
          LinaSettings(
            memoryEnabled: MemoryProvider.settings.memoryEnabled,
            videoConsent: MemoryProvider.settings.videoConsent,
            reminderCallEnabled: local.enabled,
            reminderAdvanceMinutes: local.leadTime.inMinutes,
          );
      bool? p;
      final check = widget.permissionStatus;
      if (check != null) {
        try {
          p = await check();
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() {
        _s = merged;
        _settings = settings;
        _permitted = p;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '设置没读到，先给你显示默认值';
      });
    }
  }

  Future<void> _saveSettings(LinaSettings next) async {
    final saver = widget.settingsSaver;
    if (saver != null) {
      await saver(next);
      return;
    }
    await MemoryProvider.saveSettings(next);
  }

  /// 一次性迁移：本机保存过旧的提醒设置时，把开关 / 提前量带到契约设置，
  /// 避免两套开关不一致。迁移后以契约设置为准。
  Future<LinaSettings> _migrateLocal(
    LinaSettings contract,
    ReminderSettings local,
  ) async {
    try {
      final kv = PrefsKeyValueStore();
      final flagKey = 'lina_reminder_contract_v1_${_store!.userId}';
      if (await kv.read(flagKey) != null) return contract;
      if (!await _store!.hasSavedRecord()) return contract;
      var next = contract;
      if (local.enabled != contract.reminderCallEnabled ||
          local.leadTime.inMinutes != contract.reminderAdvanceMinutes) {
        next = _withReminder(
          contract,
          enabled: local.enabled,
          minutes: local.leadTime.inMinutes,
        );
        await _saveSettings(next);
      }
      await kv.write(flagKey, '1');
      return next;
    } catch (_) {
      // 迁移失败不阻断页面，下次进入再试。
      return contract;
    }
  }

  static LinaSettings _withReminder(
    LinaSettings s, {
    bool? enabled,
    int? minutes,
  }) => LinaSettings(
    memoryEnabled: s.memoryEnabled,
    videoConsent: s.videoConsent,
    reminderCallEnabled: enabled ?? s.reminderCallEnabled,
    reminderAdvanceMinutes: minutes ?? s.reminderAdvanceMinutes,
  );

  /// 契约设置：先更新界面，再保存并镜像到本机；失败回滚并提示。
  Future<void> _applyContract(LinaSettings next) async {
    final before = _settings;
    setState(() {
      _settings = next;
      _error = null;
    });
    try {
      await _saveSettings(next);
      final local = await _store!.load();
      final mirrored = local.copyWith(
        enabled: next.reminderCallEnabled,
        leadTime: Duration(minutes: next.reminderAdvanceMinutes),
      );
      await _store!.save(mirrored);
      if (mounted) setState(() => _s = mirrored);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _settings = before;
        _error = '这次没存上，再试一次';
      });
    }
  }

  /// 免打扰时段只存本机。先更新界面，再保存；保存失败回滚并提示。
  Future<void> _apply(ReminderSettings next) async {
    final before = _s;
    setState(() {
      _s = next;
      _error = null;
    });
    try {
      await _store!.save(next);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _s = before;
        _error = '这次没存上，再试一次';
      });
    }
  }

  /// 打开提醒时才请求权限，不在启动时打扰用户。没授权也照样保存设置，
  /// 只是在页面上提示去系统设置里开启。
  Future<void> _onSwitch(bool v) async {
    await _applyContract(_withReminder(_settings, enabled: v));
    final ask = widget.requestPermission;
    if (!v || ask == null) return;
    bool ok;
    try {
      ok = await ask();
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() => _permitted = ok);
  }

  Future<void> _pickQuiet({required bool start}) async {
    final cur = start ? _s.quietStartMinutes : _s.quietEndMinutes;
    final initial = cur == null
        ? TimeOfDay(hour: start ? 22 : 7, minute: 0)
        : TimeOfDay(hour: cur ~/ 60, minute: cur % 60);
    final picker =
        widget.pickTime ??
        (c, i) => showTimePicker(
          context: c,
          initialTime: i,
          builder: (ctx, child) => MediaQuery(
            data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: true),
            child: child!,
          ),
        );
    final t = await picker(context, initial);
    if (t == null || !mounted) return;
    final m = t.hour * 60 + t.minute;
    // 先选了一边，另一边没有就补默认值，保证成对。
    final other = start ? _s.quietEndMinutes : _s.quietStartMinutes;
    final fill = other ?? (start ? 7 * 60 : 22 * 60);
    await _apply(
      _s.copyWith(
        quietStartMinutes: start ? m : fill,
        quietEndMinutes: start ? fill : m,
      ),
    );
  }

  static String _hm(int? m) => m == null
      ? '--:--'
      : '${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
        ),
        child: Column(
          children: [
            _Header(onBack: () => Navigator.of(context).maybePop()),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : ListView(
                      padding: EdgeInsets.fromLTRB(
                        18,
                        16,
                        18,
                        24 + MediaQuery.paddingOf(context).bottom,
                      ),
                      children: _content(),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _content() => [
    if (_permitted == false) _permissionBanner(),
    _card([
      _switchRow(),
      if (_settings.reminderCallEnabled) ...[
        const Divider(height: 1, color: _line),
        _leadRow(),
        const Divider(height: 1, color: _line),
        _quietRow(),
      ],
    ]),
    Padding(
      padding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
      child: Text(
        _settings.reminderCallEnabled
            ? '到点前 $coachDisplayName 会给你打个电话提醒训练。只提醒设置了具体时间的训练，已经练过的当天不再打，'
                  '没接到不会重拨。'
            : '提醒已关闭，不会再给你打提醒电话。',
        key: const ValueKey('reminder-desc'),
        style: const TextStyle(fontSize: 13, height: 1.6, color: _hint),
      ),
    ),
    if (_error != null)
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
        child: Text(
          _error!,
          key: const ValueKey('reminder-error'),
          style: const TextStyle(fontSize: 13, color: _danger),
        ),
      ),
  ];

  Widget _card(List<Widget> children) => Container(
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(22),
    ),
    child: Column(children: children),
  );

  Widget _switchRow() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
    child: Row(
      children: [
        const Icon(Icons.phone_in_talk_outlined, size: 24, color: _ink),
        const SizedBox(width: 14),
        const Expanded(
          child: Text(
            '训练提醒来电',
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: _ink,
            ),
          ),
        ),
        Switch(
          key: const ValueKey('reminder-switch'),
          value: _settings.reminderCallEnabled,
          onChanged: _onSwitch,
          activeThumbColor: Colors.white,
          activeTrackColor: const Color(0xFF34C759),
        ),
      ],
    ),
  );

  Widget _leadRow() => Padding(
    padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('提前多久打', style: TextStyle(fontSize: 15, color: _ink)),
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (final m in ReminderSettings.leadOptions)
              ChoiceChip(
                key: ValueKey('lead-$m'),
                label: Text('$m 分钟'),
                selected: _settings.reminderAdvanceMinutes == m,
                onSelected: (_) =>
                    _applyContract(_withReminder(_settings, minutes: m)),
              ),
          ],
        ),
      ],
    ),
  );

  Widget _quietRow() => Padding(
    padding: const EdgeInsets.fromLTRB(18, 8, 8, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text('免打扰时段', style: TextStyle(fontSize: 15, color: _ink)),
            ),
            Switch(
              key: const ValueKey('quiet-switch'),
              value: _s.hasQuietHours,
              onChanged: (on) => _apply(
                on
                    ? _s.copyWith(
                        quietStartMinutes: 22 * 60,
                        quietEndMinutes: 7 * 60,
                      )
                    : _s.copyWith(clearQuiet: true),
              ),
              activeThumbColor: Colors.white,
              activeTrackColor: const Color(0xFF34C759),
            ),
          ],
        ),
        if (_s.hasQuietHours)
          Padding(
            padding: const EdgeInsets.only(right: 10, bottom: 10),
            child: Row(
              children: [
                _timeButton(
                  'quiet-start',
                  '从',
                  _s.quietStartMinutes,
                  () => _pickQuiet(start: true),
                ),
                const SizedBox(width: 12),
                _timeButton(
                  'quiet-end',
                  '到',
                  _s.quietEndMinutes,
                  () => _pickQuiet(start: false),
                ),
              ],
            ),
          ),
        if (_s.hasQuietHours)
          const Padding(
            padding: EdgeInsets.only(right: 10, bottom: 8),
            child: Text(
              '这段时间里的提醒会被跳过，不会顺延到别的时间。',
              style: TextStyle(fontSize: 12, color: _hint),
            ),
          ),
      ],
    ),
  );

  Widget _timeButton(String key, String label, int? m, VoidCallback onTap) =>
      Expanded(
        child: OutlinedButton(
          key: ValueKey(key),
          onPressed: onTap,
          style: OutlinedButton.styleFrom(
            foregroundColor: _ink,
            side: const BorderSide(color: _line),
            padding: const EdgeInsets.symmetric(vertical: 12),
          ),
          child: Text('$label ${_hm(m)}'),
        ),
      );

  Widget _permissionBanner() => Container(
    key: const ValueKey('reminder-permission'),
    margin: const EdgeInsets.only(bottom: 14),
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: const Color(0xFFFFF4E5),
      borderRadius: BorderRadius.circular(16),
    ),
    child: Row(
      children: [
        const Icon(Icons.notifications_off_outlined, color: Color(0xFFB26A00)),
        const SizedBox(width: 10),
        const Expanded(
          child: Text(
            '通知权限没开，App 不在前台时我的提醒来电你会收不到。',
            style: TextStyle(
              fontSize: 13,
              color: Color(0xFF7A4A00),
              height: 1.4,
            ),
          ),
        ),
        if (widget.openSystemSettings != null)
          TextButton(
            key: const ValueKey('reminder-open-settings'),
            onPressed: widget.openSystemSettings,
            child: const Text('去开启'),
          ),
      ],
    ),
  );
}

class _Header extends StatelessWidget {
  const _Header({required this.onBack});
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.only(
      top: MediaQuery.paddingOf(context).top + 10,
      left: 12,
      right: 22,
      bottom: 12,
    ),
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        colors: [Color(0xFF0B1424), Color(0xFF132238), Color(0xFF16304A)],
        stops: [0, 0.58, 1],
        begin: Alignment(-0.2, -1),
        end: Alignment(0.2, 1),
      ),
      borderRadius: BorderRadius.vertical(bottom: Radius.circular(24)),
    ),
    child: Row(
      children: [
        IconButton(
          onPressed: onBack,
          tooltip: '返回',
          icon: const Icon(Icons.arrow_back_rounded, size: 20),
          color: Colors.white,
          style: IconButton.styleFrom(
            fixedSize: const Size(38, 38),
            padding: EdgeInsets.zero,
            backgroundColor: const Color(0x14FFFFFF),
            side: const BorderSide(color: Color(0x33FFFFFF)),
            shape: const CircleBorder(),
          ),
        ),
        const SizedBox(width: 10),
        const Text(
          '提醒来电',
          style: TextStyle(
            color: Colors.white,
            fontSize: 20,
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
    ),
  );
}

const _bg = Color(0xFFF4F7FB);
const _ink = Color(0xFF0E1726);
const _hint = Color(0xFF97A5BB);
const _line = Color(0xFFE6EBF3);
const _danger = Color(0xFFF2495C);
