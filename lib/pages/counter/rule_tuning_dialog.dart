import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:pec_fly_sdk/pec_fly_sdk.dart';
import 'package:share_plus/share_plus.dart';

import '../../fitness/fitness_action.dart';

/// 现场调参（SDK 方案 C）：编辑当前动作 rules 的深拷贝，校验通过后返回新的
/// [FitnessAction]；取消不改变当前配置。只展示已启用规则的有效数值字段。
class RuleTuningDialog extends StatefulWidget {
  final FitnessAction action;
  const RuleTuningDialog({super.key, required this.action});

  @override
  State<RuleTuningDialog> createState() => _RuleTuningDialogState();
}

class _RuleTuningDialogState extends State<RuleTuningDialog> {
  static const _parameters = <(String, List<String>)>[
    ('不同步时间差上限（秒）', ['bilateral_sync', 'threshold_sec']),
    ('打开角度下限（°）', ['open_range', 'threshold']),
    ('合拢中心（B0）', ['close_range', 'threshold']),
    ('合拢容差（B0）', ['close_range', 'uncertainty_margin']),
    ('打开允许短缺时间（秒）', ['tempo', 'allowed_opening_shortfall_sec']),
    ('回程过快阈值（秒，仅观察）', ['tempo', 'threshold_sec']),
    ('肩倾斜普通触发（°）', ['shoulder_tilt', 'trigger_angle_deg']),
    ('肩倾斜恢复（°）', ['shoulder_tilt', 'recovery_angle_deg']),
    ('肩倾斜普通持续（秒）', ['shoulder_tilt', 'trigger_duration_sec']),
    ('肩倾斜快速触发（°）', ['shoulder_tilt', 'fast_trigger', 'angle_deg']),
    ('肩倾斜快速持续（秒）', ['shoulder_tilt', 'fast_trigger', 'duration_sec']),
    ('左肩耸肩触发（px）', ['shoulder_shrug', 'sides', 'left', 'trigger_px']),
    ('左肩耸肩恢复（px）', ['shoulder_shrug', 'sides', 'left', 'recovery_px']),
    ('右肩耸肩触发（px）', ['shoulder_shrug', 'sides', 'right', 'trigger_px']),
    ('右肩耸肩恢复（px）', ['shoulder_shrug', 'sides', 'right', 'recovery_px']),
    ('耸肩触发持续（秒）', ['shoulder_shrug', 'trigger_duration_sec']),
    ('耸肩恢复持续（秒）', ['shoulder_shrug', 'recovery_duration_sec']),
  ];

  /// 新动作的通用规则按规则 ID 给出面板名称；未列出的规则沿用按指标命名的旧格式。
  static const _ruleLabels = <String, String>{
    'raise_short': '上举不足·肘高',
    'raise_over': '过度上举·肘高',
    'front_raise': '往前举·双腕间距',
    'press_short': '上举不足·腕高',
    'lower_too_deep': '下放过低·肘高',
    'elbow_back': '肘部后送·上臂长度',
    'open_over': '打开过大·双腕间距',
  };
  final _form = GlobalKey<FormState>();
  late final Map<String, dynamic> _rules;
  final _fields = <(String, List<String>)>[];
  final _controllers = <TextEditingController>[];
  String? _error;

  bool _allowsNegative(List<String> path) =>
      _rules['rules'][path.first]['type'] == 'metric_threshold' &&
      const ['threshold', 'recovery'].contains(path.last);

