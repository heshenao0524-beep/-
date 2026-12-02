/// 今日训练计划，对应契约 `GET /api/v1/plan/today`。
///
/// **计划字段待后端确认**：契约目前只明确 suggested_weight / weight_range /
/// reason / note 四个字段，其余字段按现有训练页口径先行定义；
/// 解析同时兼容 snake_case 与 camelCase，缺失字段给合理默认值。
class TodayPlan {
  const TodayPlan({this.actions = const [], this.name});

  final String? name;

  /// 按计划顺序排列的动作列表。
  final List<PlannedAction> actions;

  factory TodayPlan.fromJson(Map<String, Object?> json) {
    return TodayPlan(
      actions: _parseActions(json['actions']),
      name: _asNullableString(
        json['plan_name'] ?? json['planName'] ?? json['name'],
      ),
    );
  }

  /// 后端直接返回数组时的入口。
  factory TodayPlan.fromList(List<Object?> items) {
    return TodayPlan(actions: _parseActions(items));
  }

  Map<String, Object?> toJson() {
    return {
      'plan_name': ?name,
      'actions': [for (final action in actions) action.toJson()],
    };
  }

  static List<PlannedAction> _parseActions(Object? value) {
    if (value is! List) return const [];
    return [
      for (final item in value)
        if (item is Map)
          PlannedAction.fromJson(Map<String, Object?>.from(item)),
    ];
  }
}

/// 计划中的单个动作。**字段待后端确认**，缺省值仅代表"未知"，不臆造训练量。
class PlannedAction {
  const PlannedAction({
    this.code = '',
    this.name = '',
    this.sets = 0,
    this.reps = 0,
    this.restSeconds = 0,
    this.suggestedWeight,
    this.weightRange,
    this.reason,
    this.note,
    this.demoVideo,
    this.keyPoints = const [],
    this.cameraGuide,
  });

  /// 动作编码，如 squat。
  final String code;

  /// 动作名称。
  final String name;

  /// 计划组数。
  final int sets;

  /// 每组次数。
  final int reps;

  /// 组间休息（秒）。
  final int restSeconds;

  /// 建议重量（kg），契约明确字段。
  final double? suggestedWeight;

  /// 建议重量区间描述，如 "20-25kg"，契约明确字段。
  final String? weightRange;

  /// 建议理由，契约明确字段。
  final String? reason;

  /// 附加提示，契约明确字段。
  final String? note;

  /// 示范视频地址。
  final String? demoVideo;

  /// 动作要点。
  final List<String> keyPoints;

  /// 摄像头机位引导。
  final String? cameraGuide;

  factory PlannedAction.fromJson(Map<String, Object?> json) {
    return PlannedAction(
      code: _pickString(json, const ['code', 'action_code', 'actionCode']),
      name: _pickString(json, const ['name', 'action_name', 'actionName']),
      sets: _asInt(_pick(json, const ['sets', 'planned_sets'])),
      reps: _asInt(_pick(json, const ['reps', 'planned_reps'])),
      restSeconds: _asInt(
        _pick(json, const ['rest_seconds', 'restSeconds', 'rest']),
      ),
      suggestedWeight: _asDouble(
        _pick(json, const ['suggested_weight', 'suggestedWeight']),
      ),
      weightRange: _asNullableString(
        _pick(json, const ['weight_range', 'weightRange']),
      ),
      reason: _asNullableString(json['reason']),
      note: _asNullableString(json['note']),
      demoVideo: _asNullableString(
        _pick(json, const ['demo_video', 'demoVideo']),
      ),
      keyPoints: _asStringList(_pick(json, const ['key_points', 'keyPoints'])),
      cameraGuide: _asNullableString(
        _pick(json, const ['camera_guide', 'cameraGuide']),
      ),
    );
  }

  Map<String, Object?> toJson() {
    return {
      'code': code,
      'name': name,
      'sets': sets,
      'reps': reps,
      'rest_seconds': restSeconds,
      'suggested_weight': suggestedWeight,
      'weight_range': weightRange,
      'reason': reason,
      'note': note,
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

String _pickString(Map<String, Object?> json, List<String> keys) {
  return _pick(json, keys)?.toString() ?? '';
}

String? _asNullableString(Object? value) {
  final text = value?.toString() ?? '';
  return text.isEmpty ? null : text;
}

int _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}

double? _asDouble(Object? value) {
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString() ?? '');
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
