import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../api/system/dict/dict_service.dart';
import '../../models/dict_item.dart';
import '../../models/user_questionnaire.dart';
import '../../utils/ui.dart';

/// 问卷详情：只读展示，不提供修改和删除。
class QuestionnaireDetailPage extends StatefulWidget {
  const QuestionnaireDetailPage({
    super.key,
    required this.record,
    this.dictLoader,
  });

  final UserQuestionnaire record;
  final DictLoader? dictLoader;

  @override
  State<QuestionnaireDetailPage> createState() =>
      _QuestionnaireDetailPageState();
}

class _QuestionnaireDetailPageState extends State<QuestionnaireDetailPage> {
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

  DictLoader get _loader => widget.dictLoader ?? DictService.instance.load;

  @override
  void initState() {
    super.initState();
    _loadDicts();
  }

  Future<void> _loadDicts() async {
    try {
      final results = await Future.wait([
        for (final type in _dictTypes) _loader(type),
      ]);
      if (!mounted) return;
      setState(() {
        for (var i = 0; i < _dictTypes.length; i++) {
          _dicts[_dictTypes[i]] = results[i];
        }
      });
    } catch (error, stackTrace) {
      logUiError('加载问卷字典失败', error, stackTrace);
    }
  }

  String _label(String type, String? code) {
    final value = code?.trim() ?? '';
    if (value.isEmpty) return '—';
    for (final item in _dicts[type] ?? const <DictItem>[]) {
      if (item.value == value || item.label == value) {
        return item.label;
      }
    }
    return value;
  }

  String _labels(String type, List<String> codes) {
    if (codes.isEmpty) return '—';
    return codes.map((code) => _label(type, code)).join('、');
  }

  String _weight(double? value) {
    if (value == null) return '—';
    return '${value.toStringAsFixed(value.truncateToDouble() == value ? 0 : 1)} kg';
  }

  @override
  Widget build(BuildContext context) {
    final record = widget.record;
    return Scaffold(
      backgroundColor: _bg,
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
        ),
        child: Column(
          children: [
            _PageHeader(onBack: () => Navigator.of(context).pop()),
            Expanded(
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  22,
                  16,
                  22,
                  24 + MediaQuery.paddingOf(context).bottom,
                ),
                children: [
                  _SectionCard(
                    title: '训练目标',
                    children: [
                      _InfoRow(
                        label: '训练目标',
                        value: _label('training_goal', record.goalCode),
                      ),
                      _InfoRow(
                        label: '想练部位',
                        value: _labels(
                          'muscle_group_classification',
                          record.trainPartCodes,
                        ),
                      ),
                      _InfoRow(
                        label: '学习课程',
                        value: _label('course_level', record.courseLevelCode),
                      ),
                      _InfoRow(
                        label: '运动情况',
                        value: _label(
                          'exercise_frequency',
                          record.activityCode,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  _SectionCard(
                    title: '身体数据',
                    children: [
                      _InfoRow(
                        label: '当前体重',
                        value: _weight(record.currentWeightKg),
                      ),
                      _InfoRow(
                        label: '目标体重',
                        value: _weight(record.targetWeightKg),
                      ),
                      _InfoRow(
                        label: '体脂率',
                        value: _label('current_body_type', record.bodyTypeCode),
                      ),
                      _InfoRow(
                        label: '目标体型',
                        value: _label(
                          'target_body_type',
                          record.targetBodyTypeCode,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  _SectionCard(
                    title: '健康情况',
                    children: [
                      _InfoRow(
                        label: '当前状态',
                        value: _labels('current_state', record.statusCodes),
                      ),
                      _InfoRow(
                        label: '身体感受',
                        value: _label('health_status', record.conditionCode),
                      ),
                      _InfoRow(
                        label: '受伤部位',
                        value: _labels('injury_history', record.injuryCodes),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  _SectionCard(
                    title: '训练安排',
                    children: [
                      _InfoRow(
                        label: '训练星期',
                        value: record.weekdaysLabel.isEmpty
                            ? '—'
                            : record.weekdaysLabel,
                      ),
                      _InfoRow(
                        label: '偏好时间',
                        value: record.preferredTimeLabel.isEmpty
                            ? '—'
                            : record.preferredTimeLabel,
                      ),
                      _InfoRow(
                        label: '每次时长',
                        value: record.durationeachworkout == null
                            ? '—'
                            : '${record.durationeachworkout} 分钟',
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  _SectionCard(
                    title: '记录信息',
                    children: [
                      _InfoRow(label: '提交时间', value: _date(record.createTime)),
                      _InfoRow(label: '更新时间', value: _date(record.updateTime)),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _date(DateTime? value) {
    if (value == null) return '—';
    final month = value.month.toString().padLeft(2, '0');
    final day = value.day.toString().padLeft(2, '0');
    final hour = value.hour.toString().padLeft(2, '0');
    final minute = value.minute.toString().padLeft(2, '0');
    return '${value.year}-$month-$day $hour:$minute';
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
            '问卷详情',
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

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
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
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: _ink,
              fontSize: 14,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 6),
          ...children,
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 76,
            child: Text(
              label,
              style: const TextStyle(color: _hint, fontSize: 12, height: 1.4),
            ),
          ),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: const TextStyle(
                color: _ink,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

const _bg = Color(0xFFF4F7FB);
const _ink = Color(0xFF0E1726);
const _hint = Color(0xFF97A5BB);
const _line = Color(0xFFE6EBF3);

const _heroGradient = LinearGradient(
  colors: [Color(0xFF0B1424), Color(0xFF132238), Color(0xFF16304A)],
  stops: [0, 0.58, 1],
  begin: Alignment(-0.2, -1),
  end: Alignment(0.2, 1),
);
