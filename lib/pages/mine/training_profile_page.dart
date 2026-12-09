import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_session.dart';
import '../../app/modal.dart';
import '../../coach/coach_identity.dart';
import '../../coach/period_record_store.dart';
import '../../models/v1/training_profile.dart';
import '../../utils/ui.dart';
import 'training_profile_store.dart';

/// 训练资料：维护训练档案（契约 `GET/PUT /api/v1/user/profile`，本机优先）。
///
/// 与账号资料（EditProfilePage）分开：这里只管性别、训练经验、目标、
/// 伤病、每日可训练时长与经期追踪。视觉上采用柔和渐变底 + 大圆角白卡片。
class TrainingProfilePage extends StatefulWidget {
  const TrainingProfilePage({
    super.key,
    this.loader,
    this.saver,
    this.periodStore,
  });

  /// 读取训练档案，默认走 [TrainingProfileStore]（本机优先）；测试可注入。
  final Future<TrainingProfile> Function()? loader;

  /// 保存训练档案（整份提交），默认走 [TrainingProfileStore]；测试可注入。
  final Future<void> Function(TrainingProfile profile)? saver;

  /// 本机经期状态记录，默认走 [PeriodRecordStore]；测试可注入。
  final PeriodRecordStore? periodStore;

  @override
  State<TrainingProfilePage> createState() => _TrainingProfilePageState();
}

class _TrainingProfilePageState extends State<TrainingProfilePage> {
  static const _gutter = 22.0;

  /// 训练经验档位：契约枚举值 → 展示文案，不得增删。
  static const _experienceOptions = [
    ('beginner', '零基础'),
    ('novice', '新手'),
    ('intermediate', '进阶'),
    ('experienced', '熟练'),
  ];

  final _goalController = TextEditingController();

  static const _symptomOptions = ['痛经', '腰酸', '乏力', '小腹坠胀'];

  TrainingProfile? _profile;
  PeriodStatusSummary? _periodStatus;
  final Set<String> _selectedSymptoms = {};
  bool _loading = true;
  bool _saving = false;
  String? _error;

  PeriodRecordStore? _periodStoreInstance;
  PeriodRecordStore get _periodStore =>
      _periodStoreInstance ??= widget.periodStore ?? PeriodRecordStore();

