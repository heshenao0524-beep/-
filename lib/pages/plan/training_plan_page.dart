import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api/business/plan_template_api.dart';
import '../../api/business/schedule_api.dart';
import '../../app/modal.dart';
import '../../models/plan_template.dart';
import '../../models/user_plan_schedule.dart';
import '../../utils/ui.dart';
import '../home/exercise_detail_page.dart';

/// 训练计划：按日期查看后台排期（AppUserPlanScheduleController）。
///
/// 数据：
/// - `GET /app/business/schedule/mine` 拉取排期（按日期范围 / 状态过滤，日期升序）；
/// - `GET /app/business/planTemplate/mine/{id}` 补齐每个计划的动作明细。
///
/// 页面按天分组：每一天一张卡，卡里是当天的计划名称、状态、预计时长和动作序列，
/// 点动作进入动作详情页。
class TrainingPlanPage extends StatefulWidget {
  const TrainingPlanPage({
    super.key,
    this.scheduleApi,
    this.planTemplateApi,
    this.now,
  });

  /// 排期接口，默认走 [ScheduleApi.instance]。
  final ScheduleApi? scheduleApi;

  /// 计划详情接口，默认走 [PlanTemplateApi.instance]。
  final PlanTemplateApi? planTemplateApi;

  /// 测试 / 预览时可固定“今天”。
  final DateTime? now;

  @override
  State<TrainingPlanPage> createState() => _TrainingPlanPageState();
}

class _TrainingPlanPageState extends State<TrainingPlanPage> {
  static const _gutter = 22.0;

  List<UserPlanSchedule> _schedules = const [];

  /// 计划详情缓存（planTemplateId → 计划模板，含动作项）。
  final Map<int, PlanTemplate> _plans = {};

  /// 详情拉取失败的模板 id，失败时只显示计划本身，不阻断页面。
  final Set<int> _failedPlanIds = {};

  bool _loading = true;
  bool _loadingPlans = false;
  String? _error;

  _ScheduleRange _range = _ScheduleRange.next30;

  ScheduleApi get _scheduleApi => widget.scheduleApi ?? ScheduleApi.instance;

  PlanTemplateApi get _planTemplateApi =>
      widget.planTemplateApi ?? PlanTemplateApi.instance;

