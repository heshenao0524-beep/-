/// 训练报告，对应契约 `GET /api/v1/reports` 与 `GET /api/v1/reports/{id}`。
///
/// **字段未完全契约化，待后端确认**：列表与详情共用本模型，
/// 解析对 snake_case / camelCase 与常见别名容错，缺失字段给默认值。
class TrainingReport {
  const TrainingReport({
    this.id = '',
    this.date = '',
    this.actions = const [],
    this.totalSets = 0,
    this.totalReps = 0,
    this.errorCount = 0,
    this.videoUrl,
    this.localVideoArchiveId,
    this.clientId,
    this.remoteSessionId,
    this.fromJournal = false,
    this.verified = false,
    this.endReason,
    this.setFacts = const [],
  });

  final String? clientId, remoteSessionId, endReason;
  final bool verified, fromJournal;
  final List<Map<String, dynamic>> setFacts;

  /// 报告 id。
  final String id;

  /// 训练日期（后端格式未定，原样保留字符串）。
  final String date;

  /// 各动作汇总。
  final List<ReportActionSummary> actions;

  /// 总组数。
  final int totalSets;

  /// 总次数。
  final int totalReps;

  /// 错误总数。
  final int errorCount;

  /// 训练视频地址，可空（未同意上传或后端未生成时为 null）。
  final String? videoUrl;

  /// 只从本机报告存储读取，不作为 API 字段。
  final String? localVideoArchiveId;

  factory TrainingReport.fromJson(
    Map<String, Object?> json, {
    String? localVideoArchiveId,
  }) {
    return TrainingReport(
      localVideoArchiveId: localVideoArchiveId,
      clientId: _asNullableString(json['client_session_id']),
      remoteSessionId: _asNullableString(json['session_id']),
      endReason: _asNullableString(json['end_reason']),
      setFacts: [
        if (json['set_facts'] is List)
          for (final e in json['set_facts'] as List)
            if (e is Map) Map<String, dynamic>.from(e),
      ],
      id: _pickString(json, const ['id', 'report_id', 'reportId']),
      date: _pickString(json, const [
        'started_at',
        'training_date',
        'trainingDate',
        'date',
        'createdAt',
      ]),
      actions: _parseActions(
        _pick(json, const ['actions', 'action_summaries', 'actionSummaries']),
      ),
      totalSets: _asInt(_pick(json, const ['total_sets', 'totalSets', 'sets'])),
      totalReps: _asInt(_pick(json, const ['total_reps', 'totalReps', 'reps'])),
      errorCount: _asInt(
        _pick(json, const [
          'error_count',
          'errorCount',
          'total_errors',
          'totalErrors',
        ]),
      ),
      videoUrl: _asNullableString(_pick(json, const ['video_url', 'videoUrl'])),
    );
  }

  Map<String, Object?> toJson() {
    return {
      'id': id,
      'date': date,
      'actions': [for (final action in actions) action.toJson()],
      'total_sets': totalSets,
      'total_reps': totalReps,
      'error_count': errorCount,
      'video_url': videoUrl,
    };
  }

  static List<ReportActionSummary> _parseActions(Object? value) {
    if (value is! List) return const [];
    return [
      for (final item in value)
        if (item is Map)
          ReportActionSummary.fromJson(Map<String, Object?>.from(item)),
    ];
  }
}

/// 报告中单个动作的汇总。**字段待后端确认**。
class ReportActionSummary {
  const ReportActionSummary({
    this.code = '',
    this.name = '',
    this.sets = 0,
    this.reps = 0,
    this.errors = 0,
  });

  /// 动作编码。
  final String code;

  /// 动作名称。
  final String name;

  /// 完成组数。
  final int sets;

  /// 完成次数。
  final int reps;

  /// 该动作的错误次数。
  final int errors;

  factory ReportActionSummary.fromJson(Map<String, Object?> json) {
    return ReportActionSummary(
      code: _pickString(json, const ['code', 'action_code', 'actionCode']),
      name: _pickString(json, const ['name', 'action_name', 'actionName']),
      sets: _asInt(json['sets']),
      reps: _asInt(json['reps']),
      errors: _asInt(
        _pick(json, const ['errors', 'error_count', 'errorCount']),
      ),
    );
  }

  Map<String, Object?> toJson() {
    return {
      'code': code,
      'name': name,
      'sets': sets,
      'reps': reps,
      'errors': errors,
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
