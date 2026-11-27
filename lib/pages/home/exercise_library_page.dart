import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api/business/exercise_api.dart';
import '../../api/business/schedule_api.dart';
import '../../api/system/dict/dict_service.dart';
import '../../app/app_tabs.dart';
import '../../app/home_refresh.dart';
import '../../app/modal.dart';
import '../../models/dict_item.dart';
import '../../models/exercise.dart';
import '../../utils/media_url.dart';
import '../../utils/ui.dart';
import 'add_today_action_sheet.dart';
import 'exercise_detail_page.dart';

/// 动作库：底部导航第二个 Tab。
///
/// 视觉稿：`design/LINA-商用布局-品牌焕新.html#library`。
/// 结构：深色 Hero 标题区 → 搜索框 → 器械筛选 → 左侧部位分类 + 右侧动作列表。
/// 底部导航由 [MainShell] 提供，这里不再重复。
///
/// 数据来源：
/// - 动作列表：`GET /app/business/exercise/library`，分页拉全后本地筛选；
/// - 左侧肌群分类：字典 `muscle_group_classification`；
/// - 顶部器械筛选：字典 `exercise_equipment`。
///
/// 分类 / 器械 / 搜索都在本地完成，不再带着筛选条件重新请求后端。
class ExerciseLibraryPage extends StatefulWidget {
  const ExerciseLibraryPage({
    super.key,
    this.api,
    this.dictLoader,
    this.scheduleApi,
  });

  /// 动作库接口，默认走 [ExerciseApi.instance]；预览/测试时可以注入假实现。
  final ExerciseApi? api;

  /// 字典加载器，默认走 [DictService.instance]；预览/测试时可以注入假实现。
  final DictLoader? dictLoader;

  /// 排期接口，用于判断今天是否已满 5 个排期；测试时可注入。
  final ScheduleApi? scheduleApi;

  @override
  State<ExerciseLibraryPage> createState() => _ExerciseLibraryPageState();
}

class _ExerciseLibraryPageState extends State<ExerciseLibraryPage> {
  /// 设计稿左右留白 19，Hero 与列表共用。
  static const _gutter = 19.0;

  static const _muscleDictType = 'muscle_group_classification';
  static const _equipmentDictType = 'exercise_equipment';
  static const _difficultyDictType = 'exercise_difficulty';
  static const _allEquipmentLabel = '全部器械';

  final TextEditingController _searchController = TextEditingController();

  ExerciseApi get _api => widget.api ?? ExerciseApi.instance;

  DictLoader get _dictLoader => widget.dictLoader ?? DictService.instance.load;

  ScheduleApi get _scheduleApi => widget.scheduleApi ?? ScheduleApi.instance;

  List<Exercise> _exercises = const [];
  List<DictItem> _muscleOptions = const [];
  List<DictItem> _equipmentOptions = const [];
  List<DictItem> _difficultyOptions = const [];
  int _todayScheduleCount = 0;

  /// 首次进入、下拉刷新、失败重试都走 [_loadLibrary]，[_requesting] 防重复请求。
  bool _requesting = false;
  bool _loading = true;
  String? _error;

  String? _selectedMuscle;
  String _selectedEquipment = '';
  String _query = '';

  bool get _searching => _query.isNotEmpty;

  @override
  void initState() {
    super.initState();
    HomeRefresh.tick.addListener(_onHomeRefresh);
    _loadLibrary();
    _loadTodayScheduleCount();
  }

  @override
  void dispose() {
    HomeRefresh.tick.removeListener(_onHomeRefresh);
    _searchController.dispose();
    super.dispose();
  }

  void _onHomeRefresh() {
    if (mounted) {
      _loadTodayScheduleCount();
    }
  }

