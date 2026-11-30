/// 远程应用配置，对齐工程文档 §11「配置热更新机制」的示例结构。
///
/// 本期仅本地使用 + 预留远程拉取（`/api/v1/config/actions`、`/api/v1/config/rules`）；
/// 解析向后兼容：缺字段一律回落到 [RemoteAppConfig.defaults] 中的默认值，
/// 保证旧版本客户端 / 旧配置不会因新字段缺失而崩溃。
class RemoteAppConfig {
  const RemoteAppConfig({
    this.version = '',
    this.rules = const RulesConfig(),
    this.prompts = const PromptsConfig(),
    this.actions = const {},
  });

  /// 内置默认配置：远程拉取失败或未拉取时使用，不阻塞用户。
  static const defaults = RemoteAppConfig();

  /// 配置版本号，如 "20251129.1"；空串表示本地内置。
  final String version;

  /// 判定规则阈值。
  final RulesConfig rules;

  /// Prompt 版本配置。
  final PromptsConfig prompts;

  /// 动作配置（动作 code → 配置）。
  final Map<String, ActionConfig> actions;

  factory RemoteAppConfig.fromJson(Map<String, Object?> json) {
    return RemoteAppConfig(
      version: json['version']?.toString() ?? defaults.version,
      rules: json['rules'] is Map
          ? RulesConfig.fromJson(Map<String, Object?>.from(json['rules'] as Map))
          : defaults.rules,
      prompts: json['prompts'] is Map
          ? PromptsConfig.fromJson(
              Map<String, Object?>.from(json['prompts'] as Map),
            )
          : defaults.prompts,
      actions: _parseActions(json['actions']),
    );
  }

  Map<String, Object?> toJson() {
    return {
      'version': version,
      'rules': rules.toJson(),
      'prompts': prompts.toJson(),
      'actions': {
        for (final entry in actions.entries) entry.key: entry.value.toJson(),
      },
    };
  }

  static Map<String, ActionConfig> _parseActions(Object? value) {
    if (value is! Map) return const {};
    return {
      for (final entry in value.entries)
        if (entry.value is Map)
          entry.key.toString(): ActionConfig.fromJson(
            Map<String, Object?>.from(entry.value as Map),
          ),
    };
  }
}

/// 判定规则阈值。默认值与工程文档 §11 示例一致。
class RulesConfig {
  const RulesConfig({
    this.forcePauseErrors = defaultForcePauseErrors,
    this.warningErrors = defaultWarningErrors,
    this.confidenceMin = 0.6,
    this.severeErrorNoCount = false,
    this.errorJoints,
  });

  /// 默认阈值（工程文档 §3.3/§11）：连续错误 6 次强制暂停。
  static const defaultForcePauseErrors = 6;

  /// 默认阈值：连续错误 4 次预警。
  static const defaultWarningErrors = 4;

  /// 连续错误达到该值时强制暂停。
  final int forcePauseErrors;

  /// 连续错误达到该值时口头警告。
  final int warningErrors;

  /// 姿态识别最低置信度，低于该值不计错误。
  final double confidenceMin;

  /// 严重错误是否不计数（只做纠正提示）。
  final bool severeErrorNoCount;

  /// 错误 → 关节映射，复盘高亮用；可空，后端未下发时为 null。
  final Map<String, List<String>>? errorJoints;

  factory RulesConfig.fromJson(Map<String, Object?> json) {
    const fallback = RulesConfig();
    return RulesConfig(
      forcePauseErrors: _asInt(
        _pick(json, const ['force_pause_errors', 'forcePauseErrors']),
        fallback: fallback.forcePauseErrors,
      ),
      warningErrors: _asInt(
        _pick(json, const ['warning_errors', 'warningErrors']),
        fallback: fallback.warningErrors,
      ),
      confidenceMin: _asDouble(
        _pick(json, const ['confidence_min', 'confidenceMin']),
        fallback: fallback.confidenceMin,
      ),
      severeErrorNoCount: _asBool(
        _pick(json, const ['severe_error_no_count', 'severeErrorNoCount']),
      ),
      errorJoints: _asJointMap(
        _pick(json, const ['error_joints', 'errorJoints']),
      ),
    );
  }

  Map<String, Object?> toJson() {
    return {
      'force_pause_errors': forcePauseErrors,
      'warning_errors': warningErrors,
      'confidence_min': confidenceMin,
      'severe_error_no_count': severeErrorNoCount,
      if (errorJoints != null) 'error_joints': errorJoints,
    };
  }
}

/// Prompt 版本配置。
class PromptsConfig {
  const PromptsConfig({this.realtimeVersion = 'v1.2'});

  /// 实时教练 Prompt 版本。
  final String realtimeVersion;

  factory PromptsConfig.fromJson(Map<String, Object?> json) {
    const fallback = PromptsConfig();
    final version = _pick(
      json,
      const ['realtime_version', 'realtimeVersion'],
    )?.toString();
    return PromptsConfig(
      realtimeVersion: version == null || version.isEmpty
          ? fallback.realtimeVersion
          : version,
    );
  }

  Map<String, Object?> toJson() {
    return {'realtime_version': realtimeVersion};
  }
}

/// 单个动作的展示配置。
class ActionConfig {
  const ActionConfig({
    this.demoVideo,
    this.keyPoints = const [],
    this.cameraGuide,
  });

  /// 示范视频地址。
  final String? demoVideo;

  /// 动作要点。
  final List<String> keyPoints;

  /// 摄像头机位引导。
  final String? cameraGuide;

  factory ActionConfig.fromJson(Map<String, Object?> json) {
    return ActionConfig(
      demoVideo: _asNullableString(
        _pick(json, const ['demo_video', 'demoVideo']),
      ),
      keyPoints: _asStringList(
        _pick(json, const ['key_points', 'keyPoints']),
      ),
      cameraGuide: _asNullableString(
        _pick(json, const ['camera_guide', 'cameraGuide']),
      ),
    );
  }

  Map<String, Object?> toJson() {
    return {
      'demo_video': demoVideo,
      'key_points': keyPoints,
      'camera_guide': cameraGuide,
    };
  }
}

Object? _pick(Map<String, Object?> json, List<String> keys) {
  for (final key in keys) {
    if (json[key] != null) return json[key];
  }
  return null;
}

String? _asNullableString(Object? value) {
  final text = value?.toString() ?? '';
  return text.isEmpty ? null : text;
}

int _asInt(Object? value, {int fallback = 0}) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? fallback;
}

double _asDouble(Object? value, {double fallback = 0}) {
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString() ?? '') ?? fallback;
}

bool _asBool(Object? value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  final text = value?.toString().toLowerCase();
  return text == 'true' || text == '1';
}

List<String> _asStringList(Object? value) {
  if (value is List) {
    return [
      for (final item in value)
        if (item != null && item.toString().isNotEmpty) item.toString(),
    ];
  }
  return const [];
}

/// 错误-关节映射容错：值不是数组时丢弃该条，整体缺失返回 null。
Map<String, List<String>>? _asJointMap(Object? value) {
  if (value is! Map) return null;
  final result = <String, List<String>>{};
  for (final entry in value.entries) {
    final joints = _asStringList(entry.value);
    if (joints.isNotEmpty) {
      result[entry.key.toString()] = joints;
    }
  }
  return result;
}