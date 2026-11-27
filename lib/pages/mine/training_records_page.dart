import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api/business/workout_session_report_api.dart';
import '../../app/modal.dart';
import '../../models/workout_session_report.dart';
import '../../utils/ui.dart';

/// 训练档案：按时间段分页查看每一次训练的报告。
///
/// 对接后台 `AppWorkoutSessionReportController`：
/// `GET /app/business/report/mine`，参数 `pageNum`、`pageSize`、`beginDate`、`endDate`。
/// 列表按训练日期倒序，一条记录 = 一次训练里的一个动作。
class TrainingRecordsPage extends StatefulWidget {
  const TrainingRecordsPage({super.key, this.api, this.now});

  /// 训练档案接口，默认走 [WorkoutSessionReportApi.instance]。
  final WorkoutSessionReportApi? api;

  /// 测试 / 预览时可固定“今天”，用于计算近 7 / 30 天。
  final DateTime? now;

  @override
  State<TrainingRecordsPage> createState() => _TrainingRecordsPageState();
}

class _TrainingRecordsPageState extends State<TrainingRecordsPage> {
  static const _gutter = 22.0;
  static const _pageSize = 200;
  static const _weekdayShort = ['一', '二', '三', '四', '五', '六', '日'];

  /// 时间段只提供「近 7 天 / 近 30 天」两个选项。
  static const _quickRangeOptions = [_QuickRange.last7, _QuickRange.last30];

  final _scrollController = ScrollController();

  List<WorkoutSessionReport> _items = const [];
  int _total = 0;
  int _pageNum = 1;
  bool _hasMore = true;

  bool _loadingFirst = true;
  bool _loadingMore = false;
  bool _loadMoreFailed = false;
  String? _error;

  DateTime? _beginDate;
  DateTime? _endDate;
  _QuickRange? _quickRange = _QuickRange.all;
  DateTime? _selectedDate;

  WorkoutSessionReportApi get _api =>
      widget.api ?? WorkoutSessionReportApi.instance;

  DateTime get _today {
    final value = widget.now ?? DateTime.now();
    return DateTime(value.year, value.month, value.day);
  }

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _loadFirstPage();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  // ======================= 数据 =======================

