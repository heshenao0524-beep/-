import 'dart:convert';

import '../memory/memory_service.dart';
import '../memory/memory_store.dart';
import '../memory/prefs_key_value_store.dart';
import '../memory/synced_memory_store.dart';

/// 电话里提到的「只限今天」临时状态（如“今天没睡好有点累”“只限今天少报数”）。
///
/// 按账号隔离，且严格绑定本地自然日：当天随后的训练会话通过 `userReportedState`
/// 承接，跨天自动失效，绝不混入长期偏好或永久身体档案。
class TodayCallStateStore {
  TodayCallStateStore({KeyValueStore? store, DateTime Function()? clock})
    : _backingStore = store,
      _clock = clock ?? DateTime.now;

  factory TodayCallStateStore.forMemory(
    MemoryService memory, {
    TodayCallStateStore? override,
    DateTime Function()? clock,
  }) {
    if (override != null) return override;
    if (_testStore != null) return TodayCallStateStore(clock: clock);
    final s = memory.store;
    if (s is LocalMemoryStore) {
      return TodayCallStateStore(store: s.kv, clock: clock);
    }
    if (s is SyncedMemoryStore) {
      return TodayCallStateStore(clock: clock);
    }
    return TodayCallStateStore(store: MemoryKeyValueStore(), clock: clock);
  }

  static KeyValueStore? _testStore;
  static void useStoreForTesting(KeyValueStore? store) => _testStore = store;

  KeyValueStore? _backingStore;
  final DateTime Function() _clock;

  // Lazy so constructing CallController or CoachContextLoader in pure-Dart tests
  // never triggers an unawaited platform-channel call before _kv is actually needed.
  KeyValueStore get _kv =>
      _testStore ?? (_backingStore ??= PrefsKeyValueStore());

  static const _maxNotes = 3;
  static const _maxChars = 60;

  static String _key(String userId) => 'lina.today_call_state.$userId';

  static String _dayKey(DateTime d) {
    final local = d.toLocal();
    return '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
  }

  Future<bool> save({
    required String userId,
    required String text,
    DateTime? now,
  }) async {
    final owner = userId.trim();
    var clean = text.trim();
    if (owner.isEmpty || clean.isEmpty) return false;
    if (clean.runes.length > _maxChars) {
      clean = String.fromCharCodes(clean.runes.take(_maxChars));
    }
    final today = _dayKey(now ?? _clock());
    final existing = await _readNotes(owner, today);
    existing.remove(clean);
    existing.add(clean);
    while (existing.length > _maxNotes) {
      existing.removeAt(0);
    }
    await _kv.write(
      _key(owner),
      jsonEncode({'date': today, 'notes': existing}),
    );
    return true;
  }

  Future<String?> read(String userId, {DateTime? now}) async {
    final owner = userId.trim();
    if (owner.isEmpty) return null;
    final today = _dayKey(now ?? _clock());
    final notes = await _readNotes(owner, today);
    return notes.isEmpty ? null : notes.join('；');
  }

  Future<List<String>> _readNotes(String owner, String today) async {
    try {
      final raw = await _kv.read(_key(owner));
      if (raw == null || raw.isEmpty) return [];
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['date'] != today) return [];
      final rawNotes = decoded['notes'];
      if (rawNotes is! List) return [];
      return [
        for (final item in rawNotes)
          if (item is String && item.trim().isNotEmpty) item.trim(),
      ];
    } catch (_) {
      return [];
    }
  }
}
