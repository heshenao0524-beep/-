import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api/business/plan_template_api.dart';
import '../../api/business/schedule_api.dart';
import '../../app/app_tabs.dart';
import '../../app/home_refresh.dart';
import '../../app/app_session.dart';
import '../../app/modal.dart';
import '../../coach/session_loader.dart';
import '../../models/plan_template.dart';
import '../../models/user_plan_schedule.dart';
import '../../utils/ui.dart';
import '../plan/training_plan_page.dart';
import '../session/session_page.dart';
import 'exercise_detail_page.dart';

/// 今日首页。
///
/// 视觉稿：`design/LINA-商用布局-品牌焕新.html#today`。
/// 骨架依次是：深色品牌顶栏 → 问候语 / 头像 → 本周日历 → 今日训练主卡 →
/// 教练建议入口 → 当日动作列表。底部导航由 [MainShell] 提供，这里不再重复。
///
/// 数据来自 `GET /app/business/schedule/mine`：一次拉取本周（周一至周日）的
/// UserPlanSchedule，按日期分组后同时驱动周历小标和「今日动作」列表；
/// 切换日期只切换本地展示，不重新请求。
class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    this.scheduleApi,
    this.planTemplateApi,
    this.sessionLoader,
    this.sessionBuilder,
  });

  /// 排期接口，默认走 [ScheduleApi.instance]；预览/测试时可以注入假实现。
  final ScheduleApi? scheduleApi;

  /// 计划详情接口（带动作项），默认走 [PlanTemplateApi.instance]。
  final PlanTemplateApi? planTemplateApi;

  /// 把今日计划补齐成可训练的动作；默认走真实接口，测试可注入。
  final SessionLoader? sessionLoader;

  /// 创建训练流程页；测试可替换，避免创建摄像头。
  final Widget Function(SessionLoadResult result)? sessionBuilder;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  static const _gutter = 22.0;

  ScheduleApi get _api => widget.scheduleApi ?? ScheduleApi.instance;

  PlanTemplateApi get _planApi =>
      widget.planTemplateApi ?? PlanTemplateApi.instance;

  /// 今天（只保留年月日）。
  late final DateTime _today = _dateOnly(DateTime.now());

  /// 本周一，既是周历起点，也是接口查询的 beginDate。
  late final DateTime _weekStart = _today.subtract(
    Duration(days: _today.weekday - 1),
  );

  /// 当前选中的天在周历里的下标（0 = 周一），默认今天。
  late int _selected = _today.weekday - 1;

  List<UserPlanSchedule> _schedules = const [];

  /// 计划详情缓存（planTemplateId → 计划模板，含动作项）。
  final Map<int, PlanTemplate> _plans = {};

  /// 详情拉取失败的模板 id，失败后直接退回展示计划行，不再阻断页面。
  final Set<int> _failedPlanIds = {};

  /// 有排期的日期，用于周历上的小圆点。
  Set<DateTime> _plannedDates = const {};

  bool _loading = false;
  bool _startingAi = false;
  bool _loaded = false;
  bool _loadingPlans = false;
  String? _error;

  DateTime get _weekEnd => _weekStart.add(const Duration(days: 6));

  List<_WeekDay> get _week => [
    for (var i = 0; i < 7; i++)
      _WeekDay(
        label: _weekdayLabels[i],
        date: _weekStart.add(Duration(days: i)),
        isToday: _isSameDate(_weekStart.add(Duration(days: i)), _today),
        planned: _plannedDates.contains(_weekStart.add(Duration(days: i))),
      ),
  ];

  @override
  void initState() {
    super.initState();
    HomeRefresh.tick.addListener(_onRefreshRequested);
    _loadSchedules();
  }

  @override
  void dispose() {
    HomeRefresh.tick.removeListener(_onRefreshRequested);
    super.dispose();
  }

  void _onRefreshRequested() {
    if (mounted) {
      _loadSchedules();
    }
  }

  /// 拉取本周排期，再按 planTemplateId 补齐计划详情（动作项）。
  /// 首次进入、下拉刷新、失败重试都走这里。
  Future<void> _loadSchedules() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final schedules = await _api.listMine(
        beginDate: _weekStart,
        endDate: _weekEnd,
      );
      if (!mounted) return;
      // 每次刷新都重新拉计划详情，避免计划里的动作改动后页面还是旧数据
      final planIds = {
        for (final schedule in schedules)
          if (schedule.planTemplateId != null) schedule.planTemplateId!,
      };
      setState(() {
        _schedules = schedules;
        _plannedDates = {
          for (final schedule in schedules) _dateOnly(schedule.scheduledDate),
        };
        _plans.clear();
        _failedPlanIds.clear();
        _loadingPlans = planIds.isNotEmpty;
      });
      await _loadPlans(planIds);
    } catch (error, stackTrace) {
      logUiError('加载本周训练排期失败', error, stackTrace);
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          _loaded = true;
        });
      }
    }
  }

  /// 并发拉取计划详情，单个失败只影响那一个计划。
  Future<void> _loadPlans(Set<int> planIds) async {
    if (planIds.isEmpty) return;
    final plans = await Future.wait([for (final id in planIds) _loadPlan(id)]);
    if (!mounted) return;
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
      return await _planApi.getTemplate(id);
    } catch (error, stackTrace) {
      logUiError('加载计划详情失败（planTemplateId=$id）', error, stackTrace);
      if (mounted) setState(() => _failedPlanIds.add(id));
      return null;
    }
  }

  PlanTemplate? _planFor(UserPlanSchedule schedule) {
    final id = schedule.planTemplateId;
    return id == null ? null : _plans[id];
  }

  /// 已完成 / 已跳过的排期不能再从按钮开始。
  /// 状态值依据：plan_editor、reminder_planner 用 'planned' / 'done'，
  /// 排期列表徽章和计划页用 'done' / 'skipped'；代码里没有 completed / cancelled。
  static bool _isStartable(UserPlanSchedule s) =>
      s.status != 'done' && s.status != 'skipped';

  /// 可开始指导的动作：只取未完成的排期；同一计划内按 orderNo 稳定排序，
  /// 没有 orderNo 的排在后面并保持接口顺序。
  List<PlanTemplateItem> _startableItemsOn(DateTime date) {
    final result = <PlanTemplateItem>[];
    for (final schedule in _schedulesOn(date)) {
      if (!_isStartable(schedule)) continue;
      final items = _planFor(schedule)?.items ?? const <PlanTemplateItem>[];
      final indexed = [for (var i = 0; i < items.length; i++) (i, items[i])];
      indexed.sort((a, b) {
        final c = (a.$2.orderNo ?? 1 << 30).compareTo(b.$2.orderNo ?? 1 << 30);
        return c != 0 ? c : a.$1.compareTo(b.$1);
      });
      result.addAll(indexed.map((e) => e.$2));
    }
    return result;
  }

  /// 这一天有没有可以做 AI 指导的动作。
  bool _hasAiItems(DateTime date) =>
      _startableItemsOn(date).any((i) => i.isAiCoaching);

  /// 底部「开始 AI 指导」：把今天所有 AI 动作连起来做。
  Future<void> _startAiGuidance() async {
    if (_startingAi) return;
    final startable = _startableItemsOn(_today);
    final items = startable.where((i) => i.isAiCoaching).toList();
    final manualCount = startable.length - items.length;
    if (items.isEmpty) {
      Modal.of(context).msg('今天没有支持 AI 指导的动作');
      return;
    }
    setState(() => _startingAi = true);
    SessionLoadResult result;
    try {
      result = await (widget.sessionLoader ?? SessionLoader()).load(items);
    } catch (error, stackTrace) {
      logUiError('加载 AI 指导动作失败', error, stackTrace);
      if (mounted) {
        setState(() => _startingAi = false);
        Modal.of(context).msg('动作没加载出来，再试一次');
      }
      return;
    }
    if (!mounted) return;
    setState(() => _startingAi = false);
    if (result.isEmpty) {
      final why = result.skipped.isEmpty
          ? '今天没有支持 AI 指导的动作'
          : '今天的动作我暂时都指导不了：${result.skipped.map((s) => '${s.name}（${s.reason}）').join('、')}';
      Modal.of(context).msg(why);
      return;
    }
    if (result.skipped.isNotEmpty || manualCount > 0) {
      // 有被跳过 / 需要自己练的：弹确认框，用户知情后再开始（toast 会随页面跳转消失）。
      final lines = [
        if (result.skipped.isNotEmpty)
          '已跳过：${result.skipped.map((s) => '${s.name}（${s.reason}）').join('、')}',
        if (manualCount > 0) '另有 $manualCount 个手动动作需要你自己练，不在这次指导里',
      ];
      final go = await Modal.of(
        context,
      ).confirm(lines.join('\n'), title: '这次指导的范围', confirmText: '开始');
      if (!go || !mounted) return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            widget.sessionBuilder?.call(result) ??
            SessionPage(
              exercises: [for (final e in result.entries) e.planned],
              exerciseModels: [for (final e in result.entries) e.exercise],
              nickname: AppSessionScope.of(context).name,
            ),
      ),
    );
    if (mounted) HomeRefresh.trigger();
  }

  /// 选中日期的排期，按接口返回顺序展示。
  List<UserPlanSchedule> _schedulesOn(DateTime date) => [
    for (final schedule in _schedules)
      if (_isSameDate(schedule.scheduledDate, date)) schedule,
  ];

  @override
  Widget build(BuildContext context) {
    final session = AppSessionScope.of(context);
    final week = _week;
    final day = week[_selected];
    final schedules = _schedulesOn(day.date);

    return Scaffold(
      backgroundColor: _bg,
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
        ),
        child: Column(
          children: [
            const _BrandHeader(),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _loadSchedules,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(_gutter, 16, _gutter, 28),
                  children: [
                    _GreetingBar(name: session.name, avatar: session.avatar),
                    const SizedBox(height: 20),
                    _WeekStrip(
                      days: week,
                      selected: _selected,
                      onSelected: (index) => setState(() => _selected = index),
                    ),
                    const SizedBox(height: 20),

                    const SizedBox(height: 14),
                    _CoachTip(onTap: _openAiCoach),
                    _SectionHead(
                      title: day.isToday ? '今日动作' : '当日动作',
                      onMore: () => _openTrainingPlan(context),
                    ),
                    ..._buildDaySchedule(context, day, schedules),
                  ],
                ),
              ),
            ),
            if (day.isToday &&
                _loaded &&
                _error == null &&
                _hasAiItems(day.date))
              _StartAiBar(busy: _startingAi, onTap: _startAiGuidance),
          ],
        ),
      ),
    );
  }

  /// 当天的动作列表：把计划详情里的动作项按计划顺序摊平；
  /// 计划详情没拉到（比如没权限）时退回显示计划本身。
  List<Widget> _buildDaySchedule(
    BuildContext context,
    _WeekDay day,
    List<UserPlanSchedule> schedules,
  ) {
    if (_error != null) {
      return [_ScheduleError(message: _error!, onRetry: _loadSchedules)];
    }
    if (!_loaded) {
      return const [_ScheduleLoading()];
    }
    if (schedules.isEmpty) {
      return [_EmptySchedule(isToday: day.isToday)];
    }
    if (_loadingPlans && !schedules.any((s) => _planFor(s) != null)) {
      return const [_ScheduleLoading()];
    }

    final widgets = <Widget>[];
    var tint = 0;
    for (final schedule in schedules) {
      final plan = _planFor(schedule);
      if (plan == null || plan.items.isEmpty) {
        widgets.add(
          _ScheduleTile(
            schedule: schedule,
            tint: tint++,
            onTap: () => _comingSoon(context, '计划详情'),
          ),
        );
        continue;
      }
      for (final item in plan.items) {
        widgets.add(
          _ActionTile(
            item: item,
            tint: tint++,
            onTap: () => _openExercise(context, item),
          ),
        );
      }
    }

    return widgets;
  }

  /// 今日动作 → 动作详情，把计划项（含今日组数 / 次数）带过去。
  void _openExercise(BuildContext context, PlanTemplateItem item) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => ExerciseDetailPage(item: item)),
    );
  }

  /// 切到底部「Lina教练」Tab。
  void _openAiCoach() {
    FocusManager.instance.primaryFocus?.unfocus();
    AppTabs.index.value = AppTabs.coach;
  }

  /// 查看计划 → 跳转「我的 → 训练计划」页面。
  ///
  /// 不用默认的 [MaterialPageRoute]：首页是深色底、计划页是浅色底，Android 默认的
  /// Zoom 转场在推入时会铺一层接近白色的 scrim（`backgroundColor` 缺省取
  /// `colorScheme.surface`，不透明度最高 0.6），深色页跳浅色页就会看到一下白闪。
  /// 改成淡入转场后不再有这层 scrim。
  void _openTrainingPlan(BuildContext context) {
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 240),
        reverseTransitionDuration: const Duration(milliseconds: 200),
        pageBuilder: (_, _, _) => const TrainingPlanPage(),
        transitionsBuilder: (_, animation, _, child) {
          return FadeTransition(
            opacity: animation.drive(CurveTween(curve: Curves.easeOutCubic)),
            child: child,
          );
        },
      ),
    );
  }

  /// 其他尚未开放的模块：统一弹「建设中」提示。
  void _comingSoon(BuildContext context, String module) {
    Modal.of(context).msg('$module模块建设中~');
  }
}

