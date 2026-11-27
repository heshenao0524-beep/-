import '../api/business/memory_api.dart';
import 'memory_models.dart';
import 'memory_store.dart';

/// 服务端记忆存储。接口见 [MemoryApi]。
///
/// 服务端按登录用户区分，所以 [userId] 只用来满足接口，不会传给服务端。
/// 没有记忆时返回空记忆，不抛异常。网络或接口错误会抛出，由同步层处理。
class RemoteMemoryStore implements MemoryStore {
  RemoteMemoryStore(this._api);

  final MemoryApi _api;

  @override
  Future<UserMemory> load(String userId) async =>
      await _api.getMine() ?? const UserMemory();

  @override
  Future<void> save(String userId, UserMemory memory) => _api.saveMine(memory);

  @override
  Future<void> clear(String userId) => _api.saveMine(const UserMemory());
}
