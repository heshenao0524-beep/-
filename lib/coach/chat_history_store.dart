import 'dart:convert';

import '../memory/memory_service.dart';
import '../memory/memory_store.dart';
import '../memory/prefs_key_value_store.dart';
import '../memory/synced_memory_store.dart';

/// 单条持久化的对话消息（仅保留用户与教练的正式消息，不存系统重试提示）。
class SavedChatEntry {
  const SavedChatEntry({
    required this.role,
    required this.text,
    required this.at,
  });

  /// `'user'` 或 `'coach'`。
  final String role;
  final String text;
  final DateTime at;

  Map<String, Object?> toJson() => {
    'role': role,
    'text': text,
    'at': at.toUtc().toIso8601String(),
  };

  static SavedChatEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final role = '${raw['role'] ?? ''}';
    final text = '${raw['text'] ?? ''}'.trim();
    final at = DateTime.tryParse('${raw['at'] ?? ''}')?.toLocal();
    if ((role != 'user' && role != 'coach') || text.isEmpty || at == null) {
      return null;
    }
    return SavedChatEntry(role: role, text: text, at: at);
  }
}

/// 按自然日归档的一组历史对话。
class ChatDayArchive {
  const ChatDayArchive({
    required this.dateKey,
    required this.updatedAt,
    required this.entries,
  });

  /// 本地自然日 `yyyy-MM-dd`。
  final String dateKey;
  final DateTime updatedAt;
  final List<SavedChatEntry> entries;

  Map<String, Object?> toJson() => {
    'date': dateKey,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    'entries': [for (final e in entries) e.toJson()],
  };

  static ChatDayArchive? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final dateKey = '${raw['date'] ?? ''}'.trim();
    final updatedAt = DateTime.tryParse('${raw['updatedAt'] ?? ''}')?.toLocal();
    final rawEntries = raw['entries'];
    if (dateKey.isEmpty || updatedAt == null || rawEntries is! List) {
      return null;
    }
    final entries = [
      for (final item in rawEntries)
        if (SavedChatEntry.fromJson(item) != null)
          SavedChatEntry.fromJson(item)!,
    ];
    if (entries.isEmpty) return null;
    return ChatDayArchive(
      dateKey: dateKey,
      updatedAt: updatedAt,
      entries: entries,
    );
  }
}

/// AI 教练对话历史存储：按账号隔离，按本地自然日归档。
///
/// - 当天重进对话页时可恢复今日进行中的对话；
/// - 右上角「历史对话」可翻看最近 [maxDays] 天的对话记录或一键清空。
class ChatHistoryStore {
  ChatHistoryStore({
    KeyValueStore? store,
    DateTime Function()? clock,
    this.maxDays = 30,
    this.maxEntriesPerDay = 80,
  }) : _backingStore = store,
       _clock = clock ?? DateTime.now;

  factory ChatHistoryStore.forMemory(
    MemoryService memory, {
    ChatHistoryStore? override,
    DateTime Function()? clock,
  }) {
    if (override != null) return override;
    final s = memory.store;
    if (s is LocalMemoryStore) {
      return ChatHistoryStore(store: s.kv, clock: clock);
    }
    if (s is SyncedMemoryStore) {
      return ChatHistoryStore(clock: clock);
    }
    return ChatHistoryStore(store: MemoryKeyValueStore(), clock: clock);
  }

  KeyValueStore? _backingStore;
  final DateTime Function() _clock;
  final int maxDays;
  final int maxEntriesPerDay;

  // 延迟初始化，避免纯 Dart 测试在未注入 store 时提前触发平台插件通道。
  KeyValueStore get _kv => _backingStore ??= PrefsKeyValueStore();

  static String _key(String userId) => 'lina.chat_history.v1.$userId';

  static String dayKeyOf(DateTime d) {
    final local = d.toLocal();
    return '${local.year}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
  }

  String get todayKey => dayKeyOf(_clock());

  static final Map<String, Future<void>> _locks = {};

  Future<T> _locked<T>(String storageKey, Future<T> Function() body) {
    final prev = _locks[storageKey] ?? Future<void>.value();
    final run = prev.then((_) => body());
    final tail = run.then<void>((_) {}, onError: (_) {});
    _locks[storageKey] = tail;
    tail.whenComplete(() {
      if (identical(_locks[storageKey], tail)) _locks.remove(storageKey);
    });
    return run;
  }

  /// 读取该用户的全部归档，按日期倒序（最新在前）。
  Future<List<ChatDayArchive>> listAll(String userId) async {
    final owner = userId.trim();
    if (owner.isEmpty) return const [];
    try {
      final raw = await _kv.read(_key(owner));
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final days = [
        for (final item in decoded)
          if (ChatDayArchive.fromJson(item) != null)
            ChatDayArchive.fromJson(item)!,
      ]..sort((a, b) => b.dateKey.compareTo(a.dateKey));
      return days;
    } catch (_) {
      return const [];
    }
  }

  /// 读取当天的对话消息（用于恢复今日会话）。
  Future<List<SavedChatEntry>> loadToday(String userId) async {
    final all = await listAll(userId);
    final today = todayKey;
    for (final d in all) {
      if (d.dateKey == today) return d.entries;
    }
    return const [];
  }

  /// 追加一轮完整的用户提问与教练回答到当天归档。
  Future<void> appendTurn({
    required String userId,
    required String userText,
    required String coachText,
  }) async {
    final owner = userId.trim();
    final u = userText.trim();
    final c = coachText.trim();
    if (owner.isEmpty || u.isEmpty || c.isEmpty) return;
    final k = _key(owner);
    await _locked(k, () async {
      try {
        final now = _clock();
        final today = dayKeyOf(now);
        final days = List<ChatDayArchive>.of(await listAll(owner));
        final idx = days.indexWhere((d) => d.dateKey == today);
        final current = idx >= 0 ? List<SavedChatEntry>.of(days[idx].entries) : <SavedChatEntry>[];
        current.add(SavedChatEntry(role: 'user', text: u, at: now));
        current.add(SavedChatEntry(role: 'coach', text: c, at: now));
        while (current.length > maxEntriesPerDay) {
          current.removeAt(0);
        }
        final updated = ChatDayArchive(
          dateKey: today,
          updatedAt: now,
          entries: current,
        );
        if (idx >= 0) {
          days[idx] = updated;
        } else {
          days.insert(0, updated);
        }
        days.sort((a, b) => b.dateKey.compareTo(a.dateKey));
        final kept = days.length <= maxDays ? days : days.sublist(0, maxDays);
        await _kv.write(k, jsonEncode([for (final d in kept) d.toJson()]));
      } catch (_) {}
    });
  }

  /// 清空该用户的全部历史对话。
  Future<void> clearAll(String userId) async {
    final owner = userId.trim();
    if (owner.isEmpty) return;
    final k = _key(owner);
    await _locked(k, () async {
      try {
        await _kv.delete(k);
      } catch (_) {}
    });
  }
}
