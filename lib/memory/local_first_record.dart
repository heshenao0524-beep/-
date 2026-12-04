import 'dart:convert';

import '../utils/lina_log.dart';
import 'memory_store.dart';
import 'prefs_key_value_store.dart';

/// 本地优先的一条记录：读的时候先用本机存的，后端拿得到就以后端为准并回写本机；
/// 写的时候先落本机，再推后端。后端接口没上线、断网时照常可用。
class LocalFirstRecord<T> {
  LocalFirstRecord({
    required this.key,
    required this.fromJson,
    required this.toJson,
    required this.fetch,
    required this.push,
    required this.tag,
    KeyValueStore Function()? store,
  }) : store = store ?? PrefsKeyValueStore.new;

  final String Function() key;
  final T Function(Map<String, Object?> json) fromJson;
  final Map<String, Object?> Function(T value) toJson;
  final Future<T?> Function() fetch;

  /// 后端没有这条记录时返回 null，这时本机的值才是准的。
  final Future<void> Function(T value) push;
  final String tag;

  // 每次操作现取：SharedPreferences 的实例在取失败一次后不会自己恢复。
  final KeyValueStore Function() store;

  Future<T?> load({bool requireSource = false}) async {
    final ownerKey = key();
    final local = await _readLocal(ownerKey);
    if (key() != ownerKey) return null;
    final T? remote;
    try {
      remote = await fetch();
    } catch (_) {
      if (requireSource && local == null) rethrow;
      return local;
    }
    if (remote == null) return local;
    if (key() != ownerKey) return null;
    await _writeLocal(ownerKey, remote);
    return remote;
  }

  /// 仅读本机已存副本（不发起网络请求），供首屏快速渲染关怀状态使用。
  Future<T?> loadLocal() => _readLocal(key());

  Future<void> save(T value) async {
    final ownerKey = key();
    await _writeLocal(ownerKey, value);
    if (key() != ownerKey) return;
    try {
      await push(value);
    } catch (e) {
      linaLog(tag, '后端没存上，已存本机：$e');
    }
  }

  Future<T?> _readLocal(String ownerKey) async {
    try {
      final raw = await store().read(ownerKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return fromJson(Map<String, Object?>.from(decoded));
    } catch (e) {
      linaLog(tag, '本机记录读不出来，当作没有：$e');
      return null;
    }
  }

  Future<void> _writeLocal(String ownerKey, T value) async {
    try {
      await store().write(ownerKey, jsonEncode(toJson(value)));
    } catch (e) {
      linaLog(tag, '本机记录没存上：$e');
    }
  }
}
