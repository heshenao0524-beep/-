import 'package:flutter/material.dart';

import '../../app/lumi_design.dart';
import 'package:flutter/services.dart';

import '../../api/v1/report_v1_api.dart';
import '../../coach/training_records.dart';
import '../../coach/training_journal.dart';
import '../../app/app_session.dart';
import '../../models/v1/training_report.dart';
import '../../utils/ui.dart';
import '../session/video_review_page.dart';
import '../session/plan_video_review_page.dart';
import '../../video/training_video_store.dart';

/// 训练档案：查看每一次训练的报告。
///
/// 对接契约接口 `GET /api/v1/reports`（列表）与 `GET /api/v1/reports/{id}`
/// （详情），一条记录 = 一次训练。时间段筛选在本机完成，列表按训练日期倒序。
/// 接口拿不到时用本机的训练记录（训练结束时落的那一份），两边按 id 去重。
class TrainingRecordsPage extends StatefulWidget {
  const TrainingRecordsPage({super.key, this.api, this.now, this.journal});
  final TrainingJournal? journal;

  /// 报告接口，默认走 [ReportV1Api.instance]，测试可注入。
  final ReportV1Api? api;

  /// 测试 / 预览时可固定“今天”，用于计算近 7 / 30 天。
  final DateTime? now;

  @override
  State<TrainingRecordsPage> createState() => _TrainingRecordsPageState();
}

class _TrainingRecordsPageState extends State<TrainingRecordsPage> {
  static const _gutter = 22.0;
  static const _weekdayShort = ['一', '二', '三', '四', '五', '六', '日'];

  /// 时间段只提供「近 7 天 / 近 30 天」两个选项。
  static const _quickRangeOptions = [_QuickRange.last7, _QuickRange.last30];

  Map<String, String?> _localArchives = const {};
  List<TrainingReport> _items = const [];
  bool _loading = true;
  String? _error;

  _QuickRange _quickRange = _QuickRange.all;
  DateTime? _selectedDate;