// ────────────────────────────────────────────────────────────── 日期工具

const _weekdayLabels = ['一', '二', '三', '四', '五', '六', '日'];

DateTime _dateOnly(DateTime date) => DateTime(date.year, date.month, date.day);

bool _isSameDate(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

// ────────────────────────────────────────────────────────────── 深色品牌顶栏

class _BrandHeader extends StatelessWidget {
  const _BrandHeader();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.only(
        top: MediaQuery.paddingOf(context).top + 10,
        left: 22,
        right: 14,
        bottom: 14,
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
          const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '聆悦健身',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 25,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 2.6,
                  height: 1,
                ),
              ),
              SizedBox(height: 5),
              Text(
                'PERSONAL TRAINING',
                style: TextStyle(
                  color: Color(0x80FFFFFF),
                  fontSize: 6.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.8,
                  height: 1,
                ),
              ),
            ],
          ),
          const Spacer(),
        ],
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────── 问候语

class _GreetingBar extends StatelessWidget {
  const _GreetingBar({required this.name, required this.avatar});

  final String name;
  final String avatar;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'YOUR DAILY PRACTICE',
                style: TextStyle(
                  color: _brandInk,
                  fontSize: 8.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.9,
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                '今天，也为自己进步。',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: _ink,
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.5,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        _GreetingAvatar(name: name, avatar: avatar),
      ],
    );
  }
}

