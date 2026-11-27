import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class Cache {
  Cache._();

  static final CacheStore session = _SessionCacheStore();
  static final _LocalCacheStore _local = _LocalCacheStore();
  static final CacheStore local = _local;

  /// Preloads local storage during application startup.
  static Future<void> initialize() => _local.initialize();
}

abstract interface class CacheStore {
  Future<Set<String>> keys();

  Future<void> set(String key, String value);

  Future<String?> get(String key);

  Future<void> setJSON(String key, Object? jsonValue);

  Future<Object?> getJSON(String key);

  Future<void> remove(String key);
}

abstract class _CacheStore implements CacheStore {
  @override
  Future<void> setJSON(String key, Object? jsonValue) {
    if (jsonValue == null) {
      return Future.value();
    }
    return set(key, jsonEncode(jsonValue));
  }

  @override
  Future<Object?> getJSON(String key) async {
    final value = await get(key);
    return value == null ? null : jsonDecode(value);
  }
}

class _SessionCacheStore extends _CacheStore {
  final Map<String, String> _values = {};

  @override
  Future<Set<String>> keys() async => _values.keys.toSet();

  @override
  Future<String?> get(String key) async => _values[key];

  @override
  Future<void> remove(String key) async {
    _values.remove(key);
  }

  @override
  Future<void> set(String key, String value) async {
    _values[key] = value;
  }
}

class _LocalCacheStore extends _CacheStore {
  final Future<SharedPreferences> _preferences =
      SharedPreferences.getInstance();

  Future<void> initialize() async {
    await _preferences;
  }

  @override
  Future<Set<String>> keys() async => (await _preferences).getKeys();

  @override
  Future<String?> get(String key) async => (await _preferences).getString(key);

  @override
  Future<void> remove(String key) async {
    await (await _preferences).remove(key);
  }

  @override
  Future<void> set(String key, String value) async {
    await (await _preferences).setString(key, value);
  }
}
