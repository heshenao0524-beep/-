/// 解析服务端或本地存的时间，统一转成本地时间，这样“今天/昨天”按用户所在时区算。
DateTime? _parseTime(Object? raw) => DateTime.tryParse('$raw')?.toLocal();

/// 两条记忆文字是否算同一条（偏好、近况、墓碑共用这一条规则）。
///
/// 先规范化（去首尾空白、合并连续空白、转小写）：相等就是同一条；否则只有互相
/// 包含、且较短的那条至少 4 个字并占较长的 70% 以上才算，避免“膝盖”这种短词
/// 把“膝盖不舒服，不能深蹲”之类的长条目当成重复或一并删掉。
bool memoryTextSimilar(String a, String b) {
  final x = _normalizeMemoryText(a), y = _normalizeMemoryText(b);
  if (x == y) return true;
  final short = x.runes.length <= y.runes.length ? x : y;
  final long = identical(short, x) ? y : x;
  final sl = short.runes.length, ll = long.runes.length;
  if (sl < 4 || sl < ll * 0.7) return false;
  return long.contains(short);
}

String _normalizeMemoryText(String t) =>
    t.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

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
    this.factId,
    this.weightKg,
    this.mainError,
    this.errorCount = 0,
    this.stoppedEarly = false,
    this.errors = const {},
    this.disputed = const [],
  });

  final String? factId;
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
    'fact_id': ?factId,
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
      factId: raw['fact_id'] as String?,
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

/// 一个动作在一个月里被压缩掉的组的统计。
///
/// 每组明细超过上限（`MemoryLimits.maxHistory`）时，最旧的明细不再直接丢掉，
/// 折进这里：每个动作每个月一条，只留合计，让教练还能说出“半年前到现在”。
class MonthlyStat {
  const MonthlyStat({
    required this.exerciseCode,
    required this.exerciseName,
    required this.month,
    this.sets = 0,
    this.reps = 0,
    this.minKg,
    this.maxKg,
    this.problems = const {},
    this.cleanSets = 0,
    this.stoppedEarlySets = 0,
  });

  final String exerciseCode;
  final String exerciseName;

  /// 'yyyy-MM'，按本地时间。
  final String month;
  final int sets;

  /// 总次数。
  final int reps;

  /// 有重量的组里的最小、最大重量；没有一组带重量为 null。
  final double? minKg;
  final double? maxKg;

  /// 问题 -> 出现过的组数。
  final Map<String, int> problems;

  /// 全程没问题的组数（和成长档案口径一致：没有问题且做了至少一次）。
  final int cleanSets;
  final int stoppedEarlySets;

  /// 'yyyy-MM'，按本地时间。
  static String monthOf(DateTime t) {
    final l = t.toLocal();
    return '${l.year.toString().padLeft(4, '0')}-${l.month.toString().padLeft(2, '0')}';
  }

  /// 这个月最后一刻之后的第一刻（下个月 1 日 0 点，本地时间）。
  /// 月份格式不对返回 null。
  static DateTime? endOf(String month) {
    final m = RegExp(r'^(\d{4})-(\d{2})$').firstMatch(month);
    if (m == null) return null;
    return DateTime(int.parse(m.group(1)!), int.parse(m.group(2)!) + 1);
  }

  MonthlyStat _add(SetHistory h) {
    final kg = h.weightKg;
    final p = h.problems;
    final merged = {...problems};
    for (final e in p) {
      merged[e] = (merged[e] ?? 0) + 1;
    }
    return MonthlyStat(
      exerciseCode: exerciseCode,
      exerciseName: h.exerciseName, // 用较新的名字
      month: month,
      sets: sets + 1,
      reps: reps + h.reps,
      minKg: kg == null ? minKg : (minKg == null || kg < minKg! ? kg : minKg),
      maxKg: kg == null ? maxKg : (maxKg == null || kg > maxKg! ? kg : maxKg),
      problems: merged,
      cleanSets: cleanSets + (p.isEmpty && h.reps > 0 ? 1 : 0),
      stoppedEarlySets: stoppedEarlySets + (h.stoppedEarly ? 1 : 0),
    );
  }

  /// 把被挤出明细的 [dropped]（旧的在前）折进 [existing]：同动作同月份累加，
  /// 没有就新建。返回按月份、动作代码排序并封顶后的新列表，不改传入的列表。
  static List<MonthlyStat> fold(
    List<MonthlyStat> existing,
    Iterable<SetHistory> dropped, {
    int maxMonths = 36,
    int maxEntries = 400,
  }) {
    final byKey = <String, MonthlyStat>{for (final s in existing) s.key: s};
    for (final h in dropped) {
      final month = monthOf(h.date);
      final k = '${h.exerciseCode}|$month';
      final cur =
          byKey[k] ??
          MonthlyStat(
            exerciseCode: h.exerciseCode,
            exerciseName: h.exerciseName,
            month: month,
          );
      byKey[k] = cur._add(h);
    }
    return trim(byKey.values, maxMonths: maxMonths, maxEntries: maxEntries);
  }

