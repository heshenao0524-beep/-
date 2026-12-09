import 'dart:convert';

import '../app/app_session.dart';
import '../memory/memory_service.dart';
import '../memory/memory_store.dart';
import '../memory/prefs_key_value_store.dart';
import '../memory/synced_memory_store.dart';

/// 生理期所处阶段，用于分阶段运动照顾与对话页问候文案适配。
enum PeriodStage {
  /// 第 1~2 天：初期易疲惫腹坠，高关怀、主动减量或支持改期。
  early,

  /// 第 3~5 天：平稳期，适度中低强度上肢活动，均匀呼吸不憋气。
  mid,

  /// 第 6~7 天：尾声期，按体感柔和恢复。
  late,

  /// 刚结束 1~2 天（或自动进入第 8~9 天恢复窗口）：状态回升，循序渐进找回节奏。
  justEnded,
}

/// 单条本机优先的经期记录（按账号隔离，不污染后端契约字段）。
class PeriodRecord {
  const PeriodRecord({
    required this.startDate,
    required this.updatedAt,
    this.endDate,
    this.note,
  });

  /// 本地自然日 `yyyy-MM-dd`。
  final String startDate;

  /// 已标记结束时的本地自然日 `yyyy-MM-dd`；仍在经期中为 `null`。
  final String? endDate;

  /// 可选症状备注（如“痛经、腰酸”），不超过 24 字。
  final String? note;

  final DateTime updatedAt;

  Map<String, Object?> toJson() => {
    'start_date': startDate,
    if (endDate != null) 'end_date': endDate,
    if (note != null && note!.isNotEmpty) 'note': note,
    'updated_at': updatedAt.toUtc().toIso8601String(),
  };

  static PeriodRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final startDate = '${raw['start_date'] ?? ''}'.trim();
    final updatedAt = DateTime.tryParse('${raw['updated_at'] ?? ''}')?.toLocal();
    if (startDate.isEmpty || _parseDay(startDate) == null || updatedAt == null) {
      return null;
    }
    final rawEnd = '${raw['end_date'] ?? ''}'.trim();
    final endDate = rawEnd.isNotEmpty && _parseDay(rawEnd) != null
        ? rawEnd
        : null;
    final rawNote = '${raw['note'] ?? ''}'.trim();
    return PeriodRecord(
      startDate: startDate,
      endDate: endDate,
      note: rawNote.isEmpty ? null : rawNote,
      updatedAt: updatedAt,
    );
  }
}

/// 推算出的当日经期状态摘要。
class PeriodStatusSummary {
  const PeriodStatusSummary({
    required this.stage,
    required this.dayIndex,
    required this.badgeLabel,
    required this.promptSummary,
    this.note,
  });

  final PeriodStage stage;

  /// 在经期中为第几天（1 起）；刚结束恢复期为结束后的第几天（1 起）。
  final int dayIndex;

  /// 页面徽标或简短展示文案（如“经期第 2 天”“经期刚结束”）。
  final String badgeLabel;

  /// 注入教练提示词 `{period_status}` 的分阶段运动照顾事实。
  final String promptSummary;

  final String? note;

  bool get isActive => stage != PeriodStage.justEnded;
}

DateTime? _parseDay(String key) {
  final parts = key.split('-');
  if (parts.length != 3) return null;
  final y = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  final d = int.tryParse(parts[2]);
  if (y == null || m == null || d == null) return null;
  return DateTime(y, m, d);
}

/// 女性生理期（大姨妈）本机记录仓。
///
/// - 按账号隔离存储（`lina.period_record.v1.<userId>`）；
/// - 惰性初始化 `PrefsKeyValueStore`，纯 Dart 单测不触发平台通道；
/// - 自动推算经期第几天与刚结束恢复窗口，超过 9 天未手动点结束时自动回归常态，
///   避免忘记点结束导致教练一直误判在经期。
class PeriodRecordStore {
  PeriodRecordStore({KeyValueStore? store, DateTime Function()? clock})
    : _backingStore = store,
      _clock = clock ?? DateTime.now;

  /// 与 [MemoryService] 共用同一底层键值存储（生产为 SharedPreferences，测试为内存库），
  /// 避免组件测试在 FakeAsync 下触发未桩化的平台通道，同时天然保证三端读写同源。
  factory PeriodRecordStore.forMemory(
    MemoryService memory, {
    PeriodRecordStore? override,
    DateTime Function()? clock,
  }) {
    if (override != null) return override;
    if (_testStore != null) return PeriodRecordStore(clock: clock);
    final s = memory.store;
    if (s is LocalMemoryStore) {
      return PeriodRecordStore(store: s.kv, clock: clock);
    }
    if (s is SyncedMemoryStore) {
      return PeriodRecordStore(clock: clock);
    }
    return PeriodRecordStore(store: MemoryKeyValueStore(), clock: clock);
  }

  static KeyValueStore? _testStore;
  static void useStoreForTesting(KeyValueStore? store) => _testStore = store;

  KeyValueStore? _backingStore;
  final DateTime Function() _clock;

  KeyValueStore get _kv =>
      _testStore ?? (_backingStore ??= PrefsKeyValueStore());

  static const _maxNoteChars = 24;

  static String _resolveOwner(String userId) {
    final trimmed = userId.trim();
    if (trimmed.isNotEmpty) return trimmed;
    return (AppSession.current?.id ?? '').trim();
  }

  static String _key(String owner) => 'lina.period_record.v1.$owner';

  static String dayKey(DateTime d) {
    final local = d.toLocal();
    return '${local.year}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
  }

  static DateTime _midnight(DateTime d) {
    final local = d.toLocal();
    return DateTime(local.year, local.month, local.day);
  }