  // ======================= UI =======================
  @override
  Widget build(BuildContext context) {
    final rows = _visibleRows;
    final title = _searching
        ? '搜索结果'
        : (_selectedMuscleOption?.label ?? '全部动作');

    return Scaffold(
      backgroundColor: _bg,
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
        ),
        child: Column(
          children: [
            const _LibraryHero(),
            Expanded(
              child: _buildContent(rows: rows, title: title),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent({
    required List<_ExerciseRow> rows,
    required String title,
  }) {
    if (_loading && _exercises.isEmpty) {
      return const _LibraryLoading();
    }
    if (_error != null && _exercises.isEmpty) {
      return _LibraryError(message: _error!, onRetry: () => _loadLibrary());
    }

    final filters = <DictItem>[
      const DictItem(label: _allEquipmentLabel, value: ''),
      ..._equipmentOptions,
    ];

    return RefreshIndicator(
      color: _brandInk,
      backgroundColor: Colors.white,
      onRefresh: () => _loadLibrary(refresh: true),
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.only(bottom: 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(_gutter, 16, _gutter, 0),
              child: _SearchBox(
                controller: _searchController,
                onChanged: (value) => setState(() => _query = value.trim()),
              ),
            ),
            _buildFilters(filters),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: _gutter),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_muscleOptions.isNotEmpty) ...[
                    _CategoryRail(
                      options: _muscleOptions,
                      selected: _searching ? null : _selectedMuscle,
                      onSelected: _selectCategory,
                    ),
                    const SizedBox(width: 16),
                  ],
                  Expanded(
                    child: _MovementList(
                      title: title,
                      searching: _searching,
                      libraryEmpty: _exercises.isEmpty,
                      rows: rows,
                      onOpen: _openExercise,
                      onAdd: _addTodayAction,
                      canAdd: _todayScheduleCount < 5,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilters(List<DictItem> filters) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(_gutter, 12, 0, 16),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.only(right: _gutter),
        child: Row(
          children: [
            for (var i = 0; i < filters.length; i++) ...[
              if (i > 0) const SizedBox(width: 7),
              _EquipmentChip(
                label: filters[i].label,
                selected: _selectedEquipment == filters[i].value,
                onTap: () =>
                    setState(() => _selectedEquipment = filters[i].value),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 点分类时退出搜索，回到按部位浏览。
  void _selectCategory(String category) {
    _searchController.clear();
    setState(() {
      _selectedMuscle = category;
      _query = '';
    });
  }

  void _openExercise(Exercise exercise) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ExerciseDetailPage(exercise: exercise),
      ),
    );
  }

  Future<void> _loadTodayScheduleCount() async {
    try {
      final count = await _scheduleApi.countOn(DateTime.now());
      if (mounted) {
        setState(() => _todayScheduleCount = count);
      }
    } catch (error, stackTrace) {
      logUiError('读取今日排期数量失败', error, stackTrace);
    }
  }

  Future<void> _addTodayAction(Exercise exercise) async {
    if (_todayScheduleCount >= 5) {
      await Modal.of(context).alert('今天最多 5 个排期，可以先完成或删除已有排期。', title: '无法加入');
      return;
    }
    final added = await showAddTodayActionSheet(
      context,
      exercise: exercise,
      api: _scheduleApi,
    );
    if (!added || !mounted) {
      return;
    }
    setState(() => _todayScheduleCount++);
    HomeRefresh.trigger();
    AppTabs.index.value = AppTabs.home;
  }

  // ======================= 本地筛选 =======================
  DictItem? get _selectedMuscleOption {
    final value = _selectedMuscle;
    if (value == null) return null;
    for (final item in _muscleOptions) {
      if (item.value == value) return item;
    }
    return null;
  }

  /// 搜索时跨分类查全库；器械筛选始终生效。
  List<Exercise> get _visibleExercises {
    final muscle = _searching ? null : _selectedMuscleOption;
    return [
      for (final exercise in _exercises)
        if (_matchesQuery(exercise, _query) &&
            _matchesEquipment(exercise, _selectedEquipment) &&
            (muscle == null || _matchesMuscle(exercise, muscle)))
          exercise,
    ];
  }

  List<_ExerciseRow> get _visibleRows => [
    for (final exercise in _visibleExercises)
      _ExerciseRow(exercise: exercise, meta: _buildMeta(exercise)),
  ];

  /// 字典是主数据源；如果动作里出现了字典没覆盖的分类，追加到后面兜底展示。
  List<DictItem> _mergeMuscleOptions(
    List<DictItem> dictItems,
    List<Exercise> exercises,
  ) {
    final options = <DictItem>[...dictItems];
    final known = <String>{
      for (final item in options) item.value,
      for (final item in options) item.label,
    };

    for (final exercise in exercises) {
      final value = exercise.primaryMuscle?.trim() ?? '';
      final label = exercise.primaryMuscleName?.trim() ?? '';
      if (value.isEmpty && label.isEmpty) {
        if (!known.contains('其他')) {
          options.add(const DictItem(label: '其他', value: '其他'));
          known.add('其他');
        }
        continue;
      }
      final key = value.isEmpty ? label : value;
      if (known.contains(key) || (label.isNotEmpty && known.contains(label))) {
        continue;
      }
      options.add(DictItem(label: label.isEmpty ? key : label, value: key));
      known
        ..add(key)
        ..add(label.isEmpty ? key : label);
    }

    return options;
  }

  /// 器械字典同理；动作里出现字典外的器械时补一个同名筛选项。
  List<DictItem> _mergeEquipmentOptions(
    List<DictItem> dictItems,
    List<Exercise> exercises,
  ) {
    final options = <DictItem>[...dictItems];
    final known = <String>{
      for (final item in options) item.value,
      for (final item in options) item.label,
    };

    for (final exercise in exercises) {
      final raw = exercise.equipment?.trim() ?? '';
      if (raw.isEmpty || known.contains(raw)) {
        continue;
      }
      options.add(DictItem(label: raw, value: raw));
      known.add(raw);
    }

    return options;
  }

  /// 默认选中第一个有动作的分类；刷新时优先保留用户当前选择。
  String? _pickMuscle(List<DictItem> options, List<Exercise> exercises) {
    final current = _selectedMuscle;
    if (current != null && options.any((item) => item.value == current)) {
      return current;
    }
    for (final option in options) {
      if (exercises.any((exercise) => _matchesMuscle(exercise, option))) {
        return option.value;
      }
    }
    return options.isEmpty ? null : options.first.value;
  }

  bool _matchesMuscle(Exercise exercise, DictItem option) {
    final primary = exercise.primaryMuscle?.trim() ?? '';
    final name = exercise.primaryMuscleName?.trim() ?? '';
    final value = option.value.trim();
    final label = option.label.trim();
    if ((value == '其他' || label == '其他') && primary.isEmpty && name.isEmpty) {
      return true;
    }
    return primary == value ||
        primary == label ||
        name == value ||
        name == label;
  }

  bool _matchesEquipment(Exercise exercise, String selectedValue) {
    if (selectedValue.isEmpty) return true;
    DictItem? selected;
    for (final item in _equipmentOptions) {
      if (item.value == selectedValue) {
        selected = item;
        break;
      }
    }
    if (selected == null) return true;
    final raw = exercise.equipment?.trim() ?? '';
    return raw == selected.value.trim() || raw == selected.label.trim();
  }

  bool _matchesQuery(Exercise exercise, String rawQuery) {
    final query = rawQuery.trim().toLowerCase();
    if (query.isEmpty) return true;
    bool hit(String? value) => (value ?? '').toLowerCase().contains(query);
    return hit(exercise.name) ||
        hit(exercise.nameEn) ||
        hit(exercise.primaryMuscle) ||
        hit(exercise.primaryMuscleName) ||
        hit(exercise.muscleTags) ||
        hit(exercise.equipment) ||
        hit(_equipmentLabel(exercise.equipment)) ||
        hit(_difficultyLabel(exercise.difficulty));
  }

  /// 器械按字典展示：动作里存的可能是 dict_value，也可能是中文名。
  String _equipmentLabel(String? raw) {
    final value = raw?.trim() ?? '';
    if (value.isEmpty) return '';
    for (final item in _equipmentOptions) {
      if (item.value == value || item.label == value) {
        return item.label;
      }
    }
    return value;
  }

  String _difficultyLabel(String? raw) {
    final value = raw?.trim() ?? '';
    if (value.isEmpty) return '';
    for (final item in _difficultyOptions) {
      if (item.value == value || item.label == value) {
        return item.label;
      }
    }
    return value;
  }

  String _buildMeta(Exercise exercise) {
    final equipment = _equipmentLabel(exercise.equipment);
    final difficulty = _difficultyLabel(exercise.difficulty);
    return [
      if (equipment.isNotEmpty) equipment,
      if (difficulty.isNotEmpty) difficulty,
    ].join(' · ');
  }

  // ======================= 请求 =======================
  /// 并发拉取两个字典和动作列表；字典失败只影响对应筛选，不阻断列表。
  Future<void> _loadLibrary({bool refresh = false}) async {
    if (_requesting) return;
    _requesting = true;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final muscleFuture = _loadDict(_muscleDictType, refresh: refresh);
      final equipmentFuture = _loadDict(_equipmentDictType, refresh: refresh);
      final difficultyFuture = _loadDict(_difficultyDictType, refresh: refresh);
      final exercises = await _api.listAllLibrary();
      final muscles = await muscleFuture;
      final equipment = await equipmentFuture;
      final difficulties = await difficultyFuture;
      final muscleOptions = _mergeMuscleOptions(muscles, exercises);
      final equipmentOptions = _mergeEquipmentOptions(equipment, exercises);
      final nextMuscle = _pickMuscle(muscleOptions, exercises);
      final nextEquipment =
          _selectedEquipment.isEmpty ||
              equipmentOptions.any((item) => item.value == _selectedEquipment)
          ? _selectedEquipment
          : '';

      if (!mounted) return;
      setState(() {
        _exercises = exercises;
        _muscleOptions = muscleOptions;
        _equipmentOptions = equipmentOptions;
        _difficultyOptions = difficulties;
        _selectedMuscle = nextMuscle;
        _selectedEquipment = nextEquipment;
      });
    } catch (error, stackTrace) {
      logUiError('加载动作库失败', error, stackTrace);
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } finally {
      _requesting = false;
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<List<DictItem>> _loadDict(
    String dictType, {
    required bool refresh,
  }) async {
    final DictLoader loader = _dictLoader;
    try {
      return await loader(dictType, refresh: refresh);
    } catch (error, stackTrace) {
      logUiError('加载字典 $dictType 失败', error, stackTrace);
      return const <DictItem>[];
    }
  }
}

// ────────────────────────────────────────────────────────────── 深色 Hero

class _LibraryHero extends StatelessWidget {
  const _LibraryHero();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(
        _ExerciseLibraryPageState._gutter,
        MediaQuery.paddingOf(context).top + 18,
        _ExerciseLibraryPageState._gutter,
        22,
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
      child: const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'MOVEMENT LIBRARY',
            style: TextStyle(
              color: _brandSoft,
              fontSize: 9,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.9,
              height: 1.2,
            ),
          ),
          SizedBox(height: 10),
          Text(
            '找到适合你的动作',
            style: TextStyle(
              color: Colors.white,
              fontSize: 25,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.7,
              height: 1.2,
            ),
          ),
          SizedBox(height: 8),
          Text(
            '学会动作，让每一次训练更有把握。',
            style: TextStyle(
              color: Color(0x94FFFFFF),
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────── 搜索

class _SearchBox extends StatefulWidget {
  const _SearchBox({required this.controller, required this.onChanged});

  final TextEditingController controller;
  final ValueChanged<String> onChanged;

  @override
  State<_SearchBox> createState() => _SearchBoxState();
}

class _SearchBoxState extends State<_SearchBox> {
  final FocusNode _focusNode = FocusNode();

  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChanged);
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChanged);
    _focusNode.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (_focused != _focusNode.hasFocus) {
      setState(() => _focused = _focusNode.hasFocus);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      height: 46,
      padding: const EdgeInsets.symmetric(horizontal: 13),
      decoration: BoxDecoration(
        color: _focused ? Colors.white : _field,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _focused ? _brand : _line, width: 1.5),
        boxShadow: _focused
            ? const [
                BoxShadow(
                  color: Color(0x1F00C48C),
                  blurRadius: 0,
                  spreadRadius: 4,
                ),
              ]
            : null,
      ),
      child: Row(
        children: [
          Icon(
            Icons.search_rounded,
            size: 19,
            color: _focused ? _brandInk : _hint,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: widget.controller,
              focusNode: _focusNode,
              onChanged: widget.onChanged,
              onTapOutside: (_) => _focusNode.unfocus(),
              style: const TextStyle(
                color: _ink,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
              cursorColor: _brandInk,
              textInputAction: TextInputAction.search,
              decoration: const InputDecoration(
                isCollapsed: true,
                filled: false,
                contentPadding: EdgeInsets.zero,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                hintText: '搜索动作、器械或部位',
                hintStyle: TextStyle(
                  color: _hint,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────── 筛选

class _EquipmentChip extends StatelessWidget {
  const _EquipmentChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // 选中态直接切换，不做渐变插值：gradient ⇄ 纯色在 AnimatedContainer 里
    // 过渡会经过半透明帧，看起来像闪一下。
    return Container(
      decoration: BoxDecoration(
        gradient: selected ? _ctaGradient : null,
        color: selected ? null : _field,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: selected ? Colors.transparent : _line),
        boxShadow: selected
            ? const [
                BoxShadow(
                  color: Color(0xD900C48C),
                  blurRadius: 20,
                  offset: Offset(0, 10),
                  spreadRadius: -12,
                ),
              ]
            : null,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(999),
          // 选中态本身就是反馈，去掉水波纹和按压高亮，避免点击瞬间泛白。
          splashFactory: NoSplash.splashFactory,
          splashColor: Colors.transparent,
          highlightColor: Colors.transparent,
          hoverColor: Colors.transparent,
          focusColor: Colors.transparent,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Text(
              label,
              style: TextStyle(
                color: selected ? Colors.white : _body,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                height: 1.2,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 左侧分类

class _CategoryRail extends StatelessWidget {
  const _CategoryRail({
    required this.options,
    required this.selected,
    required this.onSelected,
  });

  final List<DictItem> options;
  final String? selected;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 64,
      padding: const EdgeInsets.only(right: 3),
      decoration: const BoxDecoration(
        border: Border(right: BorderSide(color: _line)),
      ),
      child: Column(
        children: [
          for (var i = 0; i < options.length; i++) ...[
            if (i > 0) const SizedBox(height: 9),
            _CategoryButton(
              label: options[i].label,
              selected: selected == options[i].value,
              onTap: () => onSelected(options[i].value),
            ),
          ],
        ],
      ),
    );
  }
}

class _CategoryButton extends StatelessWidget {
  const _CategoryButton({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 43,
      width: double.infinity,
      child: Container(
        decoration: BoxDecoration(
          color: selected ? _mint : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(12),
            // 和器械筛选一致：去掉水波纹，避免点击时背景闪白。
            splashFactory: NoSplash.splashFactory,
            splashColor: Colors.transparent,
            highlightColor: Colors.transparent,
            hoverColor: Colors.transparent,
            focusColor: Colors.transparent,
            child: Stack(
              children: [
                if (selected)
                  Positioned(
                    left: 0,
                    top: 13,
                    bottom: 13,
                    child: Container(
                      width: 3,
                      decoration: BoxDecoration(
                        gradient: _ctaGradient,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected ? _brandInk : _body,
                        fontSize: 11.5,
                        fontWeight: selected
                            ? FontWeight.w800
                            : FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 动作列表

class _ExerciseRow {
  const _ExerciseRow({required this.exercise, required this.meta});

  final Exercise exercise;
  final String meta;
}

class _MovementList extends StatelessWidget {
  const _MovementList({
    required this.title,
    required this.searching,
    required this.libraryEmpty,
    required this.rows,
    required this.onOpen,
    required this.onAdd,
    required this.canAdd,
  });

  final String title;
  final bool searching;
  final bool libraryEmpty;
  final List<_ExerciseRow> rows;
  final ValueChanged<Exercise> onOpen;
  final ValueChanged<Exercise> onAdd;
  final bool canAdd;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 4),
          child: Row(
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
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${rows.length} 个动作',
                style: const TextStyle(
                  color: _hint,
                  fontSize: 9.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        if (rows.isEmpty)
          _EmptyMovements(searching: searching, libraryEmpty: libraryEmpty)
        else ...[
          for (var i = 0; i < rows.length; i++)
            _MovementTile(
              row: rows[i],
              tint: i,
              onTap: () => onOpen(rows[i].exercise),
              onAdd: () => onAdd(rows[i].exercise),
              canAdd: canAdd,
            ),
          const _SubtleNote(),
        ],
      ],
    );
  }
}

class _MovementTile extends StatelessWidget {
  const _MovementTile({
    required this.row,
    required this.tint,
    required this.onTap,
    required this.onAdd,
    required this.canAdd,
  });

  final _ExerciseRow row;

  /// 缩略图配色下标，让相邻两条颜色交错。
  final int tint;
  final VoidCallback onTap;
  final VoidCallback onAdd;
  final bool canAdd;

  @override
  Widget build(BuildContext context) {
    final exercise = row.exercise;
    final thumb = _thumbStyles[tint % _thumbStyles.length];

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
              _ExerciseThumb(exercise: exercise, tint: thumb),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      exercise.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: _ink,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        height: 1.5,
                      ),
                    ),
                    if (row.meta.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        row.meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: _hint,
                          fontSize: 10.5,
                          height: 1.3,
                        ),
                      ),
                    ],
                    if (exercise.aiEnabled) ...[
                      const SizedBox(height: 6),
                      const _TrialBadge(),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 6),
              _AddTodayButton(enabled: canAdd, onTap: onAdd),
            ],
          ),
        ),
      ),
    );
  }
}

class _AddTodayButton extends StatelessWidget {
  const _AddTodayButton({required this.enabled, required this.onTap});

  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        width: 32,
        height: 32,
        decoration: BoxDecoration(
          color: enabled ? _mint : _line.withAlpha(130),
          shape: BoxShape.circle,
          border: Border.all(color: enabled ? _brand.withAlpha(80) : _line),
        ),
        child: Icon(
          Icons.add_rounded,
          size: 19,
          color: enabled ? _brandInk : _hint,
        ),
      ),
    );
  }
}

/// 列表缩略图：有 thumbUrl / imageUrl 就显示图片，没图或加载失败回退到品牌占位图。
class _ExerciseThumb extends StatelessWidget {
  const _ExerciseThumb({required this.exercise, required this.tint});

  final Exercise exercise;
  final (Color, Color) tint;

  @override
  Widget build(BuildContext context) {
    final thumb = exercise.thumbUrl?.trim() ?? '';
    final url = resolveMediaUrl(
      thumb.isNotEmpty ? exercise.thumbUrl : exercise.imageUrl,
    );
    final fallback = Center(
      child: Icon(Icons.fitness_center_rounded, size: 28, color: tint.$2),
    );

    return Container(
      width: 69,
      height: 80,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: tint.$1,
        borderRadius: BorderRadius.circular(14),
      ),
      child: url.isEmpty
          ? fallback
          : Image.network(
              url,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => fallback,
            ),
    );
  }
}

/// 「AI 指导试点」小标：与首页动作行的 AI 标签同一套视觉。
class _TrialBadge extends StatelessWidget {
  const _TrialBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
      decoration: BoxDecoration(
        color: _mint,
        borderRadius: BorderRadius.circular(6),
      ),
      child: const Text(
        'AI 指导试点',
        style: TextStyle(
          color: _brandInk,
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          height: 1,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}

class _EmptyMovements extends StatelessWidget {
  const _EmptyMovements({required this.searching, required this.libraryEmpty});

  final bool searching;
  final bool libraryEmpty;

  @override
  Widget build(BuildContext context) {
    final title = searching
        ? '没有找到相关动作'
        : (libraryEmpty ? '动作库还没有内容' : '这个分类还没有动作');
    final hint = searching
        ? '试试其他关键词或器械'
        : (libraryEmpty ? '等后台录入动作后再来看看' : '换个部位或器械看看');

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 32),
      child: Column(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: const BoxDecoration(
              color: _mint,
              shape: BoxShape.circle,
            ),
            child: Icon(
              searching
                  ? Icons.search_off_rounded
                  : (libraryEmpty
                        ? Icons.inventory_2_outlined
                        : Icons.inbox_outlined),
              size: 21,
              color: _brandInk,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: _ink,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            hint,
            textAlign: TextAlign.center,
            style: const TextStyle(color: _hint, fontSize: 10.5, height: 1.5),
          ),
        ],
      ),
    );
  }
}

class _SubtleNote extends StatelessWidget {
  const _SubtleNote();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.only(top: 20, bottom: 4),
      child: Center(
        child: Text(
          '动作演示与自动指导分别开放',
          textAlign: TextAlign.center,
          style: TextStyle(color: _hint, fontSize: 10, height: 1.8),
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 状态页

class _LibraryLoading extends StatelessWidget {
  const _LibraryLoading();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: SizedBox(
        width: 26,
        height: 26,
        child: CircularProgressIndicator(strokeWidth: 2.5),
      ),
    );
  }
}

class _LibraryError extends StatelessWidget {
  const _LibraryError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: const BoxDecoration(
                color: _mint,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.cloud_off_rounded,
                size: 24,
                color: _brandInk,
              ),
            ),
            const SizedBox(height: 14),
            const Text(
              '动作库加载失败',
              style: TextStyle(
                color: _ink,
                fontSize: 14,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(color: _hint, fontSize: 11.5, height: 1.5),
            ),
            const SizedBox(height: 14),
            OutlinedButton(
              onPressed: onRetry,
              style: OutlinedButton.styleFrom(
                foregroundColor: _brandInk,
                side: BorderSide(color: _brand.withAlpha(80)),
              ),
              child: const Text('重新加载'),
            ),
          ],
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────────── 色板

const _bg = Color(0xFFF4F7FB);
const _ink = Color(0xFF0E1726);
const _body = Color(0xFF5A6B85);
const _hint = Color(0xFF97A5BB);
const _line = Color(0xFFE6EBF3);
const _field = Color(0xFFF6F8FC);
const _brand = Color(0xFF00C48C);
const _brandInk = Color(0xFF00A87A);
const _brandSoft = Color(0xFF7BE7C7);
const _blue = Color(0xFF2E7CF6);
const _mint = Color(0xFFE8F9F3);
const _sky = Color(0xFFEAF2FE);

/// 缩略图配色：品牌薄荷、天蓝、暖沙三色循环。
const List<(Color, Color)> _thumbStyles = [
  (_mint, _brandInk),
  (_sky, _blue),
  (Color(0xFFFFF3EA), Color(0xFFE08A4B)),
];

/// 品牌青绿 → 品牌蓝，用于筛选选中态、分类指示条。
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
