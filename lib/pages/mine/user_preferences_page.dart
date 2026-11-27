import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api/business/questionnaire_api.dart';
import '../../api/system/dict/dict_service.dart';
import '../../models/dict_item.dart';
import '../../models/user_questionnaire.dart';
import '../../utils/ui.dart';
import 'questionnaire_detail_page.dart';

/// 用户问卷：读取 `/app/question/list`，展示当前登录用户的问卷记录。
///
/// 只读列表：点击某条进入 [QuestionnaireDetailPage] 查看详情，不提供修改/删除。
class UserPreferencesPage extends StatefulWidget {
  const UserPreferencesPage({
    super.key,
    this.api,
    this.dictLoader,
    this.questionnaireLoader,
  });

  /// 问卷接口，默认走 [QuestionnaireApi.instance]；测试时可以注入假实现。
  final QuestionnaireApi? api;

  /// 字典加载器，默认走 [DictService.instance]；测试时可以注入假实现。
  final DictLoader? dictLoader;

  /// 测试时可注入问卷列表；为空时走 [QuestionnaireApi.listMine]。
  final Future<List<UserQuestionnaire>> Function()? questionnaireLoader;

  @override
  State<UserPreferencesPage> createState() => _UserPreferencesPageState();
}

class _UserPreferencesPageState extends State<UserPreferencesPage> {
  static const _gutter = 22.0;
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

  final Map<String, List<DictItem>> _dicts = {};
  List<UserQuestionnaire> _records = const [];
  bool _loading = true;
  String? _error;

  QuestionnaireApi get _api => widget.api ?? QuestionnaireApi.instance;