  DateTime get _today {
    final value = widget.now ?? DateTime.now();
    return DateTime(value.year, value.month, value.day);
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  // ======================= 数据 =======================

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final schedules = await _scheduleApi.listMine(
        beginDate: _range.begin(_today),
        endDate: _range.end(_today),
      );
      if (!mounted) {
        return;
      }
      final planIds = {
        for (final schedule in schedules)
          if (schedule.planTemplateId != null) schedule.planTemplateId!,
      };
      setState(() {
        _schedules = schedules;
        _plans.clear();
        _failedPlanIds.clear();
        _loadingPlans = planIds.isNotEmpty;
        _loading = false;
      });
      await _loadPlans(planIds);
    } catch (error, stackTrace) {
      logUiError('加载训练计划失败', error, stackTrace);
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = error.toString();
      });
    }
  }

  Future<void> _loadPlans(Set<int> planIds) async {
    if (planIds.isEmpty) {
      return;
    }
    final plans = await Future.wait([for (final id in planIds) _loadPlan(id)]);
    if (!mounted) {
      return;
    }
    setState(() {
      for (final plan in plans) {
        final id = plan?.id;
        if (id != null) {
          _plans[id] = plan!;
        }
      }
      _loadingPlans = false;
    });
  }

  Future<PlanTemplate?> _loadPlan(int id) async {
    try {
      return await _planTemplateApi.getTemplate(id);
    } catch (error, stackTrace) {
      logUiError('加载计划详情失败（planTemplateId=$id）', error, stackTrace);
      if (mounted) {
        setState(() => _failedPlanIds.add(id));
      }
      return null;
    }
  }

  void _selectRange(_ScheduleRange range) {
    if (_range == range) {
      return;
    }
    setState(() => _range = range);
    _load();
  }

  /// 按日期分组，日期升序（后台也是按 scheduled_date asc 返回）。
  List<_DayGroup> get _days {
    final groups = <DateTime, List<UserPlanSchedule>>{};
    for (final schedule in _schedules) {
      final date = schedule.scheduledDate;
      final day = DateTime(date.year, date.month, date.day);
      groups.putIfAbsent(day, () => []).add(schedule);
    }
    final dates = groups.keys.toList()..sort();
    return [
      for (final date in dates) _DayGroup(date: date, schedules: groups[date]!),
    ];
  }

  void _openExercise(PlanTemplateItem item) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => ExerciseDetailPage(item: item)),
    );
  }

  /// 统一删除确认框：标题 + 删除对象 + 后果说明，按钮用红色「删除」。
  Future<bool> _confirmDelete({
    required String title,
    required String detail,
    required String message,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) =>
          _DeleteConfirmDialog(title: title, detail: detail, message: message),
    );
    return confirmed ?? false;
  }

  /// 滑动删除一整天（通常一天一个计划）：先确认，再逐条调用删除接口。
  Future<bool> _deleteDay(_DayGroup group) async {
    final names = <String>{
      for (final schedule in group.schedules)
        (schedule.planName ?? '').trim().isEmpty
            ? '训练计划'
            : schedule.planName!.trim(),
    };
    final detail =
        '${_formatDay(group.date)} ${_weekday(group.date)} · ${names.join('、')}';
    final confirmed = await _confirmDelete(
      title: '删除训练计划',
      detail: detail,
      message: group.schedules.length > 1
          ? '当天共 ${group.schedules.length} 个计划，将一并删除，且不可恢复。'
          : '删除后将从训练计划中移除，且不可恢复。',
    );
    if (!confirmed || !mounted) {
      return false;
    }
    try {
      for (final schedule in group.schedules) {
        final id = schedule.id;
        if (id != null) {
          await _scheduleApi.deleteSchedule(id);
        }
      }
      return true;
    } catch (error, stackTrace) {
      logUiError('删除训练计划失败', error, stackTrace);
      if (mounted) {
        Modal.of(context).msgError('删除失败：$error');
      }
      return false;
    }
  }

  /// Dismissible 动画结束后同步移除本地数据，避免已删除的卡片重新出现。
  void _removeDay(_DayGroup group) {
    final ids = {for (final schedule in group.schedules) schedule.id};
    setState(() {
      _schedules = [
        for (final schedule in _schedules)
          if (!ids.contains(schedule.id)) schedule,
      ];
    });
  }

  /// 删除计划里的一个动作（计划模板共用，所有日期同步）。
  Future<void> _deleteAction(
    UserPlanSchedule schedule,
    PlanTemplateItem item,
  ) async {
    final planId = schedule.planTemplateId;
    final plan = planId == null ? null : _plans[planId];
    if (plan != null && plan.items.length <= 1) {
      Modal.of(context).msgWarning('至少保留一个动作');
      return;
    }
    final planName = (plan?.name ?? schedule.planName ?? '').trim();
    final confirmed = await _confirmDelete(
      title: '删除动作',
      detail: '「${item.displayName}」 · ${planName.isEmpty ? '当前计划' : planName}',
      message: '该动作会从整个训练计划中移除，所有使用这个计划的日期都会同步。',
    );
    if (!confirmed || !mounted) {
      return;
    }
    final itemId = item.id;
    if (itemId == null || planId == null) {
      return;
    }
    try {
      await _planTemplateApi.deleteItem(itemId);
      final refreshed = await _planTemplateApi.getTemplate(planId);
      if (!mounted) {
        return;
      }
      setState(() => _plans[planId] = refreshed);
    } catch (error, stackTrace) {
      logUiError('删除计划动作失败', error, stackTrace);
      if (mounted) {
        Modal.of(context).msgError('删除失败：$error');
      }
    }
  }

  // ======================= UI =======================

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
            _PageHeader(onBack: () => Navigator.of(context).pop()),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2.5));
    }
    if (_error != null) {
      return _ErrorView(message: _error!, onRetry: _load);
    }

    final days = _days;
    return RefreshIndicator(
      onRefresh: _load,
      color: _brandInk,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          _gutter,
          16,
          _gutter,
          24 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          _buildRangeCard(days.length),
          const SizedBox(height: 14),
          if (days.isEmpty)
            const _EmptyView()
          else
            for (final day in days)
              Dismissible(
                key: ValueKey('day-${day.date.toIso8601String()}'),
                direction: DismissDirection.endToStart,
                background: const _DeleteBackground(),
                confirmDismiss: (_) => _deleteDay(day),
                onDismissed: (_) => _removeDay(day),
                child: _DayCard(
                  group: day,
                  plans: _plans,
                  failedPlanIds: _failedPlanIds,
                  loadingPlans: _loadingPlans,
                  today: _today,
                  onActionTap: _openExercise,
                  onDeleteAction: _deleteAction,
                ),
              ),
        ],
      ),
    );
  }

  Widget _buildRangeCard(int dayCount) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _line),
        boxShadow: const [
          BoxShadow(
            color: Color(0x4D0E1726),
            blurRadius: 20,
            offset: Offset(0, 8),
            spreadRadius: -16,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            '查看范围',
            style: TextStyle(
              color: _ink,
              fontSize: 15,
              fontWeight: FontWeight.w800,
              height: 1.2,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final range in _ScheduleRange.values)
                _FilterChip(
                  label: range.label,
                  selected: _range == range,
                  onTap: () => _selectRange(range),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            '共 $dayCount 个训练日 · ${_schedules.length} 个计划',
            style: const TextStyle(color: _hint, fontSize: 11.5),
          ),
        ],
      ),
    );
  }
}