  static String? _cleanNote(String? raw) {
    var clean = (raw ?? '').trim();
    if (clean.isEmpty) return null;
    if (clean.runes.length > _maxNoteChars) {
      clean = String.fromCharCodes(clean.runes.take(_maxNoteChars));
    }
    return clean;
  }

  /// 记录经期开始（或正在经期的第 [dayIndex] 天，默认第 1 天）。
  Future<PeriodStatusSummary> markStart({
    required String userId,
    int dayIndex = 1,
    String? note,
    DateTime? now,
  }) async {
    final owner = _resolveOwner(userId);
    final current = now ?? _clock();
    final safeDay = dayIndex.clamp(1, 7);
    final start = _midnight(current).subtract(Duration(days: safeDay - 1));
    final cleanNote = _cleanNote(note);
    final existing = await readRecord(owner);
    final mergedNote =
        cleanNote ??
        (existing != null &&
                existing.endDate == null &&
                existing.startDate == dayKey(start)
            ? existing.note
            : null);
    final rec = PeriodRecord(
      startDate: dayKey(start),
      note: mergedNote,
      updatedAt: current,
    );
    if (owner.isNotEmpty) {
      await _kv.write(_key(owner), jsonEncode(rec.toJson()));
    }
    return evaluate(rec, now: current)!;
  }

  /// 记录经期已结束。若之前没有开始记录，也记下一条当天结束的恢复窗口。
  Future<PeriodStatusSummary> markEnd({
    required String userId,
    DateTime? now,
  }) async {
    final owner = _resolveOwner(userId);
    final current = now ?? _clock();
    final today = _midnight(current);
    final todayStr = dayKey(today);
    final existing = await readRecord(owner);
    final startStr = existing != null &&
            !today.isBefore(_parseDay(existing.startDate) ?? today)
        ? existing.startDate
        : dayKey(today.subtract(const Duration(days: 4)));
    final rec = PeriodRecord(
      startDate: startStr,
      endDate: todayStr,
      updatedAt: current,
    );
    if (owner.isNotEmpty) {
      await _kv.write(_key(owner), jsonEncode(rec.toJson()));
    }
    return evaluate(rec, now: current)!;
  }

  /// 清空当前经期记录（误触撤销用）。
  Future<void> clear(String userId) async {
    final owner = _resolveOwner(userId);
    if (owner.isEmpty) return;
    await _kv.delete(_key(owner));
  }

  Future<PeriodRecord?> readRecord(String userId) async {
    final owner = _resolveOwner(userId);
    if (owner.isEmpty) return null;
    try {
      final raw = await _kv.read(_key(owner));
      if (raw == null || raw.isEmpty) return null;
      return PeriodRecord.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  /// 读取当日经期状态摘要；不在经期或恢复窗口外返回 `null`。
  Future<PeriodStatusSummary?> readStatus(
    String userId, {
    DateTime? now,
  }) async {
    final rec = await readRecord(userId);
    if (rec == null) return null;
    return evaluate(rec, now: now ?? _clock());
  }

  /// 纯函数推算阶段与关怀说明，方便测试直接验证边界天数。
  static PeriodStatusSummary? evaluate(
    PeriodRecord record, {
    required DateTime now,
  }) {
    final today = _midnight(now);
    final start = _parseDay(record.startDate);
    if (start == null) return null;
    final noteSuffix = record.note == null || record.note!.isEmpty
        ? ''
        : '；自述症状：${record.note}';

    if (record.endDate != null) {
      final end = _parseDay(record.endDate!);
      if (end == null) return null;
      final daysSinceEnd = today.difference(end).inDays;
      if (daysSinceEnd < 0 || daysSinceEnd > 2) return null;
      final recoveryDay = daysSinceEnd + 1;
      return PeriodStatusSummary(
        stage: PeriodStage.justEnded,
        dayIndex: recoveryDay,
        badgeLabel: '经期刚结束',
        promptSummary: '经期刚结束第$recoveryDay天（身体恢复轻快期，可循序渐进找回训练节奏）',
      );
    }

    final offset = today.difference(start).inDays;
    if (offset < 0 || offset >= 9) return null;
    final day = offset + 1;

    if (day <= 2) {
      return PeriodStatusSummary(
        stage: PeriodStage.early,
        dayIndex: day,
        badgeLabel: '经期第 $day 天',
        promptSummary:
            '经期第$day天（初期易疲惫腹坠，主动降低强度与纠错密度，避免憋气发力和腹部挤压，她想歇或改期随时支持）$noteSuffix',
        note: record.note,
      );
    }
    if (day <= 5) {
      return PeriodStatusSummary(
        stage: PeriodStage.mid,
        dayIndex: day,
        badgeLabel: '经期第 $day 天',
        promptSummary:
            '经期第$day天（平稳期，适合中低强度上肢活动，提醒均匀呼吸别憋气，不催她硬顶）$noteSuffix',
        note: record.note,
      );
    }
    if (day <= 7) {
      return PeriodStatusSummary(
        stage: PeriodStage.late,
        dayIndex: day,
        badgeLabel: '经期第 $day 天',
        promptSummary:
            '经期第$day天（尾声期，按体感柔和恢复训练节奏，累了随时减量）$noteSuffix',
        note: record.note,
      );
    }
    // 第 8~9 天未手动点结束：自动过渡到刚结束恢复期，第 10 天起彻底归零。
    final autoRecovery = day - 7;
    return PeriodStatusSummary(
      stage: PeriodStage.justEnded,
      dayIndex: autoRecovery,
      badgeLabel: '经期恢复期',
      promptSummary: '经期刚过恢复期（身体状态回升，可循序渐进恢复正常训练节奏）',
    );
  }
}