  @override
  void initState() {
    super.initState();
    _rules =
        jsonDecode(jsonEncode(widget.action.rules)) as Map<String, dynamic>;
    final parameters = [..._parameters];
    final entries = _rules['rules'] as Map;
    // 旧三条按固定顺序排在前面；其余通用规则按文件中的顺序追加，新动作无需再改本面板。
    const legacyIds = ['push_short', 'elbow_rise', 'shrug_ratio'];
    final ruleIds = [
      ...legacyIds,
      for (final id in entries.keys)
        if (!legacyIds.contains(id)) id as String,
    ];
    for (final id in ruleIds) {
      final rule = entries[id];
      if (rule is! Map || rule['type'] != 'metric_threshold') continue;
      final name =
          _ruleLabels[id] ??
          switch (rule['metric']) {
            'arm_straightness' => '手臂直线度',
            'wrist_rise_over_torso' => '腕部抬升',
            'elbow_rise_over_torso' => '肘部抬升',
            'shoulder_elevation_over_torso' => '耸肩比例',
            'wrist_gap_over_shoulder_width' => '双腕间距',
            'upper_arm_over_shoulder_width' => '上臂长度',
            _ => '指标',
          };
      final observation = rule['feedback_enabled'] != true ? '，未标定/仅观察' : '';
      final duration = rule['aggregate'] == 'duration_over';
      final limit = duration
          ? '触发'
          : const ['<', '<='].contains(rule['operator'])
          ? '上限'
          : '下限';
      parameters.add(('$name$limit（无量纲$observation）', [id, 'threshold']));
      if (duration) {
        parameters.add(('$name恢复（无量纲$observation）', [id, 'recovery']));
        parameters.add(('$name持续（秒$observation）', [id, 'min_duration_sec']));
      }
    }
    for (final field in parameters) {
      final rule = entries[field.$2.first];
      if (rule is! Map || rule['enabled'] != true) continue;
      dynamic value = _rules['rules'];
      for (final key in field.$2) {
        if (value is! Map) {
          value = null;
          break;
        }
        value = value[key];
      }
      if (value is! num) continue;
      _fields.add(field);
      _controllers.add(TextEditingController(text: value.toString()));
    }
  }

  FitnessAction? _candidate() {
    if (!_form.currentState!.validate()) return null;
    try {
      for (var i = 0; i < _fields.length; i++) {
        final path = _fields[i].$2;
        var target = _rules['rules'] as Map;
        for (final key in path.take(path.length - 1)) {
          target = target[key] as Map;
        }
        target[path.last] = double.parse(_controllers[i].text.trim());
      }
      final action = widget.action.copyWith(rules: _rules);
      PecFlySession.validateConfig(action.toMessage());
      setState(() => _error = null);
      return action;
    } catch (e) {
      setState(() => _error = '参数校验失败：$e');
      return null;
    }
  }

  Future<void> _exportRules() async {
    final action = _candidate();
    if (action == null) return;
    try {
      final box = context.findRenderObject() as RenderBox;
      await SharePlus.instance.share(
        ShareParams(
          files: [
            XFile.fromData(
              utf8.encode(
                const JsonEncoder.withIndent('  ').convert(action.rules),
              ),
              mimeType: 'application/json',
            ),
          ],
          fileNameOverrides: ['${action.id}.rules.json'],
          subject: '${action.name}试验规则',
          sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
        ),
      );
    } catch (e) {
      if (mounted) setState(() => _error = '导出失败：$e');
    }
  }

  @override
  void dispose() {
    for (final controller in _controllers) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('现场调参'),
    content: SizedBox(
      width: 440,
      child: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('仅在内存中试验。应用会结束本组并重新采集参照；取消不改变参数。'),
              if (_fields.isEmpty)
                const Text('此动作没有面板支持的评价阈值；可导出完整规则 JSON 调整周期参数。'),
              for (var i = 0; i < _fields.length; i++)
                TextFormField(
                  controller: _controllers[i],
                  decoration: InputDecoration(labelText: _fields[i].$1),
                  keyboardType: TextInputType.numberWithOptions(
                    decimal: true,
                    signed: _allowsNegative(_fields[i].$2),
                  ),
                  validator: (text) {
                    final value = double.tryParse(text?.trim() ?? '');
                    if (value == null || !value.isFinite) return '请输入有限数';
                    return value < 0 && !_allowsNegative(_fields[i].$2)
                        ? '请输入有限的非负数'
                        : null;
                  },
                ),
              if (_error != null)
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      TextButton(onPressed: _exportRules, child: const Text('导出规则 JSON')),
      FilledButton(
        onPressed: () {
          final action = _candidate();
          if (action != null) Navigator.pop(context, action);
        },
        child: const Text('应用并重启评价'),
      ),
    ],
  );
}