enum _ScheduleRange {
  next7('未来 7 天', 7),
  next30('未来 30 天', 30),
  all('全部', 0);

  const _ScheduleRange(this.label, this.days);

  final String label;
  final int days;

  DateTime? begin(DateTime today) => days == 0 ? null : today;

  DateTime? end(DateTime today) =>
      days == 0 ? null : today.add(Duration(days: days - 1));
}

class _DayGroup {
  const _DayGroup({required this.date, required this.schedules});

  final DateTime date;
  final List<UserPlanSchedule> schedules;
}

// ────────────────────────────────────────────────────────────── 深色返回栏

class _PageHeader extends StatelessWidget {
  const _PageHeader({required this.onBack});

  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.only(
        top: MediaQuery.paddingOf(context).top + 10,
        left: 12,
        right: 22,
        bottom: 12,
      ),
      decoration: const BoxDecoration(
        gradient: _heroGradient,
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(24)),
        boxShadow: [
          BoxShadow(
            color: Color(0xF20B1424),
            blurRadius: 40,
            offset: Offset(0, 22),
            spreadRadius: -30,
          ),
        ],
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
            '训练计划',
            style: TextStyle(
              color: Colors.white,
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

// ────────────────────────────────────────────────────────────── 筛选

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Ink(
        decoration: BoxDecoration(
          color: selected ? _mint : _field,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? _brand : _line,
            width: selected ? 1.4 : 1.2,
          ),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(999),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            child: Text(
              label,
              style: TextStyle(
                color: selected ? _brandInk : _body,
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 每天一张卡

class _DayCard extends StatelessWidget {
  const _DayCard({
    required this.group,
    required this.plans,
    required this.failedPlanIds,
    required this.loadingPlans,
    required this.today,
    required this.onActionTap,
    required this.onDeleteAction,
  });

  final _DayGroup group;
  final Map<int, PlanTemplate> plans;
  final Set<int> failedPlanIds;
  final bool loadingPlans;
  final DateTime today;
  final ValueChanged<PlanTemplateItem> onActionTap;
  final void Function(UserPlanSchedule, PlanTemplateItem) onDeleteAction;

  @override
  Widget build(BuildContext context) {
    final isToday = _sameDate(group.date, today);

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _line),
        boxShadow: const [
          BoxShadow(
            color: Color(0x330E1726),
            blurRadius: 16,
            offset: Offset(0, 8),
            spreadRadius: -14,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                _formatDay(group.date),
                style: const TextStyle(
                  color: _ink,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  height: 1.2,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                _weekday(group.date),
                style: const TextStyle(color: _hint, fontSize: 11.5),
              ),
              if (isToday) ...[
                const SizedBox(width: 8),
                const _Tag(label: '今天', color: _brandInk, background: _mint),
              ],
            ],
          ),
          for (final schedule in group.schedules)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: _PlanSection(
                schedule: schedule,
                plan: schedule.planTemplateId == null
                    ? null
                    : plans[schedule.planTemplateId],
                loading:
                    loadingPlans &&
                    schedule.planTemplateId != null &&
                    !failedPlanIds.contains(schedule.planTemplateId),
                failed:
                    schedule.planTemplateId != null &&
                    failedPlanIds.contains(schedule.planTemplateId),
                onActionTap: onActionTap,
                onDeleteAction: (item) => onDeleteAction(schedule, item),
              ),
            ),
        ],
      ),
    );
  }
}