class _GreetingAvatar extends StatelessWidget {
  const _GreetingAvatar({required this.name, required this.avatar});

  final String name;
  final String avatar;

  @override
  Widget build(BuildContext context) {
    final initial = name.isEmpty ? 'L' : name.substring(0, 1).toUpperCase();

    return Container(
      width: 38,
      height: 38,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: _mint,
        border: Border.all(color: _brand.withAlpha(41)),
      ),
      child: avatar.isEmpty
          ? Center(
              child: Text(
                initial,
                style: const TextStyle(
                  color: _brandInk,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  height: 1,
                ),
              ),
            )
          : Image.network(
              avatar,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) =>
                  Icon(Icons.person_rounded, size: 20, color: _brandInk),
            ),
    );
  }
}

// ────────────────────────────────────────────────────────────────── 周历

class _WeekStrip extends StatelessWidget {
  const _WeekStrip({
    required this.days,
    required this.selected,
    required this.onSelected,
  });

  final List<_WeekDay> days;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (var i = 0; i < days.length; i++)
          Expanded(
            child: _WeekCell(
              day: days[i],
              selected: i == selected,
              onTap: () => onSelected(i),
            ),
          ),
      ],
    );
  }
}

class _WeekCell extends StatelessWidget {
  const _WeekCell({
    required this.day,
    required this.selected,
    required this.onTap,
  });

