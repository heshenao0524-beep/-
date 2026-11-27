import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api/business/questionnaire_api.dart';
import '../../api/system/dict/dict_service.dart';
import '../../api/system/user_api.dart';
import '../../app/app_session.dart';
import '../../app/modal.dart';
import '../../models/dict_item.dart';
import '../../models/generated_plan.dart';
import '../../models/plan_template.dart';
import '../../utils/ui.dart';
import '../auth/auth_page.dart';
import '../shell/main_shell.dart';

typedef PlanGenerator =
    Future<GeneratedPlan> Function(Map<String, Object?> questionnaire);

/// 注册后的 AI 定制问卷：基础资料 → 训练目标 → 健康筛查 → 训练时间 → AI 方案。
///
/// 选项统一读取后台字典：training_goal / muscle_group_classification /
/// current_body_type / target_body_type / course_level / exercise_frequency /
/// current_state / health_status / injury_history。
/// 基础资料继续采集昵称/性别/出生年月/身高/当前体重；id、user_id、审计字段由后台维护。
/// 基础资料点击下一步写回 sys_user；训练目标、健康、训练时间填完后调用
/// `/app/question` 生成方案，本页按后台返回的 planTemplate / schedule / meta 展示。
class OnboardingPage extends StatefulWidget {
  const OnboardingPage({
    super.key,
    this.phone = '',
    this.initialNickname = '',
    this.initialHeightText = '',
    this.initialWeightText = '',
    this.initialGoal,
    this.initialExperience,
    this.dictLoader,
    this.planGenerator,
  });

  final String phone;
  final String initialNickname;
  final String initialHeightText;
  final String initialWeightText;
  final String? initialGoal;
  final String? initialExperience;

  /// 测试或预览时可注入假字典；为空时走 [DictService.instance]。
  final DictLoader? dictLoader;

  /// 测试或预览时可注入假方案生成；为空时走 /app/question。
  final PlanGenerator? planGenerator;

  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  static const _gutter = 22.0;
  static const _titles = ['基础资料', '你的训练目标', '健康情况', '训练时间', '你的专属方案'];
  static const _dictTypes = [
    'training_goal',
    'muscle_group_classification',
    'current_body_type',
    'target_body_type',
    'course_level',
    'exercise_frequency',
    'current_state',
    'health_status',
    'injury_history',
  ];
  static const _weekdayLabels = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
  static const _durationOptions = [15, 30, 45, 60];

  final _pageController = PageController();
  final _nicknameController = TextEditingController();
  final _heightController = TextEditingController();
  final _weightController = TextEditingController();
  final _targetWeightController = TextEditingController();

  final Map<String, List<DictItem>> _dicts = {};
  bool _dictLoading = true;
  bool _dictFailed = false;

  int _step = 0;
  String? _sex;
  DateTime? _birthMonth;

  String? _goalCode;
  final Set<String> _focusCodes = {};
  String? _bodyTypeCode;
  String? _targetBodyTypeCode;
  String? _courseLevelCode;
  String? _activityCode;

  final Set<String> _statusCodes = {};
  String? _conditionCode;
  final Set<String> _injuryCodes = {'none'};

  final Set<int> _weeklyDays = {};
  int _durationMinutes = 30;
  TimeOfDay _preferredTime = const TimeOfDay(hour: 19, minute: 30);

  bool _generating = false;
  GeneratedPlan? _plan;
  bool _savingBasic = false;
  bool _savingPlan = false;

  @override
  void initState() {
    super.initState();
    _nicknameController.text = widget.initialNickname;
    _heightController.text = widget.initialHeightText;
    _weightController.text = widget.initialWeightText;
    _goalCode = _canonicalGoal(widget.initialGoal);
    _courseLevelCode = _canonicalCourse(widget.initialExperience);
    _activityCode = _canonicalActivity(widget.initialExperience);
    _loadDicts();
  }

  @override
  void dispose() {
    _pageController.dispose();
    _nicknameController.dispose();
    _heightController.dispose();
    _weightController.dispose();
    _targetWeightController.dispose();
    super.dispose();
  }

  // ────────────────────────────────────────────────────────── 字典

  List<DictItem> _items(String type) => _dicts[type] ?? const <DictItem>[];

  String _label(String type, String? value) {
    if (value == null) {
      return '';
    }
    for (final item in _items(type)) {
      if (item.value == value) {
        return item.label;
      }
    }
    return value;
  }

  Future<void> _loadDicts() async {
    setState(() {
      _dictLoading = true;
      _dictFailed = false;
    });
    try {
      final loader = widget.dictLoader ?? DictService.instance.load;
      final results = await Future.wait([
        for (final type in _dictTypes) loader(type),
      ]);
      if (!mounted) {
        return;
      }
      setState(() {
        for (var i = 0; i < _dictTypes.length; i++) {
          _dicts[_dictTypes[i]] = results[i];
        }
        _dictLoading = false;
        _dictFailed = results.any((items) => items.isEmpty);
        _normalizeSelections();
      });
    } catch (error, stackTrace) {
      logUiError('加载问卷字典失败', error, stackTrace);
      if (!mounted) {
        return;
      }
      setState(() {
        _dictLoading = false;
        _dictFailed = true;
      });
    }
  }

