import 'dart:convert';

import '../memory/memory_store.dart';
import '../memory/prefs_key_value_store.dart';
import '../models/v1/session_snapshot.dart';

/// 旧版训练会话快照只读兼容：供启动恢复时识别旧版未迁移的残余记录并给出提示。
class SessionSnapshotStore {
  SessionSnapshotStore([KeyValueStore? kv]) : _kv = kv ?? PrefsKeyValueStore();

  static final instance = SessionSnapshotStore();

  final KeyValueStore _kv;

  static String _key(String userId) => 'lina_session_snapshot_v1_$userId';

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
}