  /// 解析经期记录归属的账号 ID：优先取档案自身 userId，本地未填时取当前登录会话 ID，
  /// 确保与训练页、对话页、电话页（按登录会话 userId 读取）完全一致；仅纯离线未登录时回退 `_local`。
  String _effectiveUserId([TrainingProfile? p]) {
    final explicit = (p ?? _profile)?.userId.trim() ?? '';
    if (explicit.isNotEmpty) return explicit;
    try {
      final scoped = AppSessionScope.of(context).id.trim();
      if (scoped.isNotEmpty) return scoped;
    } catch (_) {}
    final current = (AppSession.current?.id ?? '').trim();
    if (current.isNotEmpty) return current;
    return '_local';
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _goalController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final loader = widget.loader ?? TrainingProfileStore.load;
      final profile = await loader();
      if (!mounted) return;
      // 经验等级只认契约里的四档，脏数据回落到零基础。
      final level =
          _experienceOptions.any((o) => o.$1 == profile.experienceLevel)
          ? profile.experienceLevel
          : 'beginner';
      PeriodStatusSummary? periodStatus;
      try {
        periodStatus = await _periodStore.readStatus(_effectiveUserId(profile));
      } catch (_) {}
      if (!mounted) return;
      _selectedSymptoms.clear();
      if (periodStatus?.note != null) {
        for (final tag in _symptomOptions) {
          if (periodStatus!.note!.contains(tag)) _selectedSymptoms.add(tag);
        }
      }
      setState(() {
        _profile = _copy(profile, experienceLevel: level);
        _periodStatus = periodStatus;
        _goalController.text = profile.goal;
        _loading = false;
      });
    } catch (error, stackTrace) {
      logUiError('加载训练资料失败', error, stackTrace);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.toString();
      });
    }
  }

  /// 契约模型没有 copyWith，这里手工构造，保留 userId 等未改字段。
  TrainingProfile _copy(
    TrainingProfile p, {
    String? gender,
    String? experienceLevel,
    List<String>? injuries,
    String? dailyTrainingTime,
    bool? periodTrackingEnabled,
  }) {
    return TrainingProfile(
      userId: p.userId,
      gender: gender ?? p.gender,
      experienceLevel: experienceLevel ?? p.experienceLevel,
      goal: p.goal,
      injuries: injuries ?? p.injuries,
      dailyTrainingTime: dailyTrainingTime ?? p.dailyTrainingTime,
      periodTrackingEnabled: periodTrackingEnabled ?? p.periodTrackingEnabled,
    );
  }

  Future<void> _save() async {
    final profile = _profile;
    if (profile == null || _saving) return;
    final next = TrainingProfile(
      userId: profile.userId,
      gender: profile.gender,
      experienceLevel: profile.experienceLevel,
      goal: _goalController.text.trim(),
      injuries: profile.injuries,
      dailyTrainingTime: profile.dailyTrainingTime,
      periodTrackingEnabled: profile.periodTrackingEnabled,
    );
    setState(() => _saving = true);
    try {
      final saver = widget.saver ?? TrainingProfileStore.save;
      await saver(next);
      if (!mounted) return;
      setState(() {
        _profile = next;
        _saving = false;
      });
      Modal.of(context).msgSuccess('训练资料已保存');
    } catch (error, stackTrace) {
      logUiError('保存训练资料失败', error, stackTrace);
      if (!mounted) return;
      setState(() => _saving = false);
      Modal.of(context).msgError('这次没存上，再试一次');
    }
  }

  Future<void> _addInjury() async {
    final text = await Modal.of(context).prompt('例如：左膝旧伤、腰肌劳损', title: '添加伤病');
    final injury = text?.trim() ?? '';
    final profile = _profile;
    if (injury.isEmpty || profile == null || !mounted) return;
    if (profile.injuries.contains(injury)) return;
    setState(() {
      _profile = _copy(profile, injuries: [...profile.injuries, injury]);
    });
  }

  Future<void> _pickTrainingTime() async {
    final profile = _profile;
    if (profile == null) return;
    final parts = profile.dailyTrainingTime.split(':');
    final initial = parts.length == 2
        ? TimeOfDay(
            hour: int.tryParse(parts[0]) ?? 19,
            minute: int.tryParse(parts[1]) ?? 0,
          )
        : const TimeOfDay(hour: 19, minute: 0);
    final picked = await showTimePicker(
      context: context,
      initialTime: initial,
      helpText: '每天大概几点训练',
    );
    if (picked == null || !mounted) return;
    final label =
        '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
    setState(() {
      _profile = _copy(profile, dailyTrainingTime: label);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.dark.copyWith(
          statusBarColor: Colors.transparent,
        ),
        child: Container(
          decoration: const BoxDecoration(gradient: _softGradient),
          child: Column(
            children: [
              _PageHeader(onBack: () => Navigator.of(context).pop()),
              Expanded(child: _buildBody()),
              if (_profile != null) _buildSaveBar(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(strokeWidth: 2.5, color: _brandInk),
      );
    }
    final profile = _profile;
    if (profile == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off_rounded, size: 32, color: _hint),
              const SizedBox(height: 12),
              const Text(
                '训练资料加载失败',
                style: TextStyle(
                  color: _ink,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _error ?? '',
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: _hint, fontSize: 11.5),
              ),
              const SizedBox(height: 16),
              OutlinedButton(
                onPressed: _load,
                style: OutlinedButton.styleFrom(
                  foregroundColor: _brandInk,
                  side: const BorderSide(color: _line),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(_gutter, 8, _gutter, 16),
      children: [
        _Card(
          title: '基础信息',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _FieldLabel('性别'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _ChoiceChip(
                    label: '男',
                    selected: profile.gender == 'male',
                    onTap: () => setState(() {
                      _profile = _copy(profile, gender: 'male');
                    }),
                  ),
                  _ChoiceChip(
                    label: '女',
                    selected: profile.gender == 'female',
                    onTap: () => setState(() {
                      _profile = _copy(profile, gender: 'female');
                    }),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              const _FieldLabel('训练经验'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final (value, label) in _experienceOptions)
                    _ChoiceChip(
                      label: label,
                      selected: profile.experienceLevel == value,
                      onTap: () => setState(() {
                        _profile = _copy(profile, experienceLevel: value);
                      }),
                    ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        _Card(
          title: '训练目标',
          child: TextField(
            controller: _goalController,
            maxLines: 3,
            maxLength: 200,
            style: const TextStyle(color: _ink, fontSize: 13, height: 1.5),
            decoration: InputDecoration(
              hintText: '例如：减脂塑形，三个月瘦 5 斤',
              hintStyle: const TextStyle(color: _hint, fontSize: 12.5),
              filled: true,
              fillColor: _field,
              counterStyle: const TextStyle(color: _hint, fontSize: 10),
              contentPadding: const EdgeInsets.all(12),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: _line),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: _line),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(color: _brand, width: 1.4),
              ),
            ),
          ),
        ),
        const SizedBox(height: 14),
        _Card(
          title: '伤病情况',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final injury in profile.injuries)
                    Container(
                      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
                      decoration: BoxDecoration(
                        color: _field,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: _line),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            injury,
                            style: const TextStyle(
                              color: _body,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 4),
                          InkWell(
                            onTap: () => setState(() {
                              _profile = _copy(
                                profile,
                                injuries: [
                                  for (final i in profile.injuries)
                                    if (i != injury) i,
                                ],
                              );
                            }),
                            borderRadius: BorderRadius.circular(999),
                            child: const Padding(
                              padding: EdgeInsets.all(2),
                              child: Icon(
                                Icons.close_rounded,
                                size: 14,
                                color: _hint,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  _ChoiceChip(
                    label: '+ 添加',
                    selected: false,
                    onTap: _addInjury,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              const Text(
                '没有伤病可以留空，$coachDisplayName 安排训练时会避开这些部位',
                style: TextStyle(color: _hint, fontSize: 11, height: 1.4),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        _Card(
          title: '训练安排',
          child: Column(
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _FieldLabel('每日训练时间'),
                        SizedBox(height: 4),
                        Text(
                          '每天大概什么时候方便训练',
                          style: TextStyle(color: _hint, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  InkWell(
                    onTap: _pickTrainingTime,
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: profile.dailyTrainingTime.isEmpty
                            ? _field
                            : _mint,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: profile.dailyTrainingTime.isEmpty
                              ? _line
                              : _brand.withAlpha(70),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.schedule,
                            size: 14,
                            color: profile.dailyTrainingTime.isEmpty
                                ? _hint
                                : _brandInk,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            profile.dailyTrainingTime.isEmpty
                                ? '未设置'
                                : profile.dailyTrainingTime,
                            style: TextStyle(
                              color: profile.dailyTrainingTime.isEmpty
                                  ? _hint
                                  : _brandInk,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              const Divider(height: 20, thickness: 1, color: _line),
              Row(
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _FieldLabel('经期追踪'),
                        SizedBox(height: 4),
                        Text(
                          '记录经期，训练安排会更贴合身体状态',
                          style: TextStyle(color: _hint, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  Switch(
                    key: const ValueKey('period-tracking-switch'),
                    value: profile.periodTrackingEnabled,
                    onChanged: (value) => setState(() {
                      _profile = _copy(profile, periodTrackingEnabled: value);
                    }),
                    activeThumbColor: Colors.white,
                    activeTrackColor: _brand,
                  ),
                ],
              ),
              if (profile.periodTrackingEnabled && profile.gender != 'male') ...[
                const SizedBox(height: 12),
                _buildPeriodQuickPanel(profile),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _markPeriodStart(TrainingProfile profile) async {
    final note = _selectedSymptoms.isEmpty
        ? null
        : _selectedSymptoms.join('、');
    final nextProfile = profile.gender.isEmpty
        ? _copy(profile, gender: 'female', periodTrackingEnabled: true)
        : _copy(profile, periodTrackingEnabled: true);
    final summary = await _periodStore.markStart(
      userId: _effectiveUserId(nextProfile),
      note: note,
    );
    if (!mounted) return;
    setState(() {
      _profile = nextProfile;
      _periodStatus = summary;
    });
    Modal.of(context).msgSuccess('已记录：${summary.badgeLabel}，Lumi 带训会温柔照顾你');
  }

  Future<void> _markPeriodEnd(TrainingProfile profile) async {
    final summary = await _periodStore.markEnd(
      userId: _effectiveUserId(profile),
    );
    if (!mounted) return;
    setState(() {
      _selectedSymptoms.clear();
      _periodStatus = summary;
    });
    Modal.of(context).msgSuccess('已记录经期结束，循序渐进找回状态就好');
  }

  Widget _buildPeriodQuickPanel(TrainingProfile profile) {
    final status = _periodStatus;
    final badge = status?.badgeLabel ?? '当前未在经期';
    return Container(
      key: const ValueKey('period-quick-panel'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _field,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                '当前周期状态',
                style: TextStyle(
                  color: _body,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: status != null && status.isActive ? _mint : Colors.white,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: status != null && status.isActive
                        ? _brand.withAlpha(80)
                        : _line,
                  ),
                ),
                child: Text(
                  badge,
                  style: TextStyle(
                    color: status != null && status.isActive ? _brandInk : _hint,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          const Text(
            '身体感受（可多选，方便 Lumi 调慢训练节奏）',
            style: TextStyle(color: _hint, fontSize: 11),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final symptom in _symptomOptions)
                _ChoiceChip(
                  label: symptom,
                  selected: _selectedSymptoms.contains(symptom),
                  onTap: () => setState(() {
                    if (!_selectedSymptoms.remove(symptom)) {
                      _selectedSymptoms.add(symptom);
                    }
                  }),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  key: const ValueKey('period-mark-start-btn'),
                  onPressed: () => _markPeriodStart(profile),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _brandInk,
                    backgroundColor: Colors.white,
                    side: BorderSide(color: _brand.withAlpha(90)),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(11),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                  ),
                  child: const Text(
                    '记录今天来姨妈',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  key: const ValueKey('period-mark-end-btn'),
                  onPressed: () => _markPeriodEnd(profile),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _body,
                    backgroundColor: Colors.white,
                    side: const BorderSide(color: _line),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(11),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                  ),
                  child: const Text(
                    '记录今天已结束',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSaveBar() {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        _gutter,
        8,
        _gutter,
        12 + MediaQuery.paddingOf(context).bottom,
      ),
      child: SizedBox(
        height: 50,
        width: double.infinity,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: _brandGradient,
            borderRadius: BorderRadius.circular(16),
            boxShadow: const [
              BoxShadow(
                color: Color(0x38161A22),
                blurRadius: 18,
                spreadRadius: -10,
                offset: Offset(0, 8),
              ),
            ],
          ),
          child: FilledButton(
            onPressed: _saving ? null : _save,
            style: FilledButton.styleFrom(
              backgroundColor: Colors.transparent,
              disabledBackgroundColor: Colors.transparent,
              foregroundColor: Colors.white,
              elevation: 0,
              shadowColor: Colors.transparent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            child: _saving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: Colors.white,
                    ),
                  )
                : const Text(
                    '保存',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                  ),
          ),
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 顶部返回栏

class _PageHeader extends StatelessWidget {
  const _PageHeader({required this.onBack});

  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        top: MediaQuery.paddingOf(context).top + 10,
        left: 12,
        right: 22,
        bottom: 12,
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: onBack,
            tooltip: '返回',
            icon: const Icon(Icons.arrow_back_rounded, size: 20),
            color: _ink,
            style: IconButton.styleFrom(
              fixedSize: const Size(38, 38),
              padding: EdgeInsets.zero,
              backgroundColor: Colors.white,
              side: const BorderSide(color: _line),
              shape: const CircleBorder(),
            ),
          ),
          const SizedBox(width: 10),
          const Text(
            '训练资料',
            style: TextStyle(
              color: _ink,
              fontSize: 20,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.2,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 卡片与选项

class _Card extends StatelessWidget {
  const _Card({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: _line),
        boxShadow: const [
          BoxShadow(
            color: Color(0x14163266),
            blurRadius: 20,
            offset: Offset(0, 8),
            spreadRadius: -14,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: _ink,
              fontSize: 14.5,
              fontWeight: FontWeight.w800,
              height: 1.2,
            ),
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(
        color: _body,
        fontSize: 12.5,
        fontWeight: FontWeight.w700,
        height: 1.2,
      ),
    );
  }
}

class _ChoiceChip extends StatelessWidget {
  const _ChoiceChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? _mint : _field,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? _brand : _line,
            width: selected ? 1.4 : 1.2,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? _brandInk : _body,
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────── 色板

const _bg = Color(0xFFF5F7FB);
const _ink = Color(0xFF171A20);
const _body = Color(0xFF5E6673);
const _hint = Color(0xFF9098A6);
const _line = Color(0xFFE8EDF4);
const _field = Color(0xFFF5F7FB);
const _mint = Color(0xFFE6F0FE);
const _brand = Color(0xFF2563EB);
const _brandInk = Color(0xFF1B58B8);

/// 柔和渐变底：薄荷绿 → 浅灰蓝 → 淡蓝，区别于深色 Hero 页。
const _softGradient = LinearGradient(
  colors: [Color(0xFFF5F7FB), Color(0xFFF5F7FB)],
);

/// 品牌青绿 → 品牌蓝，保存主按钮。
const _brandGradient = LinearGradient(
  colors: [Color(0xFF2A2E37), Color(0xFF171A20)],
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
);