class _PlanSection extends StatelessWidget {
  const _PlanSection({
    required this.schedule,
    required this.plan,
    required this.loading,
    required this.failed,
    required this.onActionTap,
    required this.onDeleteAction,
  });

  final UserPlanSchedule schedule;
  final PlanTemplate? plan;
  final bool loading;
  final bool failed;
  final ValueChanged<PlanTemplateItem> onActionTap;
  final ValueChanged<PlanTemplateItem> onDeleteAction;

  @override
  Widget build(BuildContext context) {
    final name = (plan?.name ?? schedule.planName ?? '').trim();
    final title = name.isEmpty ? '训练计划' : name;
    final minutes = plan?.estMinutes ?? schedule.estMinutes;
    final actionCount = plan?.items.length;
    final meta = [
      if (minutes != null && minutes > 0) '预计 $minutes 分钟',
      if (actionCount != null) '$actionCount 个动作',
    ].join(' · ');
    final status = _statusStyle(schedule.status);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: _ink,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w800,
                  height: 1.2,
                ),
              ),
            ),
            const SizedBox(width: 8),
            _Tag(
              label: status.label,
              color: status.color,
              background: status.background,
            ),
          ],
        ),
        if (meta.isNotEmpty) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              const Icon(Icons.schedule_rounded, size: 13, color: _hint),
              const SizedBox(width: 4),
              Text(meta, style: const TextStyle(color: _hint, fontSize: 11.5)),
            ],
          ),
        ],
        const SizedBox(height: 4),
        if (plan != null && plan!.items.isNotEmpty)
          for (var i = 0; i < plan!.items.length; i++) ...[
            if (i > 0) const Divider(height: 1, thickness: 1, color: _line),
            _ActionRow(
              index: i,
              item: plan!.items[i],
              onTap: () => onActionTap(plan!.items[i]),
              onDelete: () => onDeleteAction(plan!.items[i]),
            ),
          ]
        else if (loading)
          const _PlanHint(loading: true)
        else if (failed)
          const _PlanHint(text: '动作详情加载失败')
        else if (plan != null)
          const _PlanHint(text: '暂无动作明细')
        else
          const _PlanHint(text: '未关联计划模板'),
      ],
    );
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.index,
    required this.item,
    required this.onTap,
    required this.onDelete,
  });

  final int index;
  final PlanTemplateItem item;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 9),
          child: Row(
            children: [
              SizedBox(
                width: 26,
                child: Text(
                  '${index + 1}'.padLeft(2, '0'),
                  style: const TextStyle(
                    color: _hint,
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: _ink,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Text(
                          item.targetLabel,
                          style: const TextStyle(color: _hint, fontSize: 11),
                        ),
                        if (item.isAiCoaching) ...[
                          const SizedBox(width: 6),
                          const _Tag(
                            label: 'AI 指导',
                            color: _brandInk,
                            background: _mint,
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: onDelete,
                tooltip: '删除动作',
                icon: const Icon(Icons.delete_outline_rounded, size: 17),
                style: IconButton.styleFrom(
                  fixedSize: const Size(30, 30),
                  padding: EdgeInsets.zero,
                  foregroundColor: _hint,
                ),
              ),
              const Icon(Icons.chevron_right, size: 15, color: _hint),
            ],
          ),
        ),
      ),
    );
  }
}

class _PlanHint extends StatelessWidget {
  const _PlanHint({this.text, this.loading = false});

  final String? text;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          if (loading) ...[
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 8),
          ] else ...[
            const Icon(Icons.info_outline_rounded, size: 14, color: _hint),
            const SizedBox(width: 6),
          ],
          Expanded(
            child: Text(
              loading ? '正在读取动作…' : text ?? '',
              style: const TextStyle(color: _hint, fontSize: 11.5),
            ),
          ),
        ],
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag({
    required this.label,
    required this.color,
    required this.background,
  });

  final String label;
  final Color color;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          height: 1.1,
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 状态视图

