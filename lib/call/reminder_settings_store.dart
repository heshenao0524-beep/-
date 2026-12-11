import 'dart:async';
import 'dart:convert';

import '../memory/memory_store.dart';
import '../memory/prefs_key_value_store.dart';
import 'reminder_planner.dart';

/// 提醒来电设置的存储，按用户隔离，存在本机。
///
/// 设置变化时通过 [changes] 通知，宿主据此重排提醒。
class ReminderSettingsStore {
  ReminderSettingsStore({required KeyValueStore store, required this.userId})
    : _kv = store;

  final KeyValueStore _kv;
  final String userId;

  /// 同一个用户全 App 共用一个实例：设置页保存时，宿主也能收到变化。
  static final Map<String, ReminderSettingsStore> _shared = {};

  /// 取该用户共用的实例。默认存本机。
  static ReminderSettingsStore forUser(String userId, {KeyValueStore? store}) =>
      _shared.putIfAbsent(
        userId,
        () => ReminderSettingsStore(
          store: store ?? PrefsKeyValueStore(),
          userId: userId,
        ),
      );

  /// 退出登录时丢掉，下一个用户重新取。
  static void resetShared() {
    for (final s in _shared.values) {
      s.dispose();
    }
    _shared.clear();
  }

  final _changes = StreamController<ReminderSettings>.broadcast();

  /// 设置被保存时发出新值。
  Stream<ReminderSettings> get changes => _changes.stream;

  String get _key => 'lina_reminder_v1_$userId';

  /// 读取。没有、损坏或没有登录都返回默认设置。
  Future<ReminderSettings> load() async {
    if (userId.isEmpty) return const ReminderSettings();
    try {
      final raw = await _kv.read(_key);
      if (raw == null || raw.isEmpty) return const ReminderSettings();
      return ReminderSettings.fromJson(jsonDecode(raw));
    } catch (_) {
      return const ReminderSettings();
    }
  }

  /// 本机是否保存过设置记录。契约设置的一次性迁移用：有旧记录才把
  /// 旧的开关 / 提前量带到服务端，没有则直接以服务端为准。
  Future<bool> hasSavedRecord() async {
    if (userId.isEmpty) return false;
    try {
      final raw = await _kv.read(_key);
      return raw != null && raw.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<void> save(ReminderSettings s) async {
    if (userId.isEmpty) return;
    await _kv.write(_key, jsonEncode(s.toJson()));
    if (!_changes.isClosed) _changes.add(s);
  }

  Future<void> _callbackTail = Future.value();

  /// Text and phone can both change this user's next callback. Serialize the
  /// native schedule, persistence and replacement as one operation.
  Future<Map<String, Object?>> updateCallback(
    Future<Map<String, Object?>> Function(ReminderSettings) update,
  ) {
    final result = _callbackTail.then((_) async => update(await load()));
    _callbackTail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  void dispose() => _changes.close();
}
