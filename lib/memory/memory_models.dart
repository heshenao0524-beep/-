/// 解析服务端或本地存的时间，统一转成本地时间，这样“今天/昨天”按用户所在时区算。
DateTime? _parseTime(Object? raw) => DateTime.tryParse('$raw')?.toLocal();

/// 记忆的来源入口。三个入口共用同一份记忆。
enum MemorySource { training, chat, call }

/// 删除记录。用户删掉一条记忆后留下它，合并时用来在另一端也删掉，
/// 否则对方那份会把它“复活”。
class Tombstone {
  const Tombstone({
    required this.kind,
    required this.text,
    required this.deletedAt,
  });

  /// 'preference' 或 'body'。
  final String kind;
  final String text;
  final DateTime deletedAt;

  Map<String, Object?> toJson() => {
    'kind': kind,
    'text': text,
    'at': deletedAt.toUtc().toIso8601String(),
  };

  static Tombstone? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final kind = '${raw['kind'] ?? ''}';
    final text = '${raw['text'] ?? ''}'.trim();
    final at = _parseTime(raw['at']);
    if (kind.isEmpty || text.isEmpty || at == null) return null;
    return Tombstone(kind: kind, text: text, deletedAt: at);
  }
}

/// 一条带时间的记忆。
class MemoryNote {
  const MemoryNote({required this.text, required this.at, this.source});

  final String text;
  final DateTime at;
  final MemorySource? source;

  Map<String, Object?> toJson() => {
    'text': text,
    'at': at.toUtc().toIso8601String(),
    if (source != null) 'source': source!.name,
  };

  static MemoryNote? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final text = '${raw['text'] ?? ''}'.trim();
    final at = _parseTime(raw['at']);
    if (text.isEmpty || at == null) return null;
    final name = raw['source']?.toString();
    MemorySource? source;
    for (final s in MemorySource.values) {
      if (s.name == name) source = s;
    }
    return MemoryNote(text: text, at: at, source: source);
  }
}

/// 一个动作某一组的历史记录。
class SetHistory {
  const SetHistory({
    required this.date,
    required this.exerciseCode,
    required this.exerciseName,
    required this.setIndex,
    required this.reps,
    required this.targetReps,
    this.weightKg,
    this.mainError,
    this.errorCount = 0,
    this.stoppedEarly = false,
    this.errors = const {},
    this.disputed = const [],
  });

  final DateTime date;
  final String exerciseCode;
  final String exerciseName;
  final int setIndex;
  final int reps;
  final int targetReps;
  final double? weightKg;

  /// 本组出现最多的问题，没有则为 null。
  final String? mainError;
  final int errorCount;
  final bool stoppedEarly;

  /// 这一组出现的**全部**问题：问题 -> 出现了几次。成长档案靠它看出改好了没有。
  /// 旧数据没有这个字段，只有 [mainError]。
  final Map<String, int> errors;

  /// 这一组里他说“没有这个问题”的提醒。
  final List<String> disputed;

  /// 这一组有哪些问题。旧数据退回 [mainError]。
  Set<String> get problems =>
      errors.isNotEmpty ? errors.keys.toSet() : {?mainError};

  Map<String, Object?> toJson() => {
    'date': date.toUtc().toIso8601String(),
    'code': exerciseCode,
    'name': exerciseName,
    'set': setIndex,
    'reps': reps,
    'target': targetReps,
    if (weightKg != null) 'kg': weightKg,
    if (mainError != null) 'error': mainError,
    'errors': errorCount,
    if (stoppedEarly) 'early': true,
    if (errors.isNotEmpty) 'all': errors,
    if (disputed.isNotEmpty) 'disputed': disputed,
  };

  static SetHistory? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final date = _parseTime(raw['date']);
    final code = '${raw['code'] ?? ''}';
    if (date == null || code.isEmpty) return null;
    return SetHistory(
      date: date,
      exerciseCode: code,
      exerciseName: '${raw['name'] ?? code}',
      setIndex: (raw['set'] as num?)?.toInt() ?? 1,
      reps: (raw['reps'] as num?)?.toInt() ?? 0,
      targetReps: (raw['target'] as num?)?.toInt() ?? 0,
      weightKg: (raw['kg'] as num?)?.toDouble(),
      mainError: raw['error']?.toString(),
      errorCount: (raw['errors'] as num?)?.toInt() ?? 0,
      stoppedEarly: raw['early'] == true,
      errors: {
        if (raw['all'] is Map)
          for (final e in (raw['all'] as Map).entries)
            if (e.value is num) '${e.key}': (e.value as num).toInt(),
      },
      disputed: [
        if (raw['disputed'] is List)
          for (final d in raw['disputed'] as List) '$d',
      ],
    );
  }
}

