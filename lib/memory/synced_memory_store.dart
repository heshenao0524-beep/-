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

  /// 同步进行时又来了强制请求：当前这轮结束后再补一轮，不能丢。
  bool _rerun = false;

  /// 本地改动的代数：每次写入加一。
  int _dirtyGen = 0;

  /// 已经确认推送到服务端的最大代数。只清掉“开始同步时”已有的改动，
  /// 同步期间新来的写入仍然算待同步。
  int _syncedGen = 0;
  bool _remoteUnavailable = false;

  /// 有本地改动还没推送到服务端。
  bool get hasPendingPush => _dirtyGen > _syncedGen;

  @override
  Future<UserMemory> load(String userId) async {
    final mem = await local.load(userId);
    _kick(userId);
    return mem;
  }

  @override
  Future<void> save(String userId, UserMemory memory) async {
    await local.save(userId, memory);
    _dirtyGen++;
    _kick(userId, force: true);
  }

  @override
  Future<void> clear(String userId) async {
    await local.clear(userId);
    _dirtyGen++;
    _kick(userId, force: true);
  }

  /// 后台触发同步。本地存储的错误是程序问题，不能吞掉：交给当前 Zone 的
  /// 未捕获错误处理器，而不是当成“服务端不可用”。
  void _kick(String userId, {bool force = false}) {
    unawaited(
      _maybeSync(userId, force: force).catchError((Object e, StackTrace st) {
        Zone.current.handleUncaughtError(e, st);
      }),
    );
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
      if (force) _rerun = true;
      if (wait) await running;
      return;
    }
    final last = _lastSync;
    if (!force && last != null && _now().difference(last) < minInterval) return;
    final f = _syncLoop(userId);
    _inFlight = f;
    await f;
  }

  Future<void> _syncLoop(String userId) async {
    try {
      do {
        _rerun = false;
        await _sync(userId);
      } while (_rerun);
    } finally {
      // 和 _rerun 的检查在同一个同步段里清掉：否则这之间到来的强制请求
      // 会看到 _inFlight 还在、只置 _rerun，却没有下一轮去处理它。
      _inFlight = null;
    }
  }

  Future<void> _sync(String userId) async {
    final gen = _dirtyGen;
    try {
      final mine = await local.load(userId);
      final UserMemory theirs;
      try {
        theirs = await remote.load(userId);
      } catch (_) {
        _markRemoteDown();
        return;
      }
      var merged = mergeMemory(mine, theirs, now: _now());

      // 网络往返期间本地可能又被写过：写回前重读一次再合并，不覆盖新写入。
      final fresh = await local.load(userId);
      if (_differs(fresh, mine)) {
        merged = mergeMemory(fresh, merged, now: _now());
      }

      final changedLocal = _differs(merged, fresh);
      final changedRemote = _differs(merged, theirs);
      if (changedLocal) {
        await local.save(userId, merged);
        onSynced?.call(userId, merged);
      }
      if (changedRemote) {
        try {
          await remote.save(userId, merged);
        } catch (_) {
          _markRemoteDown();
          return;
        }
      }

      if (gen > _syncedGen) _syncedGen = gen;
      _remoteUnavailable = false;
      _lastSync = _now();
    } catch (_) {
      // 本地读写或合并出错是程序问题，不是服务端不可用：不标记，往外抛。
      _lastSync = _now();
      rethrow;
    }
  }

  /// 服务端没上线、断网或出错：保持本地可用，标记待同步，稍后重试。
  void _markRemoteDown() {
    _remoteUnavailable = true;
    _lastSync = _now();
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