  final _WeekDay day;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // 选中的一天用白点，其余有排期的日子用品牌色小标。
    final dotColor = selected
        ? Colors.white
        : day.planned
        ? _brand
        : Colors.transparent;

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
        // 设计稿固定 70，系统字号放大时随之长高，避免数字被裁掉。
        constraints: const BoxConstraints(minHeight: 70),
        padding: const EdgeInsets.symmetric(vertical: 8),
        margin: const EdgeInsets.symmetric(horizontal: 2),
        decoration: BoxDecoration(
          gradient: selected ? _ctaGradient : null,
          borderRadius: BorderRadius.circular(20),
          boxShadow: selected
              ? const [
                  BoxShadow(
                    color: Color(0xE600C48C),
                    blurRadius: 26,
                    offset: Offset(0, 14),
                    spreadRadius: -14,
                  ),
                ]
              : null,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              day.label,
              style: TextStyle(
                color: selected ? const Color(0xD9FFFFFF) : _hint,
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                height: 1,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '${day.date.day}',
              style: TextStyle(
                color: selected ? Colors.white : _ink,
                fontSize: 16,
                fontWeight: FontWeight.w700,
                height: 1,
              ),
            ),
            const SizedBox(height: 6),
            Container(
              width: 4,
              height: 4,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: dotColor,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WeekDay {
  const _WeekDay({
    required this.label,
    required this.date,
    required this.isToday,
    required this.planned,
  });

  final String label;
  final DateTime date;
  final bool isToday;
  final bool planned;
}

// ────────────────────────────────────────────────────────────── 教练建议

class _CoachTip extends StatelessWidget {
  const _CoachTip({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        boxShadow: const [
          BoxShadow(
            color: Color(0x4D0E1726),
            blurRadius: 20,
            offset: Offset(0, 8),
            spreadRadius: -16,
          ),
        ],
      ),
      child: Material(
        color: Colors.white,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: _line),
        ),
        child: InkWell(
          onTap: onTap,
          child: const Padding(
            padding: EdgeInsets.all(14),
            child: Row(
              children: [
                _TipSymbol(),
                SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '今天的状态怎么样？',
                        style: TextStyle(
                          color: _ink,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      SizedBox(height: 5),
                      Text(
                        '先跟我聊聊，再定今天练多狠',
                        style: TextStyle(color: _hint, fontSize: 11),
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, size: 18, color: _hint),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TipSymbol extends StatelessWidget {
  const _TipSymbol();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 35,
      height: 35,
      decoration: BoxDecoration(
        color: _mint,
        borderRadius: BorderRadius.circular(12),
      ),
      child: const Icon(Icons.auto_awesome, size: 19, color: _brandInk),
    );
  }
}

// ────────────────────────────────────────────────────────────── 当日动作

class _SectionHead extends StatelessWidget {
  const _SectionHead({required this.title, required this.onMore});

  final String title;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 22, bottom: 8),
      child: Row(
        children: [
          Text(
            title,
            style: const TextStyle(
              color: _ink,
              fontSize: 15,
              fontWeight: FontWeight.w800,
            ),
          ),
          const Spacer(),
          InkWell(
            onTap: onMore,
            borderRadius: BorderRadius.circular(8),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '查看计划',
                    style: TextStyle(
                      color: _brandInk,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  SizedBox(width: 4),
                  Icon(Icons.chevron_right, size: 14, color: _brandInk),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 计划详情没拿到时的兜底行：只显示计划名和时长。
class _ScheduleTile extends StatelessWidget {
  const _ScheduleTile({
    required this.schedule,
    required this.tint,
    required this.onTap,
  });

  final UserPlanSchedule schedule;

  /// 缩略图配色下标，让相邻两条颜色交错。
  final int tint;
  final VoidCallback onTap;

  static const _statusBadges = {
    'done': ('已完成', Color(0xFF16A34A)),
    'skipped': ('已跳过', _hint),
  };

  @override
  Widget build(BuildContext context) {
    final name = schedule.planName?.trim() ?? '';
    final title = name.isEmpty ? '训练计划' : name;
    final minutes = schedule.estMinutes ?? 0;
    final meta = minutes > 0 ? '约 $minutes 分钟 · 计划' : '训练计划';
    final badge = _statusBadges[schedule.status];
    final warm = tint.isOdd;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: _line)),
          ),
          child: Row(
            children: [
              Container(
                width: 62,
                height: 64,
                decoration: BoxDecoration(
                  color: warm ? _sky : _mint,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  Icons.fitness_center,
                  size: 26,
                  color: warm ? _blue : _brandInk,
                ),
              ),
              const SizedBox(width: 12),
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
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      meta,
                      style: const TextStyle(color: _hint, fontSize: 11.5),
                    ),
                    if (badge != null) ...[
                      const SizedBox(height: 6),
                      _Badge(text: badge.$1, color: badge.$2),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _TimeChip(schedule: schedule),
              const Icon(Icons.chevron_right, size: 16, color: _hint),
            ],
          ),
        ),
      ),
    );
  }
}

/// 计划里的一个动作：名称 + 组数/次数（或秒数），AI 计数动作带标签。
class _ActionTile extends StatelessWidget {
  const _ActionTile({
    required this.item,
    required this.tint,
    required this.onTap,
  });

  final PlanTemplateItem item;

  /// 缩略图配色下标，让相邻两条颜色交错。
  final int tint;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final warm = tint.isOdd;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: _line)),
          ),
          child: Row(
            children: [
              Container(
                width: 62,
                height: 64,
                decoration: BoxDecoration(
                  color: warm ? _sky : _mint,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  Icons.fitness_center,
                  size: 26,
                  color: warm ? _blue : _brandInk,
                ),
              ),
              const SizedBox(width: 12),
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
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      item.targetLabel,
                      style: const TextStyle(color: _hint, fontSize: 11.5),
                    ),
                    if (item.isAiCoaching) ...[
                      const SizedBox(height: 6),
                      const _Badge(text: 'AI 指导', color: _brandInk),
                    ],
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, size: 16, color: _hint),
            ],
          ),
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
      decoration: BoxDecoration(
        color: color.withAlpha(24),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w700,
          height: 1,
        ),
      ),
    );
  }
}

