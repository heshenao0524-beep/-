import 'dart:convert';

/// 一组观察点位：[start] 与 [end] 按下标成对出现，两边都至少有一个点位。
class PointGroup {
  const PointGroup(this.start, this.end);

  final List<String> start;
  final List<String> end;
}

/// 动作规则实体，对应表 exercise_rule。
class ExerciseRule {
  const ExerciseRule({
    this.id,
    required this.exerciseId,
    required this.dim,
    required this.name,
    this.startPoint,
    this.endPoint,
    this.axis,
    this.stat = 'max',
    this.minValue,
    this.maxValue,
    this.unit = 'ratio',
    this.feedback,
    this.enabled = true,
    this.ready = false,
    this.params,
  });

  final int? id;
  final int exerciseId;
  final String dim; // distance / angle / posture / speed
  final String name; // 后台显示名，如 打开幅度
  final String?
  startPoint; // 启始观察点位组，JSON 二维数组，如 [["l_wrist","r_wrist"],["l_elbow"]]
  final String? endPoint; // 结束观察点位组，格式同上，组数与 startPoint 相同
  final String? axis; // X=水平 / Y=垂直；直线距离、角度、时长为 null
  final String stat; // min / max / mean / duration / cycle
  final double? minValue; // 下限，null=不限
  final double? maxValue; // 上限，null=不限
  final String unit; // ratio / deg / sec
  final String? feedback;
  final bool enabled;
  final bool ready; // 阈值是否已验证
  final Map<String, Object?>? params; // 长尾参数

  static const dims = ['distance', 'angle', 'posture', 'speed'];

  /// 按下标把启始/结束观察点位配成组；解析失败或为空返回空列表。
  List<PointGroup> get pointGroups {
    final starts = _parseGroups(startPoint);
    final ends = _parseGroups(endPoint);
    final size = starts.length < ends.length ? starts.length : ends.length;
    return [for (var i = 0; i < size; i++) PointGroup(starts[i], ends[i])];
  }

  static List<List<String>> _parseGroups(String? v) {
    if (v == null || v.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(v);
      if (decoded is List) {
        return [
          for (final g in decoded)
            if (g is List)
              [for (final p in g) p.toString()]
            else
              [g.toString()],
        ];
      }
    } on FormatException {
      // 兼容旧格式：英文逗号分隔视为一组
    }
    return [
      v.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList(),
    ];
  }

  factory ExerciseRule.fromJson(Map<String, Object?> json) {
    return ExerciseRule(
      id: int.tryParse('${json['id']}'),
      exerciseId: int.tryParse('${json['exerciseId']}') ?? 0,
      dim: json['dim']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      startPoint: json['startPoint']?.toString(),
      endPoint: json['endPoint']?.toString(),
      axis: json['axis']?.toString(),
      stat: json['stat']?.toString() ?? 'max',
      minValue: _toDouble(json['minValue']),
      maxValue: _toDouble(json['maxValue']),
      unit: json['unit']?.toString() ?? 'ratio',
      feedback: json['feedback']?.toString(),
      enabled: _toBool(json['enabled'], fallback: true),
      ready: _toBool(json['ready']),
      params: _toParams(json['params']),
    );
  }

  Map<String, Object?> toJson() => {
    if (id != null) 'id': id,
    'exerciseId': exerciseId,
    'dim': dim,
    'name': name,
    'startPoint': startPoint,
    'endPoint': endPoint,
    'axis': axis,
    'stat': stat,
    'minValue': minValue,
    'maxValue': maxValue,
    'unit': unit,
    'feedback': feedback,
    'enabled': enabled ? 1 : 0,
    'ready': ready ? 1 : 0,
    //
    'params': params == null ? null : jsonEncode(params),
  };

  static double? _toDouble(Object? v) =>
      v == null ? null : double.tryParse(v.toString());

  static bool _toBool(Object? v, {bool fallback = false}) {
    if (v == null) return fallback;
    if (v is bool) return v;
    return v.toString() == '1' || v.toString() == 'true';
  }

  static Map<String, Object?>? _toParams(Object? v) {
    if (v is Map) return Map<String, Object?>.from(v);
    if (v is String && v.isNotEmpty) {
      final decoded = jsonDecode(v);
      if (decoded is Map) return Map<String, Object?>.from(decoded);
    }
    return null;
  }
}