  void _normalizeSelections() {
    bool exists(String type, String? value) {
      return value == null || _items(type).any((item) => item.value == value);
    }

    if (!exists('training_goal', _goalCode)) {
      _goalCode = null;
    }
    if (!exists('current_body_type', _bodyTypeCode)) {
      _bodyTypeCode = null;
    }
    if (!exists('target_body_type', _targetBodyTypeCode)) {
      _targetBodyTypeCode = null;
    }
    if (!exists('course_level', _courseLevelCode)) {
      _courseLevelCode = null;
    }
    if (!exists('exercise_frequency', _activityCode)) {
      _activityCode = null;
    }
    if (!exists('health_status', _conditionCode)) {
      _conditionCode = null;
    }
    _focusCodes.removeWhere(
      (value) => !exists('muscle_group_classification', value),
    );
    _statusCodes.removeWhere((value) => !exists('current_state', value));
    _injuryCodes.removeWhere((value) => !exists('injury_history', value));
    if (_injuryCodes.isEmpty &&
        _items('injury_history').any((item) => item.value == 'none')) {
      _injuryCodes.add('none');
    }
  }

  // ────────────────────────────────────────────────────────── 数据映射

  static String? _canonicalGoal(String? raw) {
    if (raw == null || raw.isEmpty) {
      return null;
    }
    if (raw.contains('减脂') || raw.contains('燃脂')) {
      return 'fat_loss';
    }
    if (raw.contains('增肌') || raw.contains('力量')) {
      return 'muscle_gain';
    }
    if (raw.contains('核心')) {
      return 'core_strengthen';
    }
    if (raw.contains('形态') || raw.contains('塑形')) {
      return 'shape_improve';
    }
    if (raw.contains('健康') || raw.contains('保持')) {
      return 'health_maintain';
    }
    return null;
  }

  static String? _canonicalCourse(String? raw) {
    if (raw == null || raw.isEmpty) {
      return null;
    }
    if (raw.contains('新手') || raw.contains('零基础')) {
      return 'beginner';
    }
    if (raw.contains('规律') ||
        raw.contains('进阶') ||
        raw.contains('高级') ||
        raw.contains('一年以上')) {
      return 'intermediate_advanced';
    }
    return 'entry';
  }

  static String? _canonicalActivity(String? raw) {
    if (raw == null || raw.isEmpty) {
      return null;
    }
    if (raw.contains('新手') ||
        raw.contains('零基础') ||
        raw.contains('不运动') ||
        raw.contains('少')) {
      return 'rarely';
    }
    if (raw.contains('规律') || raw.contains('坚持') || raw.contains('一年以上')) {
      return 'regularly';
    }
    return 'moderate';
  }

  bool get _hasHealthRisk => _injuryCodes.any((code) => code != 'none');

  int get _age {
    final birth = _birthMonth;
    if (birth == null) {
      return 0;
    }
    final now = DateTime.now();
    var age = now.year - birth.year;
    if (now.month < birth.month) {
      age -= 1;
    }
    return age;
  }

  String get _timeLabel {
    final hour = _preferredTime.hour.toString().padLeft(2, '0');
    final minute = _preferredTime.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }

  String get _goalShort {
    switch (_goalCode) {
      case 'fat_loss':
        return '减脂';
      case 'muscle_gain':
        return '增肌';
      case 'core_strengthen':
        return '核心';
      case 'shape_improve':
        return '塑形';
      case 'health_maintain':
        return '健康';
      default:
        return _label('training_goal', _goalCode);
    }
  }

  String get _levelLabel {
    switch (_courseLevelCode) {
      case 'entry':
        return '入门';
      case 'intermediate_advanced':
        return '进阶';
      default:
        return '新手';
    }
  }

  String get _difficulty {
    return _courseLevelCode == 'intermediate_advanced' ? '进阶' : '初级';
  }

  String get _planTitle => '4 周$_levelLabel$_goalShort启动计划';

  String get _planNote {
    if (_hasHealthRisk) {
      return '已根据你的伤病情况调整动作选择，训练中如感到疼痛或不适，请立即停止并咨询专业人员。';
    }
    return '从低到中等强度开始，根据疲劳、动作质量和完成度每周自动调整。';
  }

  // ────────────────────────────────────────────────────────── 交互

