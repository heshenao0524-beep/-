import '../../network/lina_api_client.dart';

/// 记忆域 v1 接口。
///
/// - `GET    /api/v1/memory`            当前用户的记忆条目列表
/// - `DELETE /api/v1/memory/{item_id}`  删除单条记忆
///
/// 条目字段未完全契约化，先返回原始 Map 列表，待后端定稿后再建模。
class MemoryV1Api {
  const MemoryV1Api(this._client);

  static final instance = MemoryV1Api(LiNaApiClient.instance);

  final LiNaApiClient _client;

  /// 读取记忆列表。兼容 data 为数组或 RuoYi 分页结构（rows / list / records）。
  Future<List<Map<String, dynamic>>> getMemory() async {
    final response = await _client.get('/api/v1/memory');
    final items = _extractList(response['data']);
    return [
      for (final item in items)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  /// 删除单条记忆。
  Future<void> deleteItem(String itemId) async {
    await _client.delete('/api/v1/memory/$itemId');
  }

  List<Object?> _extractList(Object? data) {
    if (data is List) return data;
    if (data is Map) {
      for (final key in const ['rows', 'list', 'records']) {
        final value = data[key];
        if (value is List) return value;
      }
    }
    return const [];
  }
}