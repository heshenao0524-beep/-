import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pec_fly_sdk/pec_fly_sdk.dart';

class FitnessAction {
  final Map<String, dynamic> action, profile, rules;
  const FitnessAction(this.action, this.profile, this.rules);
  String get id => action['action_id'] as String;
  String get name => action['name'] as String;
  FitnessAction copyWith({Map<String, dynamic>? rules}) =>
      FitnessAction(action, profile, rules ?? this.rules);
  Map<String, dynamic> toMessage() => {
    'action': action,
    'profile': profile,
    'rules': rules,
  };

  static const _actionDir = 'assets/fitness/actions';

  static Future<List<String>> _actionIds() async {
    final index = await _read('$_actionDir/index.json');
    if (index['schema_version'] != '1.0' || index['actions'] is! List) {
      throw const FormatException('不支持的动作列表格式');
    }
    final ids = index['actions'] as List;
    final pattern = RegExp(r'^[a-z0-9_]+$');
    if (ids.any((id) => id is! String || !pattern.hasMatch(id))) {
      throw const FormatException('动作 ID 无效');
    }
    return ids.cast<String>();
  }

  static Future<String?> idForExerciseCode(String code) async {
    final id = switch (code) {
      '001' || 'pec_fly' => 'pec_fly_handle',
      _ => code,
    };
    return (await _actionIds()).contains(id) ? id : null;
  }

  static Future<Map<String, dynamic>> _readAction(String id) async {
    final action = await _read('$_actionDir/$id.json');
    if (action['action_id'] != id) throw const FormatException('动作文件 ID 不一致');
    return action;
  }

  static Future<List<Map<String, dynamic>>> list() async => [
    for (final id in await _actionIds()) await _readAction(id),
  ];

  static Future<FitnessAction> load(String id, {bool assetOnly = false}) async {
    if (!(await _actionIds()).contains(id)) {
      throw ArgumentError.value(id, 'id', '未登记的动作');
    }
    final action = await _readAction(id);
    try {
      return await _load(action, assetOnly: assetOnly);
    } catch (_) {
      if (assetOnly) rethrow;
      // A parsed override can still fail SDK validation; retry the complete asset config.
      return _load(action, assetOnly: true);
    }
  }

  static Future<FitnessAction> _load(
    Map<String, dynamic> action, {
    required bool assetOnly,
  }) async {
    final id = action['action_id'] as String;
    final base = Uri.parse('$_actionDir/$id.json');
    String resolve(String field) {
      final value = action[field];
      if (value is! String) throw FormatException('缺少配置 $field');
      final resolved = base.resolve(value);
      if (resolved.hasScheme ||
          resolved.hasAuthority ||
          resolved.hasQuery ||
          resolved.hasFragment ||
          !resolved.path.startsWith('assets/fitness/')) {
        throw FormatException('配置路径越界: $field');
      }
      return resolved.path;
    }

    final profile = await _read(
      resolve('default_profile'),
      assetOnly: assetOnly,
    );
    final rules = await _read(
      resolve('rules_file'),
      assetOnly: assetOnly,
      overrideName: '$id.rules.json',
    );
    // Ignore the retired rule in old incline overrides without rewriting them.
    if (rules['rules'] case final Map entries
        when id == 'incline_chest_press') {
      entries.remove('elbow_rise');
    }
    PecFlySession.validateConfig({
      'action': action,
      'profile': profile,
      'rules': rules,
    });
    return FitnessAction(action, profile, rules);
  }

  static Future<String> _overrideDir() async =>
      '${(await getApplicationDocumentsDirectory()).path}/fitness_overrides';

  static Future<Map<String, dynamic>> _read(
    String path, {
    bool assetOnly = false,
    String? overrideName,
  }) async {
    // Only the rules file selected by a bundled action can use an external override.
    if (!assetOnly &&
        overrideName != null &&
        path == 'assets/fitness/rules/$overrideName') {
      try {
        final text = await File(
          '${await _overrideDir()}/$overrideName',
        ).readAsString();
        return jsonDecode(text.replaceFirst('\uFEFF', ''))
            as Map<String, dynamic>;
      } catch (_) {
        // Missing, unreadable or malformed overrides use the bundled asset.
      }
    }
    final text = await rootBundle.loadString(path);
    return jsonDecode(text.replaceFirst('\uFEFF', '')) as Map<String, dynamic>;
  }
}
