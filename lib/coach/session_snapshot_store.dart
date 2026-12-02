import 'dart:convert';

import '../memory/memory_store.dart';
import '../memory/prefs_key_value_store.dart';
import '../models/v1/session_snapshot.dart';

/// 训练会话快照的本地持久化：杀进程 / 断网后先从本机恢复进度，
/// 再与 `GET /api/v1/session/recover` 的服务端快照合并。
///
/// 与记忆存储（LocalMemoryStore）同一套路：基于 SharedPreferences 的键值存储，
/// 按用户 id 隔离，换账号不会串。userId 由调用方传入（登录态 AppSession.id）。
class SessionSnapshotStore {
  SessionSnapshotStore([KeyValueStore? kv]) : _kv = kv ?? PrefsKeyValueStore();

  static final instance = SessionSnapshotStore();

  final KeyValueStore _kv;

  static String _key(String userId) => 'lina_session_snapshot_v1_$userId';

  /// 快照最后一次保存的时间（毫秒）。单独存，不动后端契约里的快照字段。
  static String _savedKey(String userId) =>
      'lina_session_snapshot_saved_at_v1_$userId';

  /// 保存快照。未登录（userId 为空）时不落盘。
  Future<void> save(
    String userId,
    SessionSnapshot snapshot, {
    String? videoArchiveId,
  }) async {
    if (userId.isEmpty) return;
    await _kv.write(
      _key(userId),
      jsonEncode({
        ...snapshot.toJson(),
        'local_video_archive': ?videoArchiveId,
      }),
    );
    await _kv.write(
      _savedKey(userId),
      DateTime.now().millisecondsSinceEpoch.toString(),
    );
  }

  /// 读取快照。没有快照或存储损坏时返回 null，不能让训练起不来。
  Future<SessionSnapshot?> load(String userId) async {
    if (userId.isEmpty) return null;
    try {
      final raw = await _kv.read(_key(userId));
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return SessionSnapshot.fromJson(Map<String, Object?>.from(decoded));
    } catch (_) {
      return null;
    }
  }

  /// 只留在本机；必须与刚确认恢复的快照匹配，旧版/换机不猜录像归属。
  Future<String?> videoArchiveFor(String userId, String sessionId) async {
    try {
      final raw = jsonDecode(await _kv.read(_key(userId)) ?? 'null');
      if (raw is! Map || raw['session_id'] != sessionId) return null;
      final id = raw['local_video_archive'];
      return id is String && RegExp(r'^s[0-9]+$').hasMatch(id) ? id : null;
    } catch (_) {
      return null;
    }
  }

  /// 快照最后一次保存的时间。没记过（旧版本留下的快照）或读不出来返回 null。
  Future<DateTime?> savedAt(String userId) async {
    if (userId.isEmpty) return null;
    try {
      final raw = await _kv.read(_savedKey(userId));
      final ms = int.tryParse(raw ?? '');
      return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
    } catch (_) {
      return null;
    }
  }

  /// 清除快照（会话正常结束或用户放弃恢复时调用）。
  Future<void> clear(String userId) async {
    if (userId.isEmpty) return;
    await _kv.delete(_key(userId));
    await _kv.delete(_savedKey(userId));
  }
}
