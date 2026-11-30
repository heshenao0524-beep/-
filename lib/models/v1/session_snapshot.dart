/// 训练会话快照，对应契约 `POST /api/v1/session/snapshot` 与
/// `GET /api/v1/session/recover`，用于断线 / 杀进程后恢复训练进度。
///
/// 字段与后端契约一一对应（snake_case），固定不得增删。
class SessionSnapshot {
  const SessionSnapshot({
    this.sessionId = '',
    this.currentActionIndex = 0,
    this.currentSet = 0,
    this.currentRep = 0,
    this.consecutiveErrors = 0,
    this.actualWeights = const {},
    this.status = '',
  });

  /// 会话 id。
  final String sessionId;

  /// 当前动作在计划中的下标。
  final int currentActionIndex;

  /// 当前组号。
  final int currentSet;

  /// 当前次数。
  final int currentRep;

  /// 连续错误计数（用于警告 / 强制暂停规则）。
  final int consecutiveErrors;

  /// 各动作实际使用的重量（动作 code → kg）。
  final Map<String, double> actualWeights;

  /// 会话状态，取值以后端契约为准。
  final String status;

  factory SessionSnapshot.fromJson(Map<String, Object?> json) {
    return SessionSnapshot(
      sessionId: json['session_id']?.toString() ?? '',
      currentActionIndex: _asInt(json['current_action_index']),
      currentSet: _asInt(json['current_set']),
      currentRep: _asInt(json['current_rep']),
      consecutiveErrors: _asInt(json['consecutive_errors']),
      actualWeights: _asWeightMap(json['actual_weights']),
      status: json['status']?.toString() ?? '',
    );
  }

  /// 上报 / 本地持久化用，只包含契约字段。
  Map<String, Object?> toJson() {
    return {
      'session_id': sessionId,
      'current_action_index': currentActionIndex,
      'current_set': currentSet,
      'current_rep': currentRep,
      'consecutive_errors': consecutiveErrors,
      'actual_weights': actualWeights,
      'status': status,
    };
  }
}

int _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}

/// 重量表容错：只保留能解析成数字的条目，其余丢弃。
Map<String, double> _asWeightMap(Object? value) {
  if (value is! Map) return const {};
  final result = <String, double>{};
  for (final entry in value.entries) {
    final weight = entry.value;
    final parsed = weight is num
        ? weight.toDouble()
        : double.tryParse(weight?.toString() ?? '');
    if (parsed != null) {
      result[entry.key.toString()] = parsed;
    }
  }
  return result;
}