/// 排期开始时间：有具体时间展示 HH:mm，没有设置时展示「未定」。
class _TimeChip extends StatelessWidget {
  const _TimeChip({required this.schedule});

  final UserPlanSchedule schedule;

  @override
  Widget build(BuildContext context) {
    final active = schedule.hasScheduledTime;
    final color = active ? _brandInk : _hint;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
      decoration: BoxDecoration(
        color: active ? _mint : const Color(0xFFF1F4F9),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.schedule, size: 12, color: color),
          const SizedBox(width: 3),
          Text(
            active ? schedule.scheduledTimeLabel : '未定',
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w700,
              height: 1,
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptySchedule extends StatelessWidget {
  const _EmptySchedule({required this.isToday});

  final bool isToday;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 26),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _line),
      ),
      child: Column(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: const BoxDecoration(
              color: _mint,
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.event_available_outlined,
              size: 20,
              color: _brandInk,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            isToday ? '今日暂无安排' : '当日暂无安排',
            style: const TextStyle(
              color: _ink,
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            '有训练安排时会显示在这里',
            style: TextStyle(color: _hint, fontSize: 11.5),
          ),
        ],
      ),
    );
  }
}

class _ScheduleLoading extends StatelessWidget {
  const _ScheduleLoading();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 32),
      child: Center(
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2.5),
        ),
      ),
    );
  }
}