/// 一次训练、对话或通话结束后的一句话摘要。
class SessionSummary {
  const SessionSummary({
    required this.text,
    required this.at,
    required this.source,
  });

  final String text;
  final DateTime at;
  final MemorySource source;

  Map<String, Object?> toJson() => {
    'text': text,
    'at': at.toUtc().toIso8601String(),
    'source': source.name,
  };

  static SessionSummary? fromJson(Object? raw) {
    final n = MemoryNote.fromJson(raw);
    if (n == null) return null;
    return SessionSummary(
      text: n.text,
      at: n.at,
      source: n.source ?? MemorySource.training,
    );
  }
}

/// 一个用户的全部记忆。由存储层读写，由快照构建器压缩后交给教练。
class UserMemory {
  const UserMemory({
    this.preferences = const [],
    this.bodyStatus = const [],
    this.summaries = const [],
    this.history = const [],
    this.firstTimeDone = false,
    this.enabled = true,
    this.enabledAt,
    this.tombstones = const [],
    this.clearedAt,
  });

  /// 记忆开关。默认开启；关闭后不再保存新内容，也不再交给教练使用。
  /// 已有内容不会被删除，重新开启后继续可用。
  final bool enabled;

  /// 开关最后一次被改动的时间。同步时以较新的为准。从没改过为 null。
  final DateTime? enabledAt;

  /// 用户删除过的条目，同步时用来在另一端也删除。
  final List<Tombstone> tombstones;

  /// 用户点“清除全部记忆”的时间。摘要和每组历史没有逐条墓碑，用这个时间一刀切：
  /// 早于它的摘要和历史视为已清除，同步时不会从另一端回来。
  final DateTime? clearedAt;

  /// 教练偏好，如“组中少说点”。
  final List<MemoryNote> preferences;

  /// 身体近况，如“最近膝盖不舒服”。
  final List<MemoryNote> bodyStatus;

  /// 最近的摘要，新的在后。
  final List<SessionSummary> summaries;

  /// 每组历史，新的在后。
  final List<SetHistory> history;

  /// 是否已经带用户过过一遍首次引导。
  final bool firstTimeDone;

  UserMemory copyWith({
    List<MemoryNote>? preferences,
    List<MemoryNote>? bodyStatus,
    List<SessionSummary>? summaries,
    List<SetHistory>? history,
    bool? firstTimeDone,
    bool? enabled,
    DateTime? enabledAt,
    List<Tombstone>? tombstones,
    DateTime? clearedAt,
  }) => UserMemory(
    preferences: preferences ?? this.preferences,
    bodyStatus: bodyStatus ?? this.bodyStatus,
    summaries: summaries ?? this.summaries,
    history: history ?? this.history,
    firstTimeDone: firstTimeDone ?? this.firstTimeDone,
    enabled: enabled ?? this.enabled,
    enabledAt: enabledAt ?? this.enabledAt,
    tombstones: tombstones ?? this.tombstones,
    clearedAt: clearedAt ?? this.clearedAt,
  );

  Map<String, Object?> toJson() => {
    'v': 1,
    'preferences': [for (final n in preferences) n.toJson()],
    'bodyStatus': [for (final n in bodyStatus) n.toJson()],
    'summaries': [for (final s in summaries) s.toJson()],
    'history': [for (final h in history) h.toJson()],
    'firstTimeDone': firstTimeDone,
    'enabled': enabled,
    if (enabledAt != null) 'enabledAt': enabledAt!.toUtc().toIso8601String(),
    'tombstones': [for (final t in tombstones) t.toJson()],
    if (clearedAt != null) 'clearedAt': clearedAt!.toUtc().toIso8601String(),
  };

  static UserMemory fromJson(Object? raw) {
    if (raw is! Map) return const UserMemory();
    List<T> list<T>(String key, T? Function(Object?) parse) {
      final v = raw[key];
      if (v is! List) return <T>[];
      return [
        for (final e in v)
          if (parse(e) != null) parse(e)!,
      ];
    }

    return UserMemory(
      preferences: list('preferences', MemoryNote.fromJson),
      bodyStatus: list('bodyStatus', MemoryNote.fromJson),
      summaries: list('summaries', SessionSummary.fromJson),
      history: list('history', SetHistory.fromJson),
      firstTimeDone: raw['firstTimeDone'] == true,
      // 旧数据和缺字段都按默认开启。
      enabled: raw['enabled'] != false,
      enabledAt: _parseTime(raw['enabledAt']),
      tombstones: list('tombstones', Tombstone.fromJson),
      clearedAt: _parseTime(raw['clearedAt']),
    );
  }
}