  DictLoader get _loader => widget.dictLoader ?? DictService.instance.load;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final recordsFuture =
          widget.questionnaireLoader?.call() ?? _api.listMine();
      final dictsFuture = Future.wait([
        for (final type in _dictTypes) _loadDict(type),
      ]);
      final records = await recordsFuture;
      final dicts = await dictsFuture;
      if (!mounted) return;
      setState(() {
        _records = records;
        for (var i = 0; i < _dictTypes.length; i++) {
          _dicts[_dictTypes[i]] = dicts[i];
        }
        _loading = false;
      });
    } catch (error, stackTrace) {
      logUiError('加载用户问卷失败', error, stackTrace);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.toString();
      });
    }
  }

  Future<List<DictItem>> _loadDict(String type) async {
    try {
      return await _loader(type);
    } catch (error, stackTrace) {
      logUiError('加载问卷字典 $type 失败', error, stackTrace);
      return const <DictItem>[];
    }
  }

  String _label(String type, String? code) {
    final value = code?.trim() ?? '';
    if (value.isEmpty) return '';
    for (final item in _dicts[type] ?? const <DictItem>[]) {
      if (item.value == value || item.label == value) {
        return item.label;
      }
    }
    return value;
  }

  String _labels(String type, List<String> codes) {
    if (codes.isEmpty) return '';
    return codes.map((code) => _label(type, code)).join('、');
  }

  String _weight(double? value) {
    if (value == null) return '—';
    return '${value.toStringAsFixed(value.truncateToDouble() == value ? 0 : 1)} kg';
  }

  String _date(DateTime? value) {
    if (value == null) return '';
    final month = value.month.toString().padLeft(2, '0');
    final day = value.day.toString().padLeft(2, '0');
    return '${value.year}.$month.$day';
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
            _PageHeader(onBack: () => Navigator.of(context).pop()),
            Expanded(child: _buildBody()),
          ],
        ),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(color: _brand));
    }
    if (_error != null) {
      return _ErrorBody(message: _error!, onRetry: _load);
    }
    if (_records.isEmpty) {
      return const _EmptyBody();
    }
    return RefreshIndicator(
      color: _brand,
      onRefresh: _load,
      child: ListView(
        padding: EdgeInsets.fromLTRB(
          _gutter,
          16,
          _gutter,
          24 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  '问卷记录',
                  style: TextStyle(
                    color: _ink,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Text(
                '共 ${_records.length} 份',
                style: const TextStyle(color: _hint, fontSize: 10.5),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (final record in _records) ...[
            _RecordCard(
              record: record,
              goalLabel: _label('training_goal', record.goalCode),
              courseLabel: _label('course_level', record.courseLevelCode),
              partsLabel: _labels(
                'muscle_group_classification',
                record.trainPartCodes,
              ),
              dateLabel: _date(record.createTime),
              weightLabel:
                  '${_weight(record.currentWeightKg)} → ${_weight(record.targetWeightKg)}',
              scheduleLabel: [
                if (record.weekdaysLabel.isNotEmpty) record.weekdaysLabel,
                if (record.preferredTimeLabel.isNotEmpty)
                  record.preferredTimeLabel,
              ].join(' · '),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => QuestionnaireDetailPage(
                    record: record,
                    dictLoader: widget.dictLoader,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          const SizedBox(height: 8),
          const Text(
            '问卷仅用于生成训练方案，暂不支持修改或删除。',
            textAlign: TextAlign.center,
            style: TextStyle(color: _hint, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

class _RecordCard extends StatelessWidget {
  const _RecordCard({
    required this.record,
    required this.goalLabel,
    required this.courseLabel,
    required this.partsLabel,
    required this.dateLabel,
    required this.weightLabel,
    required this.scheduleLabel,
    required this.onTap,
  });

  final UserQuestionnaire record;
  final String goalLabel;
  final String courseLabel;
  final String partsLabel;
  final String dateLabel;
  final String weightLabel;
  final String scheduleLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final title = goalLabel.isEmpty ? '训练问卷' : goalLabel;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 16, 14, 16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(18),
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
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: const BoxDecoration(
                  color: _mint,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.assignment_outlined,
                  size: 20,
                  color: _brandInk,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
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
                              fontSize: 14,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        if (dateLabel.isNotEmpty)
                          Text(
                            dateLabel,
                            style: const TextStyle(color: _hint, fontSize: 10),
                          ),
                      ],
                    ),
                    if (courseLabel.isNotEmpty || partsLabel.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        [
                          if (courseLabel.isNotEmpty) courseLabel,
                          if (partsLabel.isNotEmpty) partsLabel,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: _body,
                          fontSize: 11.5,
                          height: 1.3,
                        ),
                      ),
                    ],
                    if (record.currentWeightKg != null ||
                        record.targetWeightKg != null) ...[
                      const SizedBox(height: 5),
                      Text(
                        weightLabel,
                        style: const TextStyle(color: _hint, fontSize: 11),
                      ),
                    ],
                    if (scheduleLabel.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        scheduleLabel,
                        style: const TextStyle(color: _hint, fontSize: 11),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 6),
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: _hint,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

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
            '用户偏好',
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

class _EmptyBody extends StatelessWidget {
  const _EmptyBody();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: const BoxDecoration(
                color: _mint,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.assignment_outlined,
                size: 28,
                color: _brandInk,
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              '还没有问卷记录',
              style: TextStyle(
                color: _ink,
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              '完成注册问卷后会显示在这里',
              textAlign: TextAlign.center,
              style: TextStyle(color: _hint, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorBody extends StatelessWidget {
  const _ErrorBody({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded, size: 34, color: _hint),
            const SizedBox(height: 12),
            const Text(
              '问卷加载失败',
              style: TextStyle(
                color: _ink,
                fontSize: 15,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: _hint, fontSize: 11.5),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: onRetry,
              style: FilledButton.styleFrom(
                backgroundColor: _brand,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: const Text('重新加载'),
            ),
          ],
        ),
      ),
    );
  }
}

const _bg = Color(0xFFF4F7FB);
const _ink = Color(0xFF0E1726);
const _body = Color(0xFF5A6B85);
const _hint = Color(0xFF97A5BB);
const _line = Color(0xFFE6EBF3);
const _mint = Color(0xFFE8F9F3);
const _brand = Color(0xFF00C48C);
const _brandInk = Color(0xFF00A87A);

const _heroGradient = LinearGradient(
  colors: [Color(0xFF0B1424), Color(0xFF132238), Color(0xFF16304A)],
  stops: [0, 0.58, 1],
  begin: Alignment(-0.2, -1),
  end: Alignment(0.2, 1),
);
