import 'dart:convert';

import 'memory_models.dart';

/// 记忆的存储。后端提供记忆接口前用本地实现；接口约定不变，后端有了只换这一层。
abstract interface class MemoryStore {
  Future<UserMemory> load(String userId);
  Future<void> save(String userId, UserMemory memory);
  Future<void> clear(String userId);
}

/// 最简单的键值存储，便于用 SharedPreferences 或内存实现。
abstract interface class KeyValueStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// 本地存储：按用户 id 隔离，换账号不会串。
///
/// 局限：只在这台手机上。换手机、重装、清缓存都会丢；
/// 文字对话和电话（另一个入口）读不到训练页写的内容，除非它们也在这台手机上读同一个存储。
class LocalMemoryStore implements MemoryStore {
  LocalMemoryStore(this._kv);

  final KeyValueStore _kv;

  KeyValueStore get kv => _kv;

  static String _key(String userId) => 'lina_memory_v1_$userId';

  @override
  Future<UserMemory> load(String userId) async {
    if (userId.isEmpty) return const UserMemory();
    try {
      final raw = await _kv.read(_key(userId));
      if (raw == null || raw.isEmpty) return const UserMemory();
      return UserMemory.fromJson(jsonDecode(raw));
    } catch (_) {
      // 存储损坏时当作没有记忆，不能让训练起不来。
      return const UserMemory();
    }
  }

  @override
  Future<void> save(String userId, UserMemory memory) async {
    if (userId.isEmpty) return;
    await _kv.write(_key(userId), jsonEncode(memory.toJson()));
  }

  @override
  Future<void> clear(String userId) async {
    if (userId.isEmpty) return;
    await _kv.delete(_key(userId));
  }
}

/// 测试和预览用的内存存储。
class MemoryKeyValueStore implements KeyValueStore {
  final Map<String, String> data = {};

  @override
  Future<String?> read(String key) async => data[key];

  @override
  Future<void> write(String key, String value) async => data[key] = value;

  @override
  Future<void> delete(String key) async => data.remove(key);
}