class _ScheduleError extends StatelessWidget {
  const _ScheduleError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _line),
      ),
      child: Row(
        children: [
          const Icon(Icons.cloud_off_rounded, size: 20, color: _hint),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: _hint, fontSize: 12, height: 1.4),
            ),
          ),
          TextButton(onPressed: onRetry, child: const Text('重试')),
        ],
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────── 色板

const _bg = Color(0xFFF4F7FB);
const _ink = Color(0xFF0E1726);
const _hint = Color(0xFF97A5BB);
const _line = Color(0xFFE6EBF3);
const _brand = Color(0xFF00C48C);
const _brandInk = Color(0xFF00A87A);
const _blue = Color(0xFF2E7CF6);
const _mint = Color(0xFFE8F9F3);
const _sky = Color(0xFFEAF2FE);

/// 品牌青绿 → 品牌蓝，用于周历选中态、主按钮。
const _ctaGradient = LinearGradient(
  colors: [_brand, _blue],
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
);

/// 深色 Hero：偏垂直的 158°，与设计稿一致。
const _heroGradient = LinearGradient(
  colors: [Color(0xFF0B1424), Color(0xFF132238), Color(0xFF16304A)],
  stops: [0, 0.58, 1],
  begin: Alignment(-0.2, -1),
  end: Alignment(0.2, 1),
);

/// 首页底部固定的「开始 AI 指导」按钮：连续做完今天所有 AI 动作。
class _StartAiBar extends StatelessWidget {
  const _StartAiBar({required this.busy, required this.onTap});

  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 8, 22, 12),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey('start-ai-guidance'),
          borderRadius: BorderRadius.circular(24),
          onTap: busy ? null : onTap,
          child: Ink(
            height: 62,
            padding: const EdgeInsets.symmetric(horizontal: 22),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              gradient: const LinearGradient(
                colors: [Color(0xFFBFE84A), Color(0xFFD4F56D)],
              ),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFFBFE84A).withValues(alpha: 0.35),
                  blurRadius: 18,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.auto_awesome,
                  size: 18,
                  color: Color(0xFF14301F),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    busy ? '正在准备…' : '开始 AI 指导',
                    style: const TextStyle(
                      color: Color(0xFF14301F),
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                if (busy)
                  const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.4,
                      color: Color(0xFF14301F),
                    ),
                  )
                else
                  const Icon(Icons.arrow_forward, color: Color(0xFF14301F)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