  Future<void> _loadFirstPage() async {
    setState(() {
      _loadingFirst = true;
      _loadMoreFailed = false;
    });
    try {
      final page = await _api.listMine(
        beginDate: _beginDate,
        endDate: _endDate,
        pageNum: 1,
        pageSize: _pageSize,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _items = page.rows;
        _total = page.total;
        _pageNum = 1;
        _hasMore = _items.length < _total;
        _loadingFirst = false;
        _error = null;
      });
    } catch (error, stackTrace) {
      logUiError('加载训练档案失败', error, stackTrace);
      if (!mounted) {
        return;
      }
      final hasItems = _items.isNotEmpty;
      setState(() {
        _loadingFirst = false;
        _error = error.toString();
      });
      if (hasItems) {
        Modal.of(context).msgError('刷新失败：$error');
      }
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || _loadingFirst || !_hasMore) {
      return;
    }
    setState(() {
      _loadingMore = true;
      _loadMoreFailed = false;
    });
    try {
      final nextPage = _pageNum + 1;
      final page = await _api.listMine(
        beginDate: _beginDate,
        endDate: _endDate,
        pageNum: nextPage,
        pageSize: _pageSize,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _items = [..._items, ...page.rows];
        _total = page.total;
        _pageNum = nextPage;
        _hasMore = _items.length < _total;
        _loadingMore = false;
      });
    } catch (error, stackTrace) {
      logUiError('加载更多训练档案失败', error, stackTrace);
      if (!mounted) {
        return;
      }
      setState(() {
        _loadingMore = false;
        _loadMoreFailed = true;
      });
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - 240) {
      _loadMore();
    }
  }

  /// 切换时间段：清空旧数据后从第一页重新拉取。
  void _applyRange(DateTime? begin, DateTime? end, _QuickRange? quick) {
    setState(() {
      _beginDate = begin;
      _endDate = end;
      _quickRange = quick;
      _selectedDate = null;
      _items = const [];
      _total = 0;
      _hasMore = true;
      _error = null;
    });
    _loadFirstPage();
  }

  void _selectQuickRange(_QuickRange range) {
    if (range.days == 0) {
      _applyRange(null, null, range);
      return;
    }
    final today = _today;
    _applyRange(today.subtract(Duration(days: range.days)), today, range);
  }

  void _resetRange() => _applyRange(null, null, _QuickRange.all);

  bool get _hasFilter =>
      _quickRange != _QuickRange.all || _beginDate != null || _endDate != null;

  String get _rangeLabel {
    final begin = _beginDate;
    final end = _endDate;
    if (begin == null && end == null) {
      return '全部时间';
    }
    if (begin != null && end != null) {
      return '${_formatDate(begin)} ~ ${_formatDate(end)}';
    }
    if (begin != null) {
      return '${_formatDate(begin)} 起';
    }
    return '截至 ${_formatDate(end!)}';
  }

  // ======================= 概览数据 =======================

  List<WorkoutSessionReport> get _monthReports {
    final year = _today.year;
    final month = _today.month;
    return _items.where((report) {
      final date = report.sessionDate;
      return date != null && date.year == year && date.month == month;
    }).toList();
  }

  Set<DateTime> get _monthTrainedDates {
    return _monthReports
        .map((report) => report.sessionDate)
        .whereType<DateTime>()
        .toSet();
  }

  int get _monthlySessions => _monthTrainedDates.length;

  int get _monthlyMinutes {
    final seconds = _monthReports.fold<int>(
      0,
      (sum, report) => sum + (report.durationSeconds ?? 0),
    );
    return (seconds / 60).round();
  }

  double? get _averageQuality {
    final scores = <double>[];
    for (final report in _monthReports) {
      if (report.formScore != null) {
        scores.add(report.formScore!);
      }
    }
    if (scores.isEmpty) {
      return null;
    }
    return scores.reduce((a, b) => a + b) / scores.length;
  }

  /// 连续训练天数：从今天（或昨天）往前数。
  int get _streakDays {
    final dates = _items
        .map((report) => report.sessionDate)
        .whereType<DateTime>()
        .toSet();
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

  /// 本周（周一到周日）每天的训练消耗千卡。
  List<double> get _weekCalorieValues {
    final start = _today.subtract(Duration(days: _today.weekday - 1));
    final values = List<double>.filled(7, 0);
    for (final report in _items) {
      final date = report.sessionDate;
      if (date == null) {
        continue;
      }
      final diff = date.difference(start).inDays;
      if (diff >= 0 && diff < 7) {
        values[diff] += report.calories ?? 0;
      }
    }
    return values;
  }

  double get _weekCaloriesTotal =>
      _weekCalorieValues.fold<double>(0, (sum, value) => sum + value);

  double get _previousWeekCalories {
    final start = _today.subtract(Duration(days: _today.weekday - 1 + 7));
    var total = 0.0;
    for (final report in _items) {
      final date = report.sessionDate;
      if (date == null) {
        continue;
      }
      final diff = date.difference(start).inDays;
      if (diff >= 0 && diff < 7) {
        total += report.calories ?? 0;
      }
    }
    return total;
  }

  String get _weekCompareLabel {
    final current = _weekCaloriesTotal;
    final previous = _previousWeekCalories;
    if (previous <= 0) {
      return current > 0 ? '本周开始记录' : '暂无消耗数据';
    }
    final delta = ((current - previous) / previous * 100).round();
    if (delta == 0) {
      return '与上周持平';
    }
    return delta > 0 ? '比上周多 $delta%' : '比上周少 ${delta.abs()}%';
  }

  /// 日历选中某天后，列表只显示当天的报告；未选中时显示全部。
  List<WorkoutSessionReport> get _visibleItems {
    final selected = _selectedDate;
    if (selected == null) {
      return _items;
    }
    return _items
        .where(
          (report) =>
              report.sessionDate != null &&
              _isSameDate(report.sessionDate!, selected),
        )
        .toList();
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

  // ======================= UI =======================

  Widget _buildOverviewColumn() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildFilterCard(),
        const SizedBox(height: 14),
        _buildMonthSummaryCard(),
        const SizedBox(height: 14),
        _buildWeeklyBarsCard(),
        const SizedBox(height: 14),
        _buildMonthCalendarCard(),
      ],
    );
  }

  BoxDecoration get _cardDecoration => BoxDecoration(
    color: Colors.white,
    borderRadius: BorderRadius.circular(17),
    border: Border.all(color: _line),
    boxShadow: const [
      BoxShadow(
        color: Color(0x1A0E1726),
        blurRadius: 18,
        offset: Offset(0, 8),
        spreadRadius: -14,
      ),
    ],
  );

  Widget _buildMonthSummaryCard() {
    final average = _averageQuality;
    final quality = average == null
        ? '平均动作质量 —'
        : '平均动作质量 ${average.toStringAsFixed(0)}%';
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 17, 18, 17),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF123B32), Color(0xFF1B5A48)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        boxShadow: const [
          BoxShadow(
            color: Color(0x33123B32),
            blurRadius: 22,
            offset: Offset(0, 10),
            spreadRadius: -12,
          ),
        ],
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
                    fontWeight: FontWeight.w800,
                    height: 1.1,
                  ),
                ),
                TextSpan(
                  text: '  · 共 $_monthlyMinutes 分钟',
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
              _summaryMeta(Icons.workspace_premium_outlined, quality),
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
        Icon(icon, size: 14, color: const Color(0xFFFFD37A)),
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

  Widget _buildWeeklyBarsCard() {
    final week = _weekCalorieValues;
    final maxValue = week.reduce((a, b) => a > b ? a : b);
    final peak = maxValue <= 0 ? 1.0 : maxValue;
    final total = _weekCaloriesTotal;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      decoration: _cardDecoration,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                '每日消耗',
                style: TextStyle(
                  color: _ink,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const Spacer(),
              const Text(
                '本周训练消耗 ›',
                style: TextStyle(color: _hint, fontSize: 10.5),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: _formatCalories(total),
                  style: const TextStyle(
                    color: _ink,
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                    height: 1.1,
                  ),
                ),
                TextSpan(
                  text: ' 千卡 · $_weekCompareLabel',
                  style: const TextStyle(
                    color: _hint,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 96,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (var i = 0; i < 7; i++)
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(right: i == 6 ? 0 : 6),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Text(
                            week[i] > 0 ? week[i].round().toString() : '',
                            style: const TextStyle(
                              color: _hint,
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 3),
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 260),
                            height: week[i] <= 0
                                ? 4.0
                                : 6.0 + (week[i] / peak) * 46,
                            decoration: BoxDecoration(
                              color: i == _today.weekday - 1
                                  ? _brandInk
                                  : _brand.withAlpha(80),
                              borderRadius: BorderRadius.circular(6),
                            ),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            _weekdayShort[i],
                            style: TextStyle(
                              color: i == _today.weekday - 1
                                  ? _brandInk
                                  : _hint,
                              fontSize: 10,
                              fontWeight: i == _today.weekday - 1
                                  ? FontWeight.w800
                                  : FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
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
                  fontWeight: FontWeight.w800,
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
        value: SystemUiOverlayStyle.light.copyWith(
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
                onRefresh: _loadFirstPage,
                color: _brandInk,
                child: CustomScrollView(
                  controller: _scrollController,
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
    final summary = _loadingFirst ? '正在加载…' : '共 $_total 条记录';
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
          Row(
            children: [
              const Text(
                '时间段',
                style: TextStyle(
                  color: _ink,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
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
    if (_loadingFirst) {
      return const [
        SliverFillRemaining(hasScrollBody: false, child: _LoadingView()),
      ];
    }
    if (_error != null && _items.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: _ErrorView(message: _error!, onRetry: _loadFirstPage),
        ),
      ];
    }
    if (_items.isEmpty) {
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
                fontWeight: FontWeight.w800,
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
          itemBuilder: (context, index) => _ReportCard(report: visible[index]),
        ),
      ),
      SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            _gutter,
            4,
            _gutter,
            24 + MediaQuery.paddingOf(context).bottom,
          ),
          child: _ListFooter(
            loading: _loadingMore,
            failed: _loadMoreFailed,
            hasMore: _hasMore,
            onLoadMore: _loadMore,
          ),
        ),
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
          Text(
            title,
            style: const TextStyle(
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
  const _ReportCard({required this.report});

  final WorkoutSessionReport report;

  @override
  Widget build(BuildContext context) {
    final title = report.exerciseName ?? '训练记录';
    final quality = _formatScore(report.formScore);
    final mode = _modeStyle(report.recordMode);
    final date = report.sessionDate;
    final day = date == null ? '—' : date.day.toString().padLeft(2, '0');
    final sets = report.totalSets;
    final reps = report.targetReps;
    final volume = sets == null
        ? ''
        : reps == null
        ? '$sets 组'
        : '$sets 组 × $reps 次';
    final duration = _formatDuration(report.durationSeconds);
    final calories = report.calories;
    final calorieText = calories != null && calories > 0
        ? '约 ${_formatCalories(calories)} 千卡'
        : '';
    final meta = [
      if (volume.isNotEmpty) volume,
      duration,
      if (calorieText.isNotEmpty) calorieText,
    ].where((part) => part != '—').join(' · ');
    final tags = <Widget>[
      if (mode != null)
        _Tag(label: mode.label, color: mode.color, background: mode.background),
      if ((report.feeling ?? '').isNotEmpty)
        _Tag(label: report.feeling!, color: _body, background: _field),
      if ((report.errorCount ?? 0) > 0)
        _Tag(
          label: '错误 ${report.errorCount} 次',
          color: _danger,
          background: _danger.withAlpha(20),
        ),
    ];

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: _line),
      ),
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
                    fontWeight: FontWeight.w800,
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
                    fontWeight: FontWeight.w800,
                    height: 1.2,
                  ),
                ),
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: _hint, fontSize: 10.5),
                  ),
                ],
                if (tags.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(spacing: 5, runSpacing: 5, children: tags),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: quality.isEmpty
                ? const [
                    Icon(
                      Icons.check_circle_rounded,
                      size: 20,
                      color: _brandInk,
                    ),
                    SizedBox(height: 2),
                    Text('已完成', style: TextStyle(color: _hint, fontSize: 9.5)),
                  ]
                : [
                    Text(
                      quality,
                      style: const TextStyle(
                        color: _brandInk,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        height: 1.1,
                      ),
                    ),
                    const SizedBox(height: 2),
                    const Text(
                      '动作质量',
                      style: TextStyle(color: _hint, fontSize: 9.5),
                    ),
                  ],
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

({String label, Color color, Color background})? _modeStyle(String? mode) {
  switch (mode) {
    case 'ai_coaching':
      return (label: 'AI 指导', color: _brandInk, background: _mint);
    case 'manual':
      return (label: '手动', color: _blue, background: _sky);
    default:
      return null;
  }
}

// ────────────────────────────────────────────────────────────── 列表状态

class _ListFooter extends StatelessWidget {
  const _ListFooter({
    required this.loading,
    required this.failed,
    required this.hasMore,
    required this.onLoadMore,
  });

  final bool loading;
  final bool failed;
  final bool hasMore;
  final VoidCallback onLoadMore;

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (failed) {
      return Center(
        child: TextButton(
          onPressed: onLoadMore,
          style: TextButton.styleFrom(foregroundColor: _brandInk),
          child: const Text('加载失败，点击重试'),
        ),
      );
    }
    if (hasMore) {
      return Center(
        child: TextButton(
          onPressed: onLoadMore,
          style: TextButton.styleFrom(foregroundColor: _brandInk),
          child: const Text('加载更多'),
        ),
      );
    }
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 12),
      child: Center(
        child: Text('没有更多了', style: TextStyle(color: _hint, fontSize: 11.5)),
      ),
    );
  }
}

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
                  ? FontWeight.w800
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

String _formatCalories(double value) {
  final rounded = value.round().toString();
  final buffer = StringBuffer();
  for (var i = 0; i < rounded.length; i++) {
    if (i > 0 && (rounded.length - i) % 3 == 0) {
      buffer.write(',');
    }
    buffer.write(rounded[i]);
  }
  return buffer.toString();
}

String _formatDate(DateTime? date) {
  if (date == null) {
    return '—';
  }
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '${date.year}-$month-$day';
}

String _formatScore(double? value) {
  if (value == null) {
    return '';
  }
  return value == value.roundToDouble()
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(1);
}

String _formatDuration(int? seconds) {
  if (seconds == null || seconds <= 0) {
    return '—';
  }
  if (seconds < 60) {
    return '$seconds 秒';
  }
  final minutes = seconds ~/ 60;
  final rest = seconds % 60;
  if (minutes >= 60) {
    final hours = minutes ~/ 60;
    final remainMinutes = minutes % 60;
    return remainMinutes == 0 ? '$hours 小时' : '$hours 小时 $remainMinutes 分';
  }
  return rest == 0 ? '$minutes 分' : '$minutes 分 $rest 秒';
}

// ────────────────────────────────────────────────────────────────── 色板

const _bg = Color(0xFFF4F7FB);
const _ink = Color(0xFF0E1726);
const _body = Color(0xFF5A6B85);
const _hint = Color(0xFF97A5BB);
const _line = Color(0xFFE6EBF3);
const _field = Color(0xFFF6F8FC);
const _mint = Color(0xFFE8F9F3);
const _sky = Color(0xFFEAF2FE);
const _danger = Color(0xFFF2495C);
const _brand = Color(0xFF00C48C);
const _brandInk = Color(0xFF00A87A);
const _blue = Color(0xFF2E7CF6);

/// 深色 Hero：与首页 / 我的 / 编辑资料保持同一套角度与色阶。
const _heroGradient = LinearGradient(
  colors: [Color(0xFF0B1424), Color(0xFF132238), Color(0xFF16304A)],
  stops: [0, 0.58, 1],
  begin: Alignment(-0.2, -1),
  end: Alignment(0.2, 1),
);