  ReportV1Api get _api => widget.api ?? ReportV1Api.instance;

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
    setState(() => _loading = true);
    final owner = AppSession.current?.id ?? '';
    var local = <TrainingReport>[];
    List<TrainingReport> reports;
    String? failure;
    try {
      local = await deviceReports(owner, journal: widget.journal);
    } catch (error, stackTrace) {
      logUiError('本机训练记录暂不可读', error, stackTrace);
    }
    if (!mounted || (AppSession.current?.id ?? '') != owner) return;
    try {
      final remote = await _api.list();
      // 服务端有的记录不重复：本机也存了同 id 的那一份时只算一次。
      reports = mergeTrainingReports(local, remote);
    } catch (error, stackTrace) {
      // 报告接口没上线 / 断网：先看本机的训练记录，一条都没有才提示。
      logUiError('加载训练记录失败', error, stackTrace);
      reports = local;
      failure = local.isEmpty ? '训练记录暂时拿不到，稍后再试' : null;
    }
    if (!mounted) {
      return;
    }
    if ((AppSession.current?.id ?? '') != owner) return;
    // 日期解析失败的记录排在最后，保证列表整体仍按日期倒序。
    final sorted = [...reports]
      ..sort((a, b) {
        final da = DateTime.tryParse(a.date.replaceAll('/', '-'));
        final db = DateTime.tryParse(b.date.replaceAll('/', '-'));
        if (da == null && db == null) return 0;
        if (da == null) return 1;
        if (db == null) return -1;
        return db.compareTo(da);
      });
    setState(() {
      _localArchives = {for (final r in local) r.id: r.localVideoArchiveId};
      _items = sorted;
      _loading = false;
      _error = failure;
    });
  }

  /// 报告日期：契约里是字符串且格式未定，尽力解析成“天”。
  DateTime? _reportDate(TrainingReport report) {
    final text = report.date.trim();
    if (text.isEmpty) {
      return null;
    }
    final parsed =
        DateTime.tryParse(text) ?? DateTime.tryParse(text.replaceAll('/', '-'));
    if (parsed == null) {
      return null;
    }
    final day = parsed.toLocal();
    return DateTime(day.year, day.month, day.day);
  }

  void _selectQuickRange(_QuickRange range) {
    setState(() {
      _quickRange = range;
      _selectedDate = null;
    });
  }

  void _resetRange() => _selectQuickRange(_QuickRange.all);

  bool get _hasFilter => _quickRange != _QuickRange.all;

  String get _rangeLabel {
    if (_quickRange == _QuickRange.all) {
      return '全部时间';
    }
    final begin = _today.subtract(Duration(days: _quickRange.days));
    return '${_formatDate(begin)} ~ ${_formatDate(_today)}';
  }

  /// 时间段筛选后的记录（本机过滤，不再请求分页接口）。
  List<TrainingReport> get _filteredItems {
    if (_quickRange == _QuickRange.all) {
      return _items;
    }
    final begin = _today.subtract(Duration(days: _quickRange.days));
    return _items.where((report) {
      final date = _reportDate(report);
      return date != null && !date.isBefore(begin) && !date.isAfter(_today);
    }).toList();
  }

  /// 日历选中某天后，列表只显示当天的报告；未选中时显示全部。
  List<TrainingReport> get _visibleItems {
    final selected = _selectedDate;
    final items = _filteredItems;
    if (selected == null) {
      return items;
    }
    return items.where((report) {
      final date = _reportDate(report);
      return date != null && _isSameDate(date, selected);
    }).toList();
  }

  void _toggleSelectedDate(DateTime date) {
    setState(() {
      if (_selectedDate != null && _isSameDate(_selectedDate!, date)) {
        _selectedDate = null;
      } else {
        _selectedDate = DateTime(date.year, date.month, date.day);
      }
    });
  }

  void _clearSelectedDate() {
    setState(() => _selectedDate = null);
  }

  // ======================= 概览数据 =======================

  List<TrainingReport> get _monthReports {
    final year = _today.year;
    final month = _today.month;
    return _items.where((report) {
      final date = _reportDate(report);
      return date != null && date.year == year && date.month == month;
    }).toList();
  }

  Set<DateTime> get _monthTrainedDates {
    return _monthReports.map(_reportDate).whereType<DateTime>().toSet();
  }

  int get _monthlySessions => _monthTrainedDates.length;

  int get _monthlySets =>
      _monthReports.fold<int>(0, (sum, report) => sum + report.totalSets);

  int get _monthlyReps =>
      _monthReports.fold<int>(0, (sum, report) => sum + report.totalReps);

  /// 连续训练天数：从今天（或昨天）往前数。
  int get _streakDays {
    final dates = _items.map(_reportDate).whereType<DateTime>().toSet();
    if (dates.isEmpty) {
      return 0;
    }
    var cursor = _today;
    if (!dates.contains(cursor)) {
      cursor = cursor.subtract(const Duration(days: 1));
      if (!dates.contains(cursor)) {
        return 0;
      }
    }
    var count = 0;
    while (dates.contains(cursor)) {
      count++;
      cursor = cursor.subtract(const Duration(days: 1));
    }
    return count;
  }

  // ======================= 详情 =======================

  Future<void> _openDetail(TrainingReport report) async {
    final archive = _localArchives[report.id];
    TrainingVideoPlan? plan;
    if (archive != null) {
      try {
        plan = await TrainingVideoStore().planForExecution(archive);
      } catch (_) {
        /* 云端视频仍可单独回放。 */
      }
      if (!mounted) return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _ReportDetailSheet(
        report: report,
        localPlan: plan,
        loader: report.id.isEmpty || report.setFacts.isNotEmpty
            ? null
            : _api.detail,
      ),
    );
  }

  // ======================= UI =======================

  Widget _buildOverviewColumn() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildFilterCard(),
        const SizedBox(height: 14),
        _buildMonthSummaryCard(),
        const SizedBox(height: 14),
        _buildMonthCalendarCard(),
      ],
    );
  }

  BoxDecoration get _cardDecoration =>
      Lumi.cardDecoration(radius: Lumi.radiusLg);

  Widget _buildMonthSummaryCard() {
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 17, 18, 17),
      decoration: BoxDecoration(
        gradient: Lumi.ctaGradient,
        borderRadius: BorderRadius.circular(Lumi.radiusLg),
        boxShadow: Lumi.shadowCta,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${_today.month} 月训练概览',
            style: TextStyle(
              color: Colors.white.withAlpha(180),
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: '$_monthlySessions 次',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 26,
                    fontWeight: FontWeight.w600,
                    height: 1.1,
                  ),
                ),
                TextSpan(
                  text: '  · 共 $_monthlySets 组 / $_monthlyReps 次',
                  style: TextStyle(
                    color: Colors.white.withAlpha(210),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 13),
          Wrap(
            spacing: 14,
            runSpacing: 8,
            children: [
              _summaryMeta(
                Icons.local_fire_department_rounded,
                '连续 $_streakDays 天',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _summaryMeta(IconData icon, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: Lumi.darkAccent),
        const SizedBox(width: 4),
        Text(
          label,
          style: TextStyle(
            color: Colors.white.withAlpha(215),
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  Widget _buildMonthCalendarCard() {
    final first = DateTime(_today.year, _today.month, 1);
    final daysInMonth = DateTime(_today.year, _today.month + 1, 0).day;
    final leading = first.weekday - 1;
    final trained = _monthTrainedDates;
    final cells = <Widget>[
      for (final label in _weekdayShort)
        Center(
          child: Text(
            label,
            style: const TextStyle(
              color: _hint,
              fontSize: 10,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      for (var i = 0; i < leading; i++) const SizedBox.shrink(),
      for (var day = 1; day <= daysInMonth; day++)
        _CalendarDay(
          day: day,
          trained: trained.contains(DateTime(_today.year, _today.month, day)),
          today: day == _today.day,
          selected:
              _selectedDate != null &&
              _isSameDate(
                _selectedDate!,
                DateTime(_today.year, _today.month, day),
              ),
          onTap: () =>
              _toggleSelectedDate(DateTime(_today.year, _today.month, day)),
        ),
    ];
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
      decoration: _cardDecoration,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '${_today.year} 年 ${_today.month} 月',
                style: const TextStyle(
                  color: _ink,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              Text(
                '已完成 $_monthlySessions 次',
                style: const TextStyle(color: _hint, fontSize: 10.5),
              ),
            ],
          ),
          const SizedBox(height: 10),
          GridView.count(
            crossAxisCount: 7,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.zero,
            mainAxisSpacing: 6,
            crossAxisSpacing: 4,
            childAspectRatio: 1.15,
            children: cells,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.dark.copyWith(
          statusBarColor: Colors.transparent,
        ),
        child: Column(
          children: [
            _PageHeader(
              title: '训练档案',
              onBack: () => Navigator.of(context).pop(),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _load,
                color: _brandInk,
                child: CustomScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(
                        _gutter,
                        16,
                        _gutter,
                        0,
                      ),
                      sliver: SliverToBoxAdapter(child: _buildOverviewColumn()),
                    ),
                    ..._buildContentSlivers(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterCard() {
    final summary = _loading ? '正在加载…' : '共 ${_filteredItems.length} 条记录';
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: Lumi.cardDecoration(radius: Lumi.radiusLg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Text(
                '时间段',
                style: TextStyle(
                  color: _ink,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  height: 1.2,
                ),
              ),
              const Spacer(),
              if (_hasFilter)
                TextButton(
                  onPressed: _resetRange,
                  style: TextButton.styleFrom(
                    foregroundColor: _brandInk,
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(0, 28),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('重置'),
                ),
            ],
          ),
          const SizedBox(height: 12),
          // 时间段只读展示，不支持自定义日期区间
          _RangeField(label: _rangeLabel),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final range in _quickRangeOptions)
                _FilterChip(
                  label: range.label,
                  selected: _quickRange == range,
                  onTap: () => _selectQuickRange(range),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Text(summary, style: const TextStyle(color: _hint, fontSize: 11.5)),
        ],
      ),
    );
  }

  List<Widget> _buildContentSlivers() {
    if (_loading && _items.isEmpty) {
      return const [
        SliverFillRemaining(hasScrollBody: false, child: _LoadingView()),
      ];
    }
    if (_error != null && _items.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: _ErrorView(message: _error!, onRetry: _load),
        ),
      ];
    }
    if (_filteredItems.isEmpty) {
      return const [
        SliverFillRemaining(hasScrollBody: false, child: _EmptyView()),
      ];
    }
    final visible = _visibleItems;
    final section = SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(_gutter, 18, _gutter, 0),
        child: Row(
          children: [
            Text(
              _selectedDate == null
                  ? '最近训练'
                  : '${_formatDate(_selectedDate!)} 训练',
              style: const TextStyle(
                color: _ink,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            const Spacer(),
            if (_selectedDate != null)
              TextButton(
                onPressed: _clearSelectedDate,
                style: TextButton.styleFrom(
                  foregroundColor: _brandInk,
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(0, 26),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('查看全部'),
              ),
          ],
        ),
      ),
    );
    if (visible.isEmpty && _selectedDate != null) {
      return [
        section,
        SliverFillRemaining(
          hasScrollBody: false,
          child: _EmptyDayView(
            date: _selectedDate!,
            onClear: _clearSelectedDate,
          ),
        ),
      ];
    }
    return [
      section,
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(_gutter, 12, _gutter, 0),
        sliver: SliverList.builder(
          itemCount: visible.length,
          itemBuilder: (context, index) {
            final report = visible[index];
            return _ReportCard(
              report: report,
              date: _reportDate(report),
              onTap: () => _openDetail(report),
            );
          },
        ),
      ),
      SliverToBoxAdapter(
        child: SizedBox(height: 24 + MediaQuery.paddingOf(context).bottom),
      ),
    ];
  }
}

enum _QuickRange {
  all('全部', 0),
  last7('近 7 天', 6),
  last30('近 30 天', 29);

  const _QuickRange(this.label, this.days);

  final String label;
  final int days;
}

// ────────────────────────────────────────────────────────────── 深色返回栏

class _PageHeader extends StatelessWidget {
  const _PageHeader({required this.title, required this.onBack});

  final String title;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.only(
        top: MediaQuery.paddingOf(context).top,
        left: 8,
        right: Lumi.gutter,
      ),
      child: SizedBox(
        height: 50,
        child: Row(
          children: [
            IconButton(
              onPressed: onBack,
              tooltip: '返回',
              icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
              color: Lumi.ink,
              style: IconButton.styleFrom(
                fixedSize: const Size(40, 40),
                padding: EdgeInsets.zero,
                shape: const CircleBorder(),
              ),
            ),
            const SizedBox(width: 4),
            Text(
              title,
              style: const TextStyle(
                color: Lumi.ink,
                fontSize: 18,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.2,
                height: 1.2,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 筛选

/// 时间段展示：只读，不支持点击选择自定义日期区间。
class _RangeField extends StatelessWidget {
  const _RangeField({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      decoration: BoxDecoration(
        color: _field,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _line, width: 1.2),
      ),
      child: Row(
        children: [
          const Icon(Icons.date_range_rounded, size: 18, color: _brandInk),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: _ink,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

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
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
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

// ────────────────────────────────────────────────────────────── 记录卡片

class _ReportCard extends StatelessWidget {
  const _ReportCard({
    required this.report,
    required this.date,
    required this.onTap,
  });

  final TrainingReport report;
  final DateTime? date;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final actions = report.actions;
    final title = actions.isEmpty
        ? '训练记录'
        : actions.length == 1
        ? (actions.first.name.isEmpty ? '训练记录' : actions.first.name)
        : '${actions.first.name.isEmpty ? '训练' : actions.first.name} 等 ${actions.length} 个动作';
    final trained = date;
    final day = trained == null ? '—' : trained.day.toString().padLeft(2, '0');
    final meta = '${report.totalSets} 组 · ${report.totalReps} 次';
    final tags = <Widget>[
      if (report.fromJournal)
        _Tag(
          label: report.verified ? '已同步' : '本机记录 · 待同步',
          color: _blue,
          background: _sky,
        ),
      if (report.errorCount > 0)
        _Tag(
          label: '错误 ${report.errorCount} 次',
          color: _danger,
          background: _danger.withAlpha(20),
        ),
      if (report.videoUrl != null)
        const _Tag(label: '有复盘视频', color: _blue, background: _sky),
    ];

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: Lumi.cardDecoration(),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(Lumi.radiusMd),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Row(
              children: [
                SizedBox(
                  width: 38,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        day,
                        style: const TextStyle(
                          color: _ink,
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          height: 1.1,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _weekdayLabel(date),
                        style: const TextStyle(color: _hint, fontSize: 9.5),
                      ),
                    ],
                  ),
                ),
                Container(
                  width: 1,
                  height: 38,
                  margin: const EdgeInsets.only(left: 2, right: 11),
                  color: _line,
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: _ink,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          height: 1.2,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: _hint, fontSize: 10.5),
                      ),
                      if (tags.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Wrap(spacing: 5, runSpacing: 5, children: tags),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                const Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.chevron_right, size: 18, color: _hint),
                    SizedBox(height: 2),
                    Text('详情', style: TextStyle(color: _hint, fontSize: 9.5)),
                  ],
                ),
              ],
            ),
          ),
        ),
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

// ────────────────────────────────────────────────────────────── 详情弹层

/// 报告详情：点开卡片后拉取 `GET /api/v1/reports/{id}`，展示动作汇总与视频。
class _ReportDetailSheet extends StatefulWidget {
  const _ReportDetailSheet({required this.report, this.loader, this.localPlan});

  final TrainingVideoPlan? localPlan;

  /// 列表里的报告，详情加载失败时兜底展示。
  final TrainingReport report;

  /// 详情加载器；报告没有 id 时为 null，直接展示列表数据。
  final Future<TrainingReport> Function(String id)? loader;

  @override
  State<_ReportDetailSheet> createState() => _ReportDetailSheetState();
}

class _ReportDetailSheetState extends State<_ReportDetailSheet> {
  TrainingReport? _detail;
  bool _loading = false;
  bool _failed = false;

  String _factAction(TrainingReport r, Map<String, dynamic> f) =>
      r.actions.where((a) => a.code == f['action_code']).firstOrNull?.name ??
      '${f['action_code'] ?? '动作'}';
  TrainingReport get _report => _detail ?? widget.report;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final loader = widget.loader;
    if (loader == null) {
      return;
    }
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final detail = await loader(widget.report.id);
      if (!mounted) {
        return;
      }
      setState(() {
        _detail = detail;
        _loading = false;
      });
    } catch (error, stackTrace) {
      logUiError('加载训练报告详情失败', error, stackTrace);
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    final videoUrl = report.videoUrl;
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.78,
      ),
      padding: EdgeInsets.fromLTRB(
        20,
        16,
        20,
        16 + MediaQuery.paddingOf(context).bottom,
      ),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: _line,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Text(
                  report.date.isEmpty ? '训练报告' : '${report.date} 训练报告',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: _ink,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (_loading)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
          if (_failed) ...[
            const SizedBox(height: 8),
            const Text(
              '详情加载失败，先展示列表里的汇总数据',
              style: TextStyle(color: _hint, fontSize: 11),
            ),
          ],
          const SizedBox(height: 14),
          Row(
            children: [
              _detailStat('总组数', '${report.totalSets}'),
              _detailStat('总次数', '${report.totalReps}'),
              _detailStat(
                '纠错命中',
                report.setFacts.isNotEmpty &&
                        !report.setFacts.any(
                          (s) =>
                              (s['evaluated_reps'] ?? 0) > 0 ||
                              (s['errors'] as Map?)?.isNotEmpty == true,
                        )
                    ? '未评估'
                    : '${report.errorCount}',
              ),
            ],
          ),
          const SizedBox(height: 14),
          Flexible(
            child: report.setFacts.isNotEmpty
                ? ListView(
                    shrinkWrap: true,
                    children: [
                      for (final f in report.setFacts)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            '${_factAction(report, f)} · 第${f['set']}组 · ${f['reps']}次',
                          ),
                          subtitle: Text(
                            [
                              if (f['weight_kg'] != null)
                                '负重 ${f['weight_kg']} kg',
                              if (f['stopped_early'] == true) '本组提前结束',
                              if ((f['evaluated_reps'] ?? 0) == 0)
                                '未记录完整动作评估'
                              else
                                '有评估记录：${f['evaluated_reps']} 次',
                              if (f['errors'] is Map)
                                for (final e in (f['errors'] as Map).entries)
                                  '${e.key}：第 ${(e.value is List ? (e.value as List).join('、') : '—')} 次',
                              if (f['disputed'] is List &&
                                  (f['disputed'] as List).isNotEmpty)
                                '用户有异议：${(f['disputed'] as List).join('、')}',
                            ].join('；'),
                          ),
                        ),
                    ],
                  )
                : report.actions.isEmpty
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 18),
                    child: Text(
                      '这次训练没有动作明细',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: _hint, fontSize: 12),
                    ),
                  )
                : ListView.separated(
                    shrinkWrap: true,
                    itemCount: report.actions.length,
                    separatorBuilder: (_, _) =>
                        const Divider(height: 1, thickness: 1, color: _line),
                    itemBuilder: (context, index) {
                      final action = report.actions[index];
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 11),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                action.name.isEmpty
                                    ? (action.code.isEmpty
                                          ? '动作 ${index + 1}'
                                          : action.code)
                                    : action.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: _ink,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            Text(
                              '${action.sets} 组 · ${action.reps} 次',
                              style: const TextStyle(
                                color: _body,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (action.errors > 0) ...[
                              const SizedBox(width: 8),
                              _Tag(
                                label: '错误 ${action.errors}',
                                color: _danger,
                                background: _danger.withAlpha(20),
                              ),
                            ],
                          ],
                        ),
                      );
                    },
                  ),
          ),
          if (widget.localPlan != null || videoUrl != null) ...[
            const SizedBox(height: 12),
            SizedBox(
              height: 46,
              child: OutlinedButton.icon(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    // 复盘回放：签名 URL 过期时页面内提供重试与网页兜底。
                    builder: (_) => widget.localPlan != null
                        ? PlanVideoReviewPage(plan: widget.localPlan!)
                        : VideoReviewPage(videoUrl: videoUrl!, title: '训练视频复盘'),
                  ),
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: _brandInk,
                  side: const BorderSide(color: _line),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                icon: const Icon(Icons.play_circle_outline_rounded, size: 18),
                label: const Text(
                  '查看训练视频',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _detailStat(String label, String value) {
    return Expanded(
      child: Container(
        margin: const EdgeInsets.only(right: 8),
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: _field,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: _line),
        ),
        child: Column(
          children: [
            Text(
              value,
              style: const TextStyle(
                color: _ink,
                fontSize: 18,
                fontWeight: FontWeight.w600,
                height: 1.1,
              ),
            ),
            const SizedBox(height: 4),
            Text(label, style: const TextStyle(color: _hint, fontSize: 10.5)),
          ],
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 列表状态

class _LoadingView extends StatelessWidget {
  const _LoadingView();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 40),
      child: Center(child: CircularProgressIndicator(strokeWidth: 2.5)),
    );
  }
}

class _EmptyDayView extends StatelessWidget {
  const _EmptyDayView({required this.date, required this.onClear});

  final DateTime date;
  final VoidCallback onClear;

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
                Icons.calendar_today_rounded,
                color: _brandInk,
                size: 22,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              '${date.month} 月 ${date.day} 日没有训练记录',
              style: const TextStyle(
                color: _ink,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 10),
            TextButton(
              onPressed: onClear,
              style: TextButton.styleFrom(foregroundColor: _brandInk),
              child: const Text('查看全部记录'),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyView extends StatelessWidget {
  const _EmptyView();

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
                Icons.history_rounded,
                color: _brandInk,
                size: 24,
              ),
            ),
            const SizedBox(height: 14),
            const Text(
              '还没有训练记录',
              style: TextStyle(
                color: _ink,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              '完成一次训练后，报告会显示在这里',
              style: TextStyle(color: _hint, fontSize: 11.5),
            ),
          ],
        ),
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
              '训练档案加载失败',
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
                  borderRadius: BorderRadius.circular(Lumi.radiusPill),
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

// ────────────────────────────────────────────────────────────── 月历

class _CalendarDay extends StatelessWidget {
  const _CalendarDay({
    required this.day,
    required this.trained,
    required this.today,
    required this.selected,
    required this.onTap,
  });

  final int day;
  final bool trained;
  final bool today;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final background = today
        ? _brand
        : trained
        ? _mint
        : Colors.transparent;
    final foreground = today
        ? Colors.white
        : trained
        ? _brandInk
        : _body;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Center(
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: 28,
          height: 28,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: background,
            shape: BoxShape.circle,
            border: selected
                ? Border.all(color: _brandInk, width: 1.8)
                : trained && !today
                ? Border.all(color: _brand.withAlpha(55))
                : null,
          ),
          child: Text(
            '$day',
            style: TextStyle(
              color: foreground,
              fontSize: 10.5,
              fontWeight: trained || today || selected
                  ? FontWeight.w600
                  : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 格式化

String _weekdayLabel(DateTime? date) {
  if (date == null) {
    return '';
  }
  const labels = ['一', '二', '三', '四', '五', '六', '日'];
  return '周${labels[date.weekday - 1]}';
}

bool _isSameDate(DateTime a, DateTime b) {
  return a.year == b.year && a.month == b.month && a.day == b.day;
}

String _formatDate(DateTime? date) {
  if (date == null) {
    return '—';
  }
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '${date.year}-$month-$day';
}

// ────────────────────────────────────────────────────────────────── 色板

const _bg = Lumi.canvas;
const _ink = Lumi.ink;
const _body = Lumi.inkSecondary;
const _hint = Lumi.inkMuted;
const _line = Lumi.hairline;
const _field = Lumi.subtle;
const _mint = Lumi.skyTint;
const _sky = Lumi.skyTint;
const _danger = Lumi.danger;
const _brand = Lumi.accent;
const _brandInk = Lumi.accent;
const _blue = Lumi.accent;

/// 深色 Hero：与首页 / 我的 / 编辑资料保持同一套角度与色阶。
