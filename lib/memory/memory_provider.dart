import 'package:flutter/foundation.dart' show ValueNotifier;

import '../api/business/memory_api.dart';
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

  /// 同步成功并改变了本地内容时通知（记忆页据此刷新）。
  static final ValueNotifier<int> syncTick = ValueNotifier(0);

  static MemoryStore get _store {
    final o = _override;
    if (o != null) return o;
    if (!syncWithBackend) return _local;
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
  static MemoryService forUser(String userId) => _services.putIfAbsent(
    userId,
    () => MemoryService(store: _store, userId: userId),
  );

  /// 退出登录或切换账号：丢掉内存里的缓存，下一个用户重新读自己的。
  static void reset() {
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
