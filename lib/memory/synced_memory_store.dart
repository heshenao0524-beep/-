import 'dart:async';
import 'dart:convert';

import 'memory_merge.dart';
import 'memory_models.dart';
import 'memory_store.dart';

/// 本地优先、尽力同步的存储。
///
/// - **读**：先读本地，立刻返回，不等网络。同步在后台进行：拉取服务端、合并、
///   写回本地和服务端。训练页开场不能因为网络慢而等。
/// - **写**：先写本地，保证不丢；再在后台尽力推送到服务端。推送失败不报错，
///   标记为“待同步”，下次读写时重试。
/// - **服务端不可用**（接口还没上线、404、断网）：整个同步被静默跳过，行为和
///   纯本地存储完全一样。上线后无需改客户端。
/// - 为避免频繁请求，两次同步之间至少间隔 [minInterval]，且同一时刻只有一个
///   同步在进行。
class SyncedMemoryStore implements MemoryStore {
  SyncedMemoryStore({
    required this.local,
    required this.remote,
    this.minInterval = const Duration(seconds: 30),
    this.onSynced,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final MemoryStore local;
  final MemoryStore remote;
  final Duration minInterval;

  /// 一次同步成功并改变了本地内容时回调（页面可据此刷新）。
  final void Function(String userId, UserMemory merged)? onSynced;

  final DateTime Function() _now;

  DateTime? _lastSync;
  Future<void>? _inFlight;
  bool _dirty = false;
  bool _remoteUnavailable = false;

  /// 有本地改动还没推送到服务端。
  bool get hasPendingPush => _dirty;

  @override
  Future<UserMemory> load(String userId) async {
    final mem = await local.load(userId);
    unawaited(_maybeSync(userId));
    return mem;
  }

  @override
  Future<void> save(String userId, UserMemory memory) async {
    await local.save(userId, memory);
    _dirty = true;
    unawaited(_maybeSync(userId, force: true));
  }

  @override
  Future<void> clear(String userId) async {
    await local.clear(userId);
    _dirty = true;
    unawaited(_maybeSync(userId, force: true));
  }

  /// 立刻同步一次，并等它完成。设置页的“同步”或退出登录前可以调用。
  Future<void> syncNow(String userId) =>
      _maybeSync(userId, force: true, wait: true);

  Future<void> _maybeSync(
    String userId, {
    bool force = false,
    bool wait = false,
  }) async {
    if (userId.isEmpty) return;
    final running = _inFlight;
    if (running != null) {
      if (wait) await running;
      return;
    }
    final last = _lastSync;
    if (!force && last != null && _now().difference(last) < minInterval) return;
    final f = _sync(userId);
    _inFlight = f;
    try {
      await f;
    } finally {
      _inFlight = null;
    }
  }

  Future<void> _sync(String userId) async {
    try {
      final mine = await local.load(userId);
      final theirs = await remote.load(userId);
      final merged = mergeMemory(mine, theirs, now: _now());

      final changedLocal = _differs(merged, mine);
      final changedRemote = _differs(merged, theirs);
      if (changedLocal) await local.save(userId, merged);
      if (changedRemote) await remote.save(userId, merged);

      _dirty = false;
      _remoteUnavailable = false;
      _lastSync = _now();
      if (changedLocal) onSynced?.call(userId, merged);
    } catch (_) {
      // 服务端没上线、断网或出错：保持本地可用，标记待同步，稍后重试。
      _remoteUnavailable = true;
      _lastSync = _now();
    }
  }

  /// 上一次同步是否因为服务端不可用而失败。
  bool get remoteUnavailable => _remoteUnavailable;

  /// 比较两份记忆内容是否不同。用排好键序的 JSON，避免键顺序不同被当成有变化。
  static bool _differs(UserMemory a, UserMemory b) =>
      _canon(a.toJson()) != _canon(b.toJson());

  static String _canon(Object? v) => jsonEncode(_sorted(v));

  static Object? _sorted(Object? v) {
    if (v is Map) {
      final keys = v.keys.map((k) => '$k').toList()..sort();
      return {for (final k in keys) k: _sorted(v[k])};
    }
    if (v is List) return [for (final e in v) _sorted(e)];
    return v;
  }
}
