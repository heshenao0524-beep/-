import 'dart:async';

import 'package:flutter/foundation.dart' show ValueNotifier;

import '../api/business/memory_api.dart';
import '../api/v1/user_v1_api.dart';
import '../app/app_session.dart';
import '../models/v1/lina_settings.dart';
import 'local_first_record.dart';
import 'memory_service.dart';
import 'memory_store.dart';
import 'prefs_key_value_store.dart';
import 'remote_memory_store.dart';
import 'synced_memory_store.dart';

/// 全 App 共用的记忆入口：设置里的记忆页、训练页、文字对话、电话都从这里拿，
/// 保证读写的是同一份，开关改了立刻对所有入口生效。
class MemoryProvider {
  MemoryProvider._();

  /// 是否把记忆同步到后端。**后端接口上线前保持 false**（默认），记忆只存本机，
  /// 不会发出任何记忆相关的网络请求。后端接口（见 `docs/lina-memory-api.md`）
  /// 上线后改成 true 即可，客户端其余部分不用改。
  ///
  /// 也可以在启动时用 `--dart-define=LINA_MEMORY_SYNC=true` 打开，方便联调。
  static const bool _syncFromDefine = bool.fromEnvironment('LINA_MEMORY_SYNC');
  static bool syncWithBackend = _syncFromDefine;

  static final MemoryStore _local = LocalMemoryStore(PrefsKeyValueStore());
  static MemoryStore? _override;
  static final Map<String, MemoryService> _services = {};

  // ── 契约设置（GET/PUT /api/v1/user/settings）─────────────────────
  //
  // 记忆闸门读这里的 memory_enabled；全部入口（训练、聊天、通话、记忆页）
  // 读同一份缓存。本机优先：先读写本机，后端接口可用时再以服务端为准。

  static LinaSettings _settings = const LinaSettings();
  static bool _settingsLoaded = false;
  static Future<LinaSettings>? _settingsInFlight;
  static int _settingsEpoch = 0;

  // 接口实例惰性取：没有 dotenv / 后端配置的环境取不到就只用本机，不能让设置起不来。
  static final _settingsRecord = LocalFirstRecord<LinaSettings>(
    key: () => 'lina_settings_v1_${AppSession.current?.id ?? ''}',
    fromJson: LinaSettings.fromJson,
    toJson: (s) => s.toJson(),
    fetch: () => UserV1Api.instance.fetchSettings(),
    push: (s) => UserV1Api.instance.updateSettings(s),
    tag: 'settings',
  );

  /// 当前缓存的 LiNa 设置；还没读到时为默认值。
  static LinaSettings get settings => _settings;

  /// 记忆闸门：契约设置里的 memory_enabled。
  static bool get memoryEnabled => _settings.memoryEnabled;

  /// 读取设置（只读一次，之后用缓存）。本机存了就用本机的，后端有记录时
  /// 以后端为准；两边都没有时按默认值，不因网络问题阻断训练。
  static Future<LinaSettings> loadSettings() {
    if (_settingsLoaded) return Future.value(_settings);
    return _settingsInFlight ??= _fetchSettings(_settingsEpoch);
  }

  /// 退出登录或切账号会让 [_settingsEpoch] 变化，旧用户在途的那次读取回来后不再生效。
  static Future<LinaSettings> _fetchSettings(int epoch) async {
    try {
      final next = await _settingsRecord.load() ?? const LinaSettings();
      if (epoch == _settingsEpoch) applySettings(next);
      return next;
    } finally {
      if (epoch == _settingsEpoch) _settingsInFlight = null;
    }
  }

  /// 保存设置：先落本机并立刻生效，再推后端；后端接口没上线、断网都不影响
  /// 本机的值。记忆开关变化时丢掉服务缓存并通知页面。
  static Future<void> saveSettings(LinaSettings next) async {
    await _settingsRecord.save(next);
    applySettings(next);
  }

  /// 刷新缓存。记忆开关变化时丢掉服务缓存并通知页面，
  /// 让闸门与存储选择（关闭时不碰后端）立刻生效。
  static void applySettings(LinaSettings next) {
    final gateChanged = next.memoryEnabled != _settings.memoryEnabled;
    _settings = next;
    _settingsLoaded = true;
    if (gateChanged) {
      _resetServices();
      syncTick.value++;
    }
  }

  /// 同步成功并改变了本地内容时通知（记忆页据此刷新）。
  static final ValueNotifier<int> syncTick = ValueNotifier(0);

  static MemoryStore get _store {
    final o = _override;
    if (o != null) return o;
    // 契约设置关闭记忆时不读不写后端，只保留本地存储供管理页查看/删除。
    if (!syncWithBackend || !memoryEnabled) return _local;
    return _synced ??= SyncedMemoryStore(
      local: _local,
      remote: RemoteMemoryStore(MemoryApi.instance),
      onSynced: (userId, _) {
        // 存储被同步改过：让该用户的服务丢掉旧缓存，并通知页面刷新。
        _services[userId]?.invalidate();
        syncTick.value++;
      },
    );
  }

  static SyncedMemoryStore? _synced;

  /// 当前登录用户的记忆。没有登录（id 为空）时返回一个不会保存任何内容的服务。
  static MemoryService forUser(String userId) {
    // 首次取用时后台拉一次契约设置，闸门在设置到达前按默认值处理。
    if (!_settingsLoaded) unawaited(loadSettings());
    return _services.putIfAbsent(
      userId,
      () => MemoryService(
        store: _store,
        userId: userId,
        contractEnabled: () => memoryEnabled,
      ),
    );
  }

  /// 退出登录或切换账号：丢掉内存里的缓存与设置，下一个用户重新读自己的。
  static void reset() {
    _resetServices();
    _settings = const LinaSettings();
    _settingsLoaded = false;
    _settingsInFlight = null;
    _settingsEpoch++;
  }

  static void _resetServices() {
    _services.clear();
    _synced = null;
  }

  /// 打开或关闭后端同步（运行时切换，如联调）。
  static void setSync(bool enabled) {
    if (syncWithBackend == enabled) return;
    syncWithBackend = enabled;
    reset();
  }

  /// 测试用：换成指定存储。
  static void useStoreForTesting(MemoryStore store) {
    _override = store;
    _services.clear();
  }

  /// 测试用：清除覆盖。
  static void clearTestOverrides() {
    _override = null;
    syncWithBackend = _syncFromDefine;
    reset();
  }
}
