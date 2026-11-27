import 'package:shared_preferences/shared_preferences.dart';

import 'memory_store.dart';

/// 基于 SharedPreferences 的键值存储。
class PrefsKeyValueStore implements KeyValueStore {
  PrefsKeyValueStore([Future<SharedPreferences>? prefs])
    : _prefs = prefs ?? SharedPreferences.getInstance();

  final Future<SharedPreferences> _prefs;

  @override
  Future<String?> read(String key) async => (await _prefs).getString(key);

  @override
  Future<void> write(String key, String value) async {
    await (await _prefs).setString(key, value);
  }

  @override
  Future<void> delete(String key) async {
    await (await _prefs).remove(key);
  }
}