class _DeleteConfirmDialog extends StatelessWidget {
  const _DeleteConfirmDialog({
    required this.title,
    required this.detail,
    required this.message,
  });

  final String title;
  final String detail;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 32),
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 22, 20, 16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(22),
          boxShadow: const [
            BoxShadow(
              color: Color(0x330E1726),
              blurRadius: 40,
              offset: Offset(0, 20),
              spreadRadius: -20,
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: _danger.withAlpha(24),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.delete_outline_rounded,
                    size: 20,
                    color: _danger,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      color: _ink,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      height: 1.2,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: _field,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                detail,
                style: const TextStyle(
                  color: _body,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  height: 1.4,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              message,
              style: const TextStyle(color: _hint, fontSize: 12, height: 1.6),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(
                  child: TextButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    style: TextButton.styleFrom(
                      minimumSize: const Size.fromHeight(46),
                      foregroundColor: _body,
                      backgroundColor: _field,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: const Text(
                      '取消',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.of(context).pop(true),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(46),
                      backgroundColor: _danger,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: const Text(
                      '删除',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DeleteBackground extends StatelessWidget {
  const _DeleteBackground();

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.only(right: 24),
      alignment: Alignment.centerRight,
      decoration: BoxDecoration(
        color: _danger,
        borderRadius: BorderRadius.circular(20),
      ),
      child: const Icon(Icons.delete_rounded, color: Colors.white, size: 24),
    );
  }
}

class _EmptyView extends StatelessWidget {
  const _EmptyView();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 40),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _line),
      ),
      child: Column(
        children: [
          Container(
            width: 54,
            height: 54,
            decoration: const BoxDecoration(
              color: _mint,
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.event_note_rounded,
              color: _brandInk,
              size: 24,
            ),
          ),
          const SizedBox(height: 14),
          const Text(
            '暂无训练计划',
            style: TextStyle(
              color: _ink,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            '当前范围内还没有安排训练',
            style: TextStyle(color: _hint, fontSize: 11.5),
          ),
        ],
      ),
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 54,
              height: 54,
              decoration: const BoxDecoration(
                color: _mint,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.cloud_off_rounded,
                color: _brandInk,
                size: 24,
              ),
            ),
            const SizedBox(height: 14),
            const Text(
              '训练计划加载失败',
              style: TextStyle(
                color: _ink,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: _hint, fontSize: 11.5, height: 1.4),
            ),
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: onRetry,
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
}

// ────────────────────────────────────────────────────────────── 工具

const _weekdayLabels = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

bool _sameDate(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

String _formatDay(DateTime date) => '${date.month}月${date.day}日';

String _weekday(DateTime date) => _weekdayLabels[date.weekday - 1];

({String label, Color color, Color background}) _statusStyle(String? status) {
  switch (status) {
    case 'done':
      return (label: '已完成', color: _success, background: _successBg);
    case 'skipped':
      return (label: '已跳过', color: _hint, background: _field);
    default:
      return (label: '待训练', color: _brandInk, background: _mint);
  }
}

// ────────────────────────────────────────────────────────────────── 色板

const _bg = Color(0xFFF4F7FB);
const _ink = Color(0xFF0E1726);
const _body = Color(0xFF5A6B85);
const _hint = Color(0xFF97A5BB);
const _line = Color(0xFFE6EBF3);
const _field = Color(0xFFF6F8FC);
const _mint = Color(0xFFE8F9F3);
const _danger = Color(0xFFF2495C);
const _success = Color(0xFF16A34A);
const _successBg = Color(0xFFE8F7EC);
const _brand = Color(0xFF00C48C);
const _brandInk = Color(0xFF00A87A);

/// 深色 Hero：与首页 / 我的 / 编辑资料保持同一套角度与色阶。
const _heroGradient = LinearGradient(
  colors: [Color(0xFF0B1424), Color(0xFF132238), Color(0xFF16304A)],
  stops: [0, 0.58, 1],
  begin: Alignment(-0.2, -1),
  end: Alignment(0.2, 1),
);
