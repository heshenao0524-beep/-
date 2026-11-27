import '../../memory/memory_models.dart';
import '../../network/lina_api_client.dart';

/// 后端记忆接口（**后端尚未提供**，约定见 `docs/lina-memory-api.md`）。
///
/// - `GET  /app/business/memory/mine`  读取当前用户的整份记忆
/// - `PUT  /app/business/memory/mine`  整份保存当前用户的记忆
///
/// 整份读写而不是逐条增删：记忆很小（偏好和近况最多十几条，历史和摘要有上限），
/// 一次一个请求最简单，也方便客户端和服务端各自做合并而不依赖增量接口。
class MemoryApi {
  const MemoryApi(this._client);

  static final instance = MemoryApi(LiNaApiClient.instance);

  final LiNaApiClient _client;

  /// 读取。服务端还没有这个用户的记忆时，`data` 为空，返回 null。
  Future<UserMemory?> getMine() async {
    final response = await _client.get('/app/business/memory/mine');
    final data = response['data'];
    if (data is! Map || data.isEmpty) return null;
    return UserMemory.fromJson(Map<String, Object?>.from(data));
  }

  /// 保存整份记忆。
  Future<void> saveMine(UserMemory memory) async {
    await _client.put('/app/business/memory/mine', data: memory.toJson());
  }
}
