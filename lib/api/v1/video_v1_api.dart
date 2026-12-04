import '../../network/lina_api_client.dart';

/// 视频域 v1 接口。
///
/// - `POST   /api/v1/video/upload`  上传训练视频（multipart）
/// - `GET    /api/v1/video/list`    视频列表
/// - `DELETE /api/v1/video/{id}`    删除视频
///
/// 隐私红线：未同意视频上传（videoConsent=false）时绝不发出上传请求。
class VideoV1Api {
  const VideoV1Api(this._client);

  static final instance = VideoV1Api(LiNaApiClient.instance);

  final LiNaApiClient _client;

  /// 上传训练视频。[videoConsent] 为 false 时直接抛 [StateError]，不发请求。
  ///
  /// 返回服务端 data（含视频地址 / id 等）；RuoYi 风格把 url 放在响应顶层时
  /// 回退为整个响应体，字段口径待后端确认。
  Future<Map<String, dynamic>> upload({
    required String filePath,
    required bool videoConsent,
    String name = 'file',
  }) async {
    if (!videoConsent) {
      throw StateError('未同意视频上传');
    }
    final response = await _client.upload(
      '/api/v1/video/upload',
      name: name,
      filePath: filePath,
    );
    final data = response['data'];
    return data is Map ? Map<String, dynamic>.from(data) : response;
  }

  /// 视频列表。条目字段未完全契约化，先返回原始 Map 列表，
  /// 兼容 data 为数组或 RuoYi 分页结构（rows / list / records）。
  Future<List<Map<String, dynamic>>> list() async {
    final response = await _client.get('/api/v1/video/list');
    final items = _extractList(response['data'] ?? response);
    return [
      for (final item in items)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  /// 删除视频。
  Future<void> delete(String id) async {
    await _client.delete('/api/v1/video/$id');
  }

  List<Object?> _extractList(Object? data) {
    if (data is List) return data;
    if (data is Map) {
      for (final key in const ['rows', 'list', 'records']) {
        final value = data[key];
        if (value is List) return value;
      }
    }
    throw const LiNaRequestException('列表返回格式不正确');
  }
}