  void _goToStep(int step) {
    if (step < 0 || step > 4) {
      return;
    }
    setState(() => _step = step);
    _pageController.animateToPage(
      step,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  void _handleBack() {
    if (_step > 0) {
      _goToStep(_step - 1);
    } else {
      Navigator.of(context).pop();
    }
  }

  Future<void> _handleNext() async {
    switch (_step) {
      case 0:
        if (_validateBasic()) {
          await _submitBasicInfo();
        }
      case 1:
        if (_validateGoal()) {
          _goToStep(2);
        }
      case 2:
        _goToStep(3);
      case 3:
        if (_validateConditions()) {
          _generatePlan();
        }
      case 4:
        if (_plan != null) {
          _confirmPlan();
        } else {
          _generatePlan();
        }
    }
  }

  /// 基础资料「下一步」：写回 sys_user 后再进入训练目标页。
  Future<void> _submitBasicInfo() async {
    final session = AppSessionScope.of(context);
    if (!session.isLoggedIn) {
      await Modal.of(context).alertError('登录状态失效，请重新登录后再填写资料', title: '无法保存');
      return;
    }
    final birth = _birthMonth!;
    final birthday =
        '${birth.year}-${birth.month.toString().padLeft(2, '0')}-01';
    final sex = switch (_sex) {
      '男' => '0',
      '女' => '1',
      _ => '2',
    };

    setState(() => _savingBasic = true);
    try {
      await UserApi.instance.updateBasicProfile(
        nickName: _nicknameController.text.trim(),
        sex: sex,
        birthday: birthday,
        heightCm: double.parse(_heightController.text.trim()),
        weightKg: double.parse(_weightController.text.trim()),
      );
      try {
        await session.refreshInfo();
      } catch (error, stackTrace) {
        logUiError('刷新用户资料失败', error, stackTrace);
      }
      if (!mounted) {
        return;
      }
      _goToStep(1);
    } catch (error, stackTrace) {
      logUiError('保存基础资料失败', error, stackTrace);
      if (mounted) {
        await Modal.of(context).alertError(error.toString(), title: '保存基础资料失败');
      }
    } finally {
      if (mounted) {
        setState(() => _savingBasic = false);
      }
    }
  }

  bool _validateBasic() {
    if (_nicknameController.text.trim().isEmpty) {
      Modal.of(context).msgWarning('请填写昵称');
      return false;
    }
    if (_sex == null) {
      Modal.of(context).msgWarning('请选择生理性别');
      return false;
    }
    if (_birthMonth == null) {
      Modal.of(context).msgWarning('请选择出生年月');
      return false;
    }
    final height = double.tryParse(_heightController.text.trim());
    if (height == null || height < 120 || height > 220) {
      Modal.of(context).msgWarning('请填写有效身高（120–220 cm）');
      return false;
    }
    final weight = double.tryParse(_weightController.text.trim());
    if (weight == null || weight < 30 || weight > 200) {
      Modal.of(context).msgWarning('请填写有效体重（30–200 kg）');
      return false;
    }
    return true;
  }

  bool _validateGoal() {
    if (_goalCode == null) {
      Modal.of(context).msgWarning('请选择训练目标');
      return false;
    }
    if (_focusCodes.isEmpty) {
      Modal.of(context).msgWarning('请选择想练的部位');
      return false;
    }
    return true;
  }

  bool _validateConditions() {
    if (_weeklyDays.isEmpty) {
      Modal.of(context).msgWarning('请选择每周训练日');
      return false;
    }
    return true;
  }

  Future<void> _generatePlan() async {
    if (_generating) {
      return;
    }
    if (!_validateGoal()) {
      if (_step == 4) {
        _goToStep(1);
      }
      return;
    }
    if (!_validateConditions()) {
      if (_step == 4) {
        _goToStep(3);
      }
      return;
    }

    setState(() {
      _generating = true;
      _plan = null;
    });
    if (_step != 4) {
      _goToStep(4);
    }
    try {
      final generator =
          widget.planGenerator ?? QuestionnaireApi.instance.generate;
      final plan = await generator(_questionnairePayload());
      if (!mounted) {
        return;
      }
      if (plan.isEmpty) {
        throw const FormatException('后台没有返回 AI 方案');
      }
      setState(() {
        _generating = false;
        _plan = plan;
      });
    } catch (error, stackTrace) {
      logUiError('生成 AI 方案失败', error, stackTrace);
      if (!mounted) {
        return;
      }
      setState(() => _generating = false);
      await Modal.of(context).alertError(error.toString(), title: '生成 AI 方案失败');
      if (mounted) {
        _goToStep(3);
      }
    }
  }

  Map<String, Object?> _questionnairePayload() {
    final weekdays = _weeklyDays.toList()..sort();
    return {
      'goalCode': _goalCode,
      'trainPartCodes': _focusCodes.join(','),
      'currentWeightKg': double.tryParse(_weightController.text.trim()),
      'targetWeightKg': double.tryParse(_targetWeightController.text.trim()),
      'bodyTypeCode': _bodyTypeCode,
      'targetBodyTypeCode': _targetBodyTypeCode,
      'statusCodes': _statusCodes.join(','),
      'conditionCode': _conditionCode,
      'courseLevelCode': _courseLevelCode,
      'injuryCodes': _injuryCodes.join(','),
      'activityCode': _activityCode,
      'scheduleWeekdays': weekdays.join(','),
      'preferredTime': '$_timeLabel:00',
      'durationeachworkout': _durationMinutes,
    };
  }

  Future<void> _confirmPlan() async {
    final plan = _plan;
    if (plan == null || _savingPlan) {
      return;
    }
    final session = AppSessionScope.of(context);
    final loggedIn = session.isLoggedIn;
    setState(() => _savingPlan = true);
    try {
      // 把 /app/question 的原始返回原样提交，后端负责落库计划和排期。
      await QuestionnaireApi.instance.confirm(plan.confirmPayload);
      if (!mounted) {
        return;
      }
      await Modal.of(context).alertSuccess('方案已保存，开始训练吧');
      if (!mounted) {
        return;
      }
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute<void>(
          builder: (_) => loggedIn
              ? const MainShell()
              : AuthPage(initialPhone: widget.phone),
        ),
        (route) => false,
      );
    } catch (error, stackTrace) {
      logUiError('保存 AI 方案失败', error, stackTrace);
      if (mounted) {
        await Modal.of(context).alertError(error.toString(), title: '保存方案失败');
      }
    } finally {
      if (mounted) {
        setState(() => _savingPlan = false);
      }
    }
  }

  Future<void> _pickBirthMonth() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _birthMonth ?? DateTime(1998, 6),
      firstDate: DateTime(1940),
      lastDate: DateTime.now(),
      helpText: '选择出生年月',
      cancelText: '取消',
      confirmText: '确定',
    );
    if (picked == null || !mounted) {
      return;
    }
    setState(() => _birthMonth = DateTime(picked.year, picked.month));
  }

  Future<void> _pickPreferredTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _preferredTime,
      helpText: '选择方便训练的时间',
      cancelText: '取消',
      confirmText: '确定',
    );
    if (picked == null || !mounted) {
      return;
    }
    setState(() => _preferredTime = picked);
  }

  void _toggleFocus(String value) {
    setState(() {
      final items = _items('muscle_group_classification');
      final selected = items.firstWhere(
        (item) => item.value == value,
        orElse: () => DictItem(label: value, value: value),
      );
      if (selected.isExclusive) {
        if (_focusCodes.contains(value)) {
          _focusCodes.remove(value);
        } else {
          _focusCodes
            ..clear()
            ..add(value);
        }
        return;
      }
      for (final item in items) {
        if (item.isExclusive) {
          _focusCodes.remove(item.value);
        }
      }
      if (_focusCodes.contains(value)) {
        _focusCodes.remove(value);
      } else {
        _focusCodes.add(value);
      }
    });
  }

  void _toggleStatus(String value) {
    setState(() {
      if (!_statusCodes.remove(value)) {
        _statusCodes.add(value);
      }
    });
  }

  void _toggleInjury(String value) {
    setState(() {
      if (value == 'none') {
        if (_injuryCodes.contains('none')) {
          _injuryCodes.remove('none');
        } else {
          _injuryCodes
            ..clear()
            ..add('none');
        }
        return;
      }
      _injuryCodes.remove('none');
      if (_injuryCodes.contains(value)) {
        _injuryCodes.remove(value);
      } else {
        _injuryCodes.add(value);
      }
    });
  }

  void _toggleWeekday(int day) {
    setState(() {
      if (!_weeklyDays.remove(day)) {
        _weeklyDays.add(day);
      }
    });
  }

  Widget _weekdayChips() {
    return Row(
      children: [
        for (var day = 1; day <= 7; day++) ...[
          if (day > 1) const SizedBox(width: 6),
          Expanded(
            child: _WeekdayChip(
              label: _weekdayLabels[day - 1],
              selected: _weeklyDays.contains(day),
              onTap: () => _toggleWeekday(day),
            ),
          ),
        ],
      ],
    );
  }

  // ────────────────────────────────────────────────────────── 页面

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
            _OnboardingHeader(
              title: _titles[_step],
              step: _step,
              onBack: _handleBack,
            ),
            Expanded(
              child: _dictLoading
                  ? const Center(
                      child: CircularProgressIndicator(color: _brand),
                    )
                  : _dictFailed
                  ? _DictError(onRetry: _loadDicts)
                  : PageView(
                      controller: _pageController,
                      onPageChanged: (value) => setState(() => _step = value),
                      children: [
                        _buildBasicPage(),
                        _buildGoalPage(),
                        _buildHealthPage(),
                        _buildConditionPage(),
                        _buildPlanPage(),
                      ],
                    ),
            ),
            if (!_dictLoading && !_dictFailed) _buildBottomBar(context),
          ],
        ),
      ),
    );
  }

  Widget _buildBasicPage() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(_gutter, 16, _gutter, 24),
      children: [
        const _StepProgress(active: 0),
        const SizedBox(height: 18),
        const Text(
          '先认识一下你',
          style: TextStyle(
            color: _ink,
            fontSize: 22,
            fontWeight: FontWeight.w800,
            height: 1.25,
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          '这些信息会用于计算训练强度和消耗。',
          style: TextStyle(color: _hint, fontSize: 12, height: 1.5),
        ),
        const SizedBox(height: 22),
        const _FieldLabel('昵称'),
        TextField(
          controller: _nicknameController,
          maxLength: 16,
          cursorColor: _brand,
          textInputAction: TextInputAction.next,
          style: _inputStyle,
          decoration: _fieldDecoration('请输入昵称').copyWith(counterText: ''),
        ),
        const SizedBox(height: 18),
        const _FieldLabel('生理性别'),
        _singleChips(
          options: const ['男', '女', '不透露'],
          selected: _sex,
          onSelected: (value) => setState(() => _sex = value),
        ),
        const SizedBox(height: 18),
        const _FieldLabel('出生年月'),
        _buildBirthField(),
        const SizedBox(height: 18),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const _FieldLabel('身高'),
                  TextField(
                    controller: _heightController,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    cursorColor: _brand,
                    style: _inputStyle,
                    decoration: _fieldDecoration(
                      '175',
                    ).copyWith(suffixText: 'cm', suffixStyle: _unitStyle),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const _FieldLabel('当前体重'),
                  TextField(
                    controller: _weightController,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                    ],
                    cursorColor: _brand,
                    style: _inputStyle,
                    decoration: _fieldDecoration(
                      '66.0',
                    ).copyWith(suffixText: 'kg', suffixStyle: _unitStyle),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        const Text(
          '体重可随时修改，也可稍后在「身体数据」中补充体脂率。',
          style: TextStyle(color: _hint, fontSize: 10.5, height: 1.5),
        ),
      ],
    );
  }

  Widget _buildBirthField() {
    return InkWell(
      onTap: _pickBirthMonth,
      borderRadius: BorderRadius.circular(15),
      child: Container(
        height: 52,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          color: _field,
          borderRadius: BorderRadius.circular(15),
          border: Border.all(color: _line),
        ),
        child: Row(
          children: [
            Text(
              _birthMonth == null
                  ? '请选择出生年月'
                  : '${_birthMonth!.year} 年 ${_birthMonth!.month} 月',
              style: _birthMonth == null
                  ? const TextStyle(color: _hint, fontSize: 14)
                  : _inputStyle,
            ),
            const Spacer(),
            if (_birthMonth != null)
              Text(
                '$_age 岁',
                style: const TextStyle(color: _hint, fontSize: 11.5),
              ),
            const SizedBox(width: 8),
            const Icon(Icons.calendar_month_outlined, size: 18, color: _hint),
          ],
        ),
      ),
    );
  }

  Widget _buildGoalPage() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(_gutter, 16, _gutter, 24),
      children: [
        const _StepProgress(active: 1),
        const SizedBox(height: 18),
        const Text(
          '选择一个当前最主要的目标。',
          style: TextStyle(color: _hint, fontSize: 12, height: 1.5),
        ),
        const SizedBox(height: 14),
        for (final item in _items('training_goal')) ...[
          _GoalCard(
            option: _GoalOption(
              item.label,
              _goalDesc(item.value),
              _goalIcon(item.value),
            ),
            selected: _goalCode == item.value,
            onTap: () => setState(() => _goalCode = item.value),
          ),
          const SizedBox(height: 10),
        ],
        const SizedBox(height: 12),
        const _FieldLabel('想练的部位（可多选）'),
        _multiDictChips(
          items: _items('muscle_group_classification'),
          selected: _focusCodes,
          onToggle: _toggleFocus,
        ),
        const SizedBox(height: 20),
        const _FieldLabel('体脂率'),
        _singleDictChips(
          items: _items('current_body_type'),
          selected: _bodyTypeCode,
          onSelected: (value) => setState(() => _bodyTypeCode = value),
        ),
        const SizedBox(height: 20),
        const _FieldLabel('目标体型'),
        _singleDictChips(
          items: _items('target_body_type'),
          selected: _targetBodyTypeCode,
          onSelected: (value) => setState(() => _targetBodyTypeCode = value),
        ),
        const SizedBox(height: 20),
        const _FieldLabel('目标体重'),
        TextField(
          controller: _targetWeightController,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
          ],
          cursorColor: _brand,
          style: _inputStyle,
          decoration: _fieldDecoration(
            '如 55.0',
          ).copyWith(suffixText: 'kg', suffixStyle: _unitStyle),
        ),
        const SizedBox(height: 20),
        const _FieldLabel('学习课程'),
        _singleDictChips(
          items: _items('course_level'),
          selected: _courseLevelCode,
          onSelected: (value) => setState(() => _courseLevelCode = value),
        ),
        const SizedBox(height: 20),
        const _FieldLabel('运动情况'),
        _singleDictChips(
          items: _items('exercise_frequency'),
          selected: _activityCode,
          onSelected: (value) => setState(() => _activityCode = value),
        ),
      ],
    );
  }

  Widget _buildHealthPage() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(_gutter, 16, _gutter, 24),
      children: [
        const _StepProgress(active: 2),
        const SizedBox(height: 18),
        const Text(
          '以下信息只用于降低训练风险，不作医疗诊断。',
          style: TextStyle(color: _hint, fontSize: 12, height: 1.5),
        ),
        const SizedBox(height: 20),
        const _FieldLabel('当前状态（可多选）'),
        _multiDictChips(
          items: _items('current_state'),
          selected: _statusCodes,
          onToggle: _toggleStatus,
        ),
        const SizedBox(height: 20),
        const _FieldLabel('身体感受'),
        _singleDictChips(
          items: _items('health_status'),
          selected: _conditionCode,
          onSelected: (value) => setState(() => _conditionCode = value),
        ),
        const SizedBox(height: 20),
        const _FieldLabel('受过伤的部位（可多选）'),
        _multiDictChips(
          items: _items('injury_history'),
          selected: _injuryCodes,
          onToggle: _toggleInjury,
        ),
        const SizedBox(height: 14),
        if (_hasHealthRisk)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFFFFF4E5),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFFFE0B8)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.warning_amber_rounded,
                  size: 19,
                  color: Color(0xFFE08A00),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '已记录伤病部位',
                        style: TextStyle(
                          color: _ink,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        '生成方案时会避开相关高风险动作；训练中如有疼痛请立即停止。',
                        style: TextStyle(
                          color: _body,
                          fontSize: 11.5,
                          height: 1.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          )
        else
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: _mint,
              borderRadius: BorderRadius.circular(16),
            ),
            child: const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.check_circle_rounded, size: 19, color: _brandInk),
                SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '当前没有伤病',
                        style: TextStyle(
                          color: _ink,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      SizedBox(height: 4),
                      Text(
                        '如果训练中感到疼痛、头晕或不适，请立即停止。',
                        style: TextStyle(
                          color: _body,
                          fontSize: 11.5,
                          height: 1.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildConditionPage() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(_gutter, 16, _gutter, 24),
      children: [
        const _StepProgress(active: 3),
        const SizedBox(height: 20),
        _FieldLabel(
          '每周训练日（可多选）',
          trailing: _weeklyDays.isEmpty ? '未选择' : '已选 ${_weeklyDays.length} 天',
        ),
        _weekdayChips(),
        const SizedBox(height: 20),
        const _FieldLabel('每次运动时长'),
        _singleChips(
          options: [for (final minutes in _durationOptions) '$minutes 分钟'],
          selected: '$_durationMinutes 分钟',
          onSelected: (value) => setState(
            () => _durationMinutes = int.parse(value.split(' ').first),
          ),
        ),
        const SizedBox(height: 20),
        const _FieldLabel('方便训练的时间'),
        InkWell(
          onTap: _pickPreferredTime,
          borderRadius: BorderRadius.circular(15),
          child: Container(
            height: 52,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            decoration: BoxDecoration(
              color: _field,
              borderRadius: BorderRadius.circular(15),
              border: Border.all(color: _line),
            ),
            child: Row(
              children: [
                Text('选择时间 $_timeLabel', style: _inputStyle),
                const Spacer(),
                const Text(
                  '可修改',
                  style: TextStyle(color: _hint, fontSize: 10.5),
                ),
                const SizedBox(width: 8),
                const Icon(Icons.schedule_rounded, size: 18, color: _hint),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: _mint,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.event_available_rounded,
                size: 18,
                color: _brandInk,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  _weeklyDays.isEmpty
                      ? '请选择每周训练日'
                      : '每周 ${_weeklyDays.length} 天 · 每次 $_durationMinutes 分钟',
                  style: const TextStyle(
                    color: _body,
                    fontSize: 11.5,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPlanPage() {
    final plan = _plan;
    return ListView(
      padding: const EdgeInsets.fromLTRB(_gutter, 16, _gutter, 24),
      children: [
        if (_generating)
          _generatingView()
        else if (plan == null)
          _emptyPlanView()
        else ...[
          _PlanHeroCard(
            name: plan.planName.isEmpty ? _planTitle : plan.planName,
          ),
          const SizedBox(height: 14),
          _PlanMetricsCard(
            weeklyCount: plan.effectiveWeeklyCount,
            minutes: plan.effectiveSessionMinutes == 0
                ? _durationMinutes
                : plan.effectiveSessionMinutes,
            difficulty: _difficulty,
          ),
          const SizedBox(height: 14),
          _PlanScheduleCard(days: plan.firstWeek),
          if (plan.firstWeek.isNotEmpty &&
              plan.firstWeek.first.items.isNotEmpty) ...[
            const SizedBox(height: 14),
            _PlanItemsCard(items: plan.firstWeek.first.items),
          ],
          const SizedBox(height: 14),
          _PlanNoteCard(text: _planDescription(plan)),
        ],
      ],
    );
  }

  String _planDescription(GeneratedPlan plan) {
    final intro = plan.intro?.trim();
    if (intro != null && intro.isNotEmpty) {
      return intro;
    }
    final message = plan.meta['message']?.toString().trim();
    if (message != null && message.isNotEmpty) {
      return message;
    }
    return _planNote;
  }

  Widget _generatingView() {
    return Padding(
      padding: const EdgeInsets.only(top: 90),
      child: Column(
        children: [
          Container(
            width: 58,
            height: 58,
            decoration: const BoxDecoration(
              color: _mint,
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.auto_awesome, size: 26, color: _brandInk),
          ),
          const SizedBox(height: 20),
          const Text(
            'AI 正在生成你的方案…',
            style: TextStyle(
              color: _ink,
              fontSize: 17,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            '正在匹配训练强度、动作与每周安排',
            style: TextStyle(color: _hint, fontSize: 12),
          ),
          const SizedBox(height: 26),
          const SizedBox(
            width: 140,
            child: LinearProgressIndicator(
              minHeight: 3,
              backgroundColor: _line,
              color: _brand,
              borderRadius: BorderRadius.all(Radius.circular(99)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _emptyPlanView() {
    return Padding(
      padding: const EdgeInsets.only(top: 80),
      child: Column(
        children: [
          Container(
            width: 58,
            height: 58,
            decoration: const BoxDecoration(
              color: _mint,
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.auto_awesome, size: 26, color: _brandInk),
          ),
          const SizedBox(height: 18),
          const Text(
            '还没有生成方案',
            style: TextStyle(
              color: _ink,
              fontSize: 17,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            '点击下方按钮，根据你的资料生成第一版计划。',
            textAlign: TextAlign.center,
            style: TextStyle(color: _hint, fontSize: 12, height: 1.5),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomBar(BuildContext context) {
    final planStep = _step == 4;
    final String label;
    VoidCallback? onPressed;

    if (_step == 0 && _savingBasic) {
      label = '保存中...';
      onPressed = null;
    } else if (_step < 3) {
      label = _step == 2 ? '确认并继续' : '下一步';
      onPressed = _handleNext;
    } else if (_step == 3) {
      label = _generating ? 'AI 生成中…' : '生成我的 AI 方案';
      onPressed = _generating ? null : _generatePlan;
    } else if (_generating) {
      label = 'AI 生成中…';
      onPressed = null;
    } else if (_savingPlan) {
      label = '保存中...';
      onPressed = null;
    } else if (_plan == null) {
      label = '生成我的 AI 方案';
      onPressed = _generatePlan;
    } else {
      label = '确认方案，开始训练';
      onPressed = _confirmPlan;
    }

    return Container(
      padding: EdgeInsets.fromLTRB(
        _gutter,
        12,
        _gutter,
        12 + MediaQuery.paddingOf(context).bottom,
      ),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: _line)),
        boxShadow: [
          BoxShadow(
            color: Color(0x140E1726),
            blurRadius: 20,
            offset: Offset(0, -8),
            spreadRadius: -12,
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _PrimaryButton(label: label, onPressed: onPressed),
          if (planStep && _plan != null && !_generating && !_savingPlan)
            TextButton(
              onPressed: _generatePlan,
              style: TextButton.styleFrom(
                foregroundColor: _body,
                minimumSize: const Size.fromHeight(38),
              ),
              child: const Text(
                '重新生成',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
            ),
        ],
      ),
    );
  }

  // ────────────────────────────────────────────────────────── 小组件

  Widget _singleChips({
    required List<String> options,
    required String? selected,
    required ValueChanged<String> onSelected,
  }) {
    return Wrap(
      spacing: 9,
      runSpacing: 9,
      children: [
        for (final option in options)
          _ChipButton(
            label: option,
            selected: selected == option,
            onTap: () => onSelected(option),
          ),
      ],
    );
  }

  Widget _singleDictChips({
    required List<DictItem> items,
    required String? selected,
    required ValueChanged<String> onSelected,
  }) {
    return Wrap(
      spacing: 9,
      runSpacing: 9,
      children: [
        for (final item in items)
          _ChipButton(
            label: item.label,
            selected: selected == item.value,
            onTap: () => onSelected(item.value),
          ),
      ],
    );
  }

  Widget _multiDictChips({
    required List<DictItem> items,
    required Set<String> selected,
    required ValueChanged<String> onToggle,
  }) {
    return Wrap(
      spacing: 9,
      runSpacing: 9,
      children: [
        for (final item in items)
          _ChipButton(
            label: item.label,
            selected: selected.contains(item.value),
            onTap: () => onToggle(item.value),
          ),
      ],
    );
  }

  IconData _goalIcon(String value) {
    switch (value) {
      case 'muscle_gain':
        return Icons.fitness_center_rounded;
      case 'core_strengthen':
        return Icons.adjust_rounded;
      case 'shape_improve':
        return Icons.accessibility_new_rounded;
      case 'health_maintain':
        return Icons.bolt_rounded;
      default:
        return Icons.trending_down_rounded;
    }
  }

  String _goalDesc(String value) {
    switch (value) {
      case 'muscle_gain':
        return '增加肌肉量和基础力量';
      case 'core_strengthen':
        return '强化核心，提升身体稳定性';
      case 'shape_improve':
        return '改善体态与身体线条';
      case 'health_maintain':
        return '增强耐力与日常活力';
      default:
        return '降低体脂，改善身体线条';
    }
  }

  InputDecoration _fieldDecoration(String hintText) {
    final radius = BorderRadius.circular(15);
    OutlineInputBorder border(Color color) => OutlineInputBorder(
      borderRadius: radius,
      borderSide: BorderSide(color: color, width: 1.2),
    );
    return InputDecoration(
      hintText: hintText,
      hintStyle: const TextStyle(color: _hint, fontSize: 14),
      filled: true,
      fillColor: _field,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      border: border(_line),
      enabledBorder: border(_line),
      focusedBorder: border(_brand),
    );
  }
}

// ────────────────────────────────────────────────────────────── 头部 / 进度

class _OnboardingHeader extends StatelessWidget {
  const _OnboardingHeader({
    required this.title,
    required this.step,
    required this.onBack,
  });

  final String title;
  final int step;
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
          Expanded(
            child: Text(
              title,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 20,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.2,
                height: 1.2,
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            decoration: BoxDecoration(
              color: const Color(0x1AFFFFFF),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: const Color(0x33FFFFFF)),
            ),
            child: const Text(
              'AI 定制',
              style: TextStyle(
                color: Colors.white,
                fontSize: 10,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Text(
            '${step + 1}/5',
            style: const TextStyle(color: Color(0xB3FFFFFF), fontSize: 11),
          ),
        ],
      ),
    );
  }
}

class _StepProgress extends StatelessWidget {
  const _StepProgress({required this.active});

  final int active;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (var index = 0; index < 4; index++) ...[
          if (index > 0) const SizedBox(width: 6),
          Expanded(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              height: 4,
              decoration: BoxDecoration(
                color: index <= active ? _brand : _line,
                borderRadius: BorderRadius.circular(99),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

// ────────────────────────────────────────────────────────────── 表单 / 选择

class _DictError extends StatelessWidget {
  const _DictError({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: const BoxDecoration(
                color: _mint,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.cloud_off_rounded,
                size: 26,
                color: _brandInk,
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              '训练选项加载失败',
              style: TextStyle(
                color: _ink,
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              '请检查网络后重新加载',
              style: TextStyle(color: _hint, fontSize: 12),
            ),
            const SizedBox(height: 18),
            SizedBox(
              width: 150,
              height: 44,
              child: FilledButton(
                onPressed: onRetry,
                style: FilledButton.styleFrom(
                  backgroundColor: _brand,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                child: const Text(
                  '重新加载',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.label, {this.trailing});

  final String label;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, left: 2),
      child: Row(
        children: [
          Text(
            label,
            style: const TextStyle(
              color: _ink,
              fontSize: 13,
              fontWeight: FontWeight.w700,
              height: 1.2,
            ),
          ),
          if (trailing != null) ...[
            const Spacer(),
            Text(
              trailing!,
              style: const TextStyle(color: _hint, fontSize: 10.5),
            ),
          ],
        ],
      ),
    );
  }
}

class _WeekdayChip extends StatelessWidget {
  const _WeekdayChip({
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
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        height: 44,
        decoration: BoxDecoration(
          color: selected ? _mint : Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? _brand : _line, width: 1.4),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              color: selected ? _brandInk : _body,
              fontSize: 12,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

class _ChipButton extends StatelessWidget {
  const _ChipButton({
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
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? _mint : Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? _brand : _line, width: 1.4),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? _brandInk : _body,
            fontSize: 13,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

class _GoalCard extends StatelessWidget {
  const _GoalCard({
    required this.option,
    required this.selected,
    required this.onTap,
  });

  final _GoalOption option;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.fromLTRB(14, 14, 12, 14),
          decoration: BoxDecoration(
            color: selected ? _mint.withAlpha(150) : Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: selected ? _brand : _line, width: 1.4),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: selected ? _mint : _field,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(option.icon, size: 20, color: _brandInk),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      option.title,
                      style: const TextStyle(
                        color: _ink,
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      option.desc,
                      style: const TextStyle(
                        color: _hint,
                        fontSize: 11.5,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: selected ? _brand : Colors.transparent,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected ? _brand : _line,
                    width: 1.4,
                  ),
                ),
                child: selected
                    ? const Icon(Icons.check, size: 14, color: Colors.white)
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PlanMetric extends StatelessWidget {
  const _PlanMetric({required this.value, required this.label});

  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          value,
          style: const TextStyle(
            color: _ink,
            fontSize: 22,
            fontWeight: FontWeight.w800,
            height: 1.1,
          ),
        ),
        const SizedBox(height: 5),
        Text(
          label,
          textAlign: TextAlign.center,
          style: const TextStyle(color: _hint, fontSize: 10.5),
        ),
      ],
    );
  }
}

class _MetricDivider extends StatelessWidget {
  const _MetricDivider();

  @override
  Widget build(BuildContext context) {
    return Container(width: 1, height: 30, color: _line);
  }
}

class _PlanHeroCard extends StatelessWidget {
  const _PlanHeroCard({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: _brandGradient,
        borderRadius: BorderRadius.circular(20),
        boxShadow: const [
          BoxShadow(
            color: Color(0x4D00C48C),
            blurRadius: 28,
            offset: Offset(0, 14),
            spreadRadius: -14,
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: const BoxDecoration(
              color: Color(0x29FFFFFF),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.auto_awesome,
              size: 20,
              color: Colors.white,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    height: 1.3,
                  ),
                ),
                const SizedBox(height: 5),
                const Text(
                  '根据你的目标与训练条件生成',
                  style: TextStyle(
                    color: Color(0xD2FFFFFF),
                    fontSize: 11,
                    height: 1.4,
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

class _PlanMetricsCard extends StatelessWidget {
  const _PlanMetricsCard({
    required this.weeklyCount,
    required this.minutes,
    required this.difficulty,
  });

  final int weeklyCount;
  final int minutes;
  final String difficulty;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _line),
        boxShadow: _cardShadow,
      ),
      child: Row(
        children: [
          Expanded(
            child: _PlanMetric(value: '$weeklyCount', label: '每周训练 / 天'),
          ),
          const _MetricDivider(),
          Expanded(
            child: _PlanMetric(value: '$minutes', label: '每次 / 分钟'),
          ),
          const _MetricDivider(),
          Expanded(
            child: _PlanMetric(value: difficulty, label: '计划难度'),
          ),
        ],
      ),
    );
  }
}

class _PlanScheduleCard extends StatelessWidget {
  const _PlanScheduleCard({required this.days});

  final List<GeneratedPlanDay> days;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 16, 14, 6),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _line),
        boxShadow: _cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(left: 2),
            child: Text(
              '第一周安排',
              style: TextStyle(
                color: _ink,
                fontSize: 14,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(height: 8),
          if (days.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 14),
              child: Text(
                '后台暂未返回训练日',
                style: TextStyle(color: _hint, fontSize: 12),
              ),
            )
          else
            for (final day in days) _PlanDayRow(day: day),
        ],
      ),
    );
  }
}

class _PlanItemsCard extends StatelessWidget {
  const _PlanItemsCard({required this.items});

  final List<PlanTemplateItem> items;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _line),
        boxShadow: _cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '动作安排',
            style: TextStyle(
              color: _ink,
              fontSize: 14,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 10),
          for (final item in items.take(6))
            Padding(
              padding: const EdgeInsets.only(bottom: 9),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      item.displayName,
                      style: const TextStyle(
                        color: _body,
                        fontSize: 12,
                        height: 1.3,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    item.targetLabel,
                    style: const TextStyle(color: _hint, fontSize: 10.5),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _PlanNoteCard extends StatelessWidget {
  const _PlanNoteCard({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _line),
        boxShadow: _cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '方案说明',
            style: TextStyle(
              color: _ink,
              fontSize: 14,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            text,
            style: const TextStyle(color: _body, fontSize: 12, height: 1.6),
          ),
        ],
      ),
    );
  }
}

class _PlanDayRow extends StatelessWidget {
  const _PlanDayRow({required this.day});

  final GeneratedPlanDay day;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 11),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: const BoxDecoration(
              color: _mint,
              shape: BoxShape.circle,
            ),
            child: Center(
              child: Text(
                day.dayLabel,
                style: const TextStyle(
                  color: _brandInk,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (day.planName ?? '').trim().isEmpty
                      ? '训练安排'
                      : day.planName!.trim(),
                  style: const TextStyle(
                    color: _ink,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    height: 1.2,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  day.itemSummary,
                  style: const TextStyle(
                    color: _hint,
                    fontSize: 10.5,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
          Text(
            day.durationMinutes == null ? '' : '${day.durationMinutes} 分钟',
            style: const TextStyle(color: _body, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: onPressed == null ? 0.6 : 1,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: _brandGradient,
          borderRadius: BorderRadius.circular(16),
          boxShadow: const [
            BoxShadow(
              color: Color(0x5200C48C),
              blurRadius: 28,
              spreadRadius: -14,
              offset: Offset(0, 14),
            ),
          ],
        ),
        child: SizedBox(
          width: double.infinity,
          height: 54,
          child: FilledButton(
            onPressed: onPressed,
            style: FilledButton.styleFrom(
              backgroundColor: Colors.transparent,
              disabledBackgroundColor: Colors.transparent,
              foregroundColor: Colors.white,
              disabledForegroundColor: Colors.white,
              elevation: 0,
              shadowColor: Colors.transparent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 1,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ────────────────────────────────────────────────────────────── 数据 / 色板

class _GoalOption {
  const _GoalOption(this.title, this.desc, this.icon);

  final String title;
  final String desc;
  final IconData icon;
}

const _inputStyle = TextStyle(
  color: _ink,
  fontSize: 14,
  fontWeight: FontWeight.w600,
);

const _unitStyle = TextStyle(color: _hint, fontSize: 11.5);

const _bg = Color(0xFFF4F7FB);
const _ink = Color(0xFF0E1726);
const _body = Color(0xFF5A6B85);
const _hint = Color(0xFF97A5BB);
const _line = Color(0xFFE6EBF3);
const _field = Color(0xFFF6F8FC);
const _mint = Color(0xFFE8F9F3);
const _brand = Color(0xFF00C48C);
const _brandInk = Color(0xFF00A87A);
const _blue = Color(0xFF2E7CF6);

const _cardShadow = [
  BoxShadow(
    color: Color(0x330E1726),
    blurRadius: 16,
    offset: Offset(0, 8),
    spreadRadius: -14,
  ),
];

const _brandGradient = LinearGradient(
  colors: [_brand, _blue],
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
);

const _heroGradient = LinearGradient(
  colors: [Color(0xFF0B1424), Color(0xFF132238), Color(0xFF16304A)],
  stops: [0, 0.58, 1],
  begin: Alignment(-0.2, -1),
  end: Alignment(0.2, 1),
);
