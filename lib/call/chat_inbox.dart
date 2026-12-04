import 'dart:convert';

import '../memory/memory_store.dart';
import 'call_models.dart';

/// 对话框里来自系统的一条通知（不是聊天内容）：通话改了计划、未接来电。
class InboxNotice {
  const InboxNotice({
    required this.id,
    required this.kind,
    required this.text,
    required this.at,
    this.lines = const [],
    this.read = false,
  });

  /// 通话改了计划。
  static const planChanged = 'plan_changed';

  /// 通话中记下的身体状况或今日临时状态备忘。
  static const callMemo = 'call_memo';

  /// 提醒来电没接。
  static const missedCall = 'missed_call';

  final String id;
  final String kind;

  /// 一句话。
  final String text;
  final DateTime at;

  /// 明细，如“今天的训练：19:00 → 20:30”。
  final List<String> lines;
  final bool read;

  InboxNotice markRead() => InboxNotice(
    id: id,
    kind: kind,
    text: text,
    at: at,
    lines: lines,
    read: true,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': kind,
    'text': text,
    'at': at.toUtc().toIso8601String(),
    if (lines.isNotEmpty) 'lines': lines,
    if (read) 'read': true,
  };

  static InboxNotice? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = '${raw['id'] ?? ''}';
    final text = '${raw['text'] ?? ''}';
    final at = DateTime.tryParse('${raw['at']}')?.toLocal();
    if (id.isEmpty || text.isEmpty || at == null) return null;
    final lines = raw['lines'];
    return InboxNotice(
      id: id,
      kind: '${raw['kind'] ?? planChanged}',
      text: text,
      at: at,
      lines: lines is List ? [for (final l in lines) '$l'] : const [],
      read: raw['read'] == true,
    );
  }
}

/// 对话框通知的存储。通话挂断后写入，对话页打开时读取并展示。
///
/// 和记忆一样本地存储，按用户隔离。通知是“发生过什么”的记录，不进教练的记忆。
class ChatInbox {
  ChatInbox({
    required KeyValueStore store,
    required this.userId,
    this.maxKeep = 50,
    DateTime Function()? now,
  }) : _kv = store,
       _now = now ?? DateTime.now;

  final KeyValueStore _kv;
  final String userId;
  final int maxKeep;
  final DateTime Function() _now;

  String get _key => 'lina_inbox_v1_$userId';

  Future<List<InboxNotice>> all() async {
    if (userId.isEmpty) return const [];
    try {
      final raw = await _kv.read(_key);
      if (raw == null || raw.isEmpty) return const [];
      final data = jsonDecode(raw);
      if (data is! List) return const [];
      return [
        for (final e in data)
          if (InboxNotice.fromJson(e) != null) InboxNotice.fromJson(e)!,
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<int> unreadCount() async => (await all()).where((n) => !n.read).length;

  Future<void> _save(List<InboxNotice> list) async {
    if (userId.isEmpty) return;
    final kept = list.length <= maxKeep
        ? list
        : list.sublist(list.length - maxKeep);
    await _kv.write(_key, jsonEncode([for (final n in kept) n.toJson()]));
  }

  /// 同一个存储 key 上的读-改-写串行执行，避免并发时互相覆盖。
  static final Map<String, Future<void>> _locks = {};

  Future<T> _locked<T>(Future<T> Function() body) {
    final prev = _locks[_key] ?? Future<void>.value();
    final run = prev.then((_) => body());
    final tail = run.then<void>((_) {}, onError: (_) {});
    _locks[_key] = tail;
    tail.whenComplete(() {
      if (identical(_locks[_key], tail)) _locks.remove(_key);
    });
    return run;
  }

  Future<void> add(InboxNotice n) => _locked(() async {
    final list = await all();
    if (list.any((e) => e.id == n.id)) return; // 同一条不重复落
    await _save([...list, n]);
  });

  /// 用户点掉一条通知。
  Future<void> remove(String id) => _locked(() async {
    final list = await all();
    if (!list.any((n) => n.id == id)) return;
    await _save([
      for (final n in list)
        if (n.id != id) n,
    ]);
  });

  Future<void> markAllRead() => _locked(() async {
    final list = await all();
    if (list.every((n) => n.read)) return;
    await _save([for (final n in list) n.markRead()]);
  });

  /// 通话挂断后：有生效的改动就落一条通知。**没有任何改动就什么都不写**。
  /// 返回写入的通知，没写返回 null。
  Future<InboxNotice?> recordCallChanges(
    List<AppliedChange> results, {
    required String callId,
  }) async {
    // 没有任何改动（普通通话）：什么都不落。
    if (results.isEmpty) return null;
    final ok = [
      for (final r in results)
        if (r.ok) r,
    ];
    final failed = [
      for (final r in results)
        if (!r.ok) r,
    ];

    final lines = [
      for (final r in ok)
        r.reason == null
            ? r.change.summary
            : '${r.change.summary}（${r.reason}）',
      for (final r in failed) '没改成：${r.change.summary}（${r.reason ?? '没存上'}）',
    ];
    final text = ok.isNotEmpty && failed.isEmpty
        ? '刚才电话里说好的，我已经帮你改好了'
        : ok.isEmpty
        ? '刚才电话里说的修改没改成，你到计划页自己改一下'
        : '刚才电话里说的修改，有一部分没改成';
    final n = InboxNotice(
      id: 'call-$callId',
      kind: InboxNotice.planChanged,
      text: text,
      at: _now(),
      lines: lines,
    );
    await add(n);
    return n;
  }

  /// 通话挂断后：如果电话里记录了身体不适或今日临时状态，留一张备忘卡片。无记录则不写。
  Future<InboxNotice?> recordCallMemos(
    List<String> memos, {
    required String callId,
  }) async {
    final cleaned = [
      for (final m in memos)
        if (m.trim().isNotEmpty) m.trim(),
    ];
    if (cleaned.isEmpty) return null;
    final n = InboxNotice(
      id: 'memo-$callId',
      kind: InboxNotice.callMemo,
      text: '刚才电话里你提到的情况，我已经记下了',
      at: _now(),
      lines: cleaned,
    );
    await add(n);
    return n;
  }

  /// 提醒来电没接：留一条提示，不重拨。
  Future<void> recordMissedCall({
    required String callId,
    required DateTime scheduledAt,
  }) async {
    await add(
      InboxNotice(
        id: 'missed-$callId',
        kind: InboxNotice.missedCall,
        text: '训练前我给你打过电话，你没接到',
        at: _now(),
        lines: [
          '${scheduledAt.hour.toString().padLeft(2, '0')}:'
              '${scheduledAt.minute.toString().padLeft(2, '0')} 的来电',
        ],
      ),
    );
  }
}