  /// 去重键。
  String get key => '$exerciseCode|$month';

  /// 排序（旧的在前），丢掉比最新月份早 [maxMonths] 个月以上的，
  /// 再把总条数封顶在 [maxEntries]（丢最旧的）。
  static List<MonthlyStat> trim(
    Iterable<MonthlyStat> stats, {
    int maxMonths = 36,
    int maxEntries = 400,
  }) {
    final all = stats.toList()
      ..sort((a, b) {
        final c = a.month.compareTo(b.month);
        return c != 0 ? c : a.exerciseCode.compareTo(b.exerciseCode);
      });
    if (all.isEmpty) return all;
    var out = all;
    final newest = _monthIndex(all.last.month);
    if (newest != null) {
      out = [
        for (final s in all)
          if ((_monthIndex(s.month) ?? newest) > newest - maxMonths) s,
      ];
    }
    return out.length <= maxEntries
        ? out
        : out.sublist(out.length - maxEntries);
  }

  static int? _monthIndex(String month) {
    final m = RegExp(r'^(\d{4})-(\d{2})$').firstMatch(month);
    if (m == null) return null;
    return int.parse(m.group(1)!) * 12 + int.parse(m.group(2)!);
  }

  Map<String, Object?> toJson() => {
    'code': exerciseCode,
    'name': exerciseName,
    'month': month,
    'sets': sets,
    'reps': reps,
    if (minKg != null) 'minKg': minKg,
    if (maxKg != null) 'maxKg': maxKg,
    if (problems.isNotEmpty) 'problems': problems,
    'clean': cleanSets,
    'early': stoppedEarlySets,
  };

  static MonthlyStat? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final code = '${raw['code'] ?? ''}';
    final month = '${raw['month'] ?? ''}';
    if (code.isEmpty || _monthIndex(month) == null) return null;
    return MonthlyStat(
      exerciseCode: code,
      exerciseName: '${raw['name'] ?? code}',
      month: month,
      sets: (raw['sets'] as num?)?.toInt() ?? 0,
      reps: (raw['reps'] as num?)?.toInt() ?? 0,
      minKg: (raw['minKg'] as num?)?.toDouble(),
      maxKg: (raw['maxKg'] as num?)?.toDouble(),
      problems: {
        if (raw['problems'] is Map)
          for (final e in (raw['problems'] as Map).entries)
            if (e.value is num) '${e.key}': (e.value as num).toInt(),
      },
      cleanSets: (raw['clean'] as num?)?.toInt() ?? 0,
      stoppedEarlySets: (raw['early'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 一次训练、对话或通话结束后的一句话摘要。
class SessionSummary {
  const SessionSummary({
    this.trainingId,
    required this.text,
    required this.at,
    required this.source,
  });

  final String? trainingId;
  final String text;
  final DateTime at;
  final MemorySource source;

  Map<String, Object?> toJson() => {
    'text': text,
    'at': at.toUtc().toIso8601String(),
    'source': source.name,
    'training_id': ?trainingId,
  };

  static SessionSummary? fromJson(Object? raw) {
    final n = MemoryNote.fromJson(raw);
    if (n == null) return null;
    return SessionSummary(
      trainingId: raw is Map ? raw['training_id'] as String? : null,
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
    this.monthly = const [],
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

  /// 被挤出明细的旧记录，按“动作 + 月份”压缩成统计，旧的在前。
  final List<MonthlyStat> monthly;

  /// 是否已经带用户过过一遍首次引导。
  final bool firstTimeDone;

  UserMemory copyWith({
    List<MemoryNote>? preferences,
    List<MemoryNote>? bodyStatus,
    List<SessionSummary>? summaries,
    List<SetHistory>? history,
    List<MonthlyStat>? monthly,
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
    monthly: monthly ?? this.monthly,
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
    if (monthly.isNotEmpty) 'monthly': [for (final m in monthly) m.toJson()],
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
      monthly: list('monthly', MonthlyStat.fromJson),
      firstTimeDone: raw['firstTimeDone'] == true,
      // 旧数据和缺字段都按默认开启。
      enabled: raw['enabled'] != false,
      enabledAt: _parseTime(raw['enabledAt']),
      tombstones: list('tombstones', Tombstone.fromJson),
      clearedAt: _parseTime(raw['clearedAt']),
    );
  }
}
