import '../../models/v1/session_snapshot.dart';
import '../../network/lina_api_client.dart';

/// 会话域 v1 接口。
///
/// - `POST /api/v1/session/start`     开始训练会话
/// - `POST /api/v1/session/snapshot`  上报进度快照
/// - `GET  /api/v1/session/recover`   恢复未完成会话
/// - `POST /api/v1/session/event`     上报会话事件
/// - `POST /api/v1/session/end`       结束会话
class SessionV1Api {
  const SessionV1Api(this._client);

  static final instance = SessionV1Api(LiNaApiClient.instance);

  final LiNaApiClient _client;

  /// 开始会话，参数 Map 透传（如计划 id）。返回 data（含 session_id 等）。
  Future<Map<String, dynamic>> start({Map<String, Object?>? data}) async {
    final response = await _client.post('/api/v1/session/start', data: data);
    return _dataAsMap(response);
  }

  /// 上报进度快照，请求体即 [SessionSnapshot.toJson]。
  Future<void> saveSnapshot(SessionSnapshot snapshot) async {
    await _client.post('/api/v1/session/snapshot', data: snapshot.toJson());
  }

  /// 恢复未完成会话。没有未完成会话（data 为空或缺 session_id）时返回 null。
  Future<SessionSnapshot?> recover() async {
    final response = await _client.get('/api/v1/session/recover');
    final data = response['data'];
    if (data is! Map || data.isEmpty) return null;
    final snapshot = SessionSnapshot.fromJson(Map<String, Object?>.from(data));
    return snapshot.sessionId.isEmpty ? null : snapshot;
  }

  /// 上报会话事件（如错误、暂停、组完成），事件 Map 原样透传。
  Future<void> sendEvent(Map<String, Object?> event) async {
    final receipt = _dataAsMap(
      await _client.post('/api/v1/session/event', data: event),
    );
    if (event.containsKey('event_id') &&
        (receipt['event_id'] != event['event_id'] ||
            receipt['session_id'] != event['session_id'] ||
            receipt['seq'] != event['seq'])) {
      throw const FormatException('训练事件缺少同场回执');
    }
  }

  Future<bool> supportsRecordReplay() async =>
      _dataAsMap(
        await _client.get('/api/v1/session/capabilities'),
      )['record_protocol'] ==
      1;
  Future<Map<String, dynamic>> readRecordReport(String id) async => _dataAsMap(
    await _client.get('/api/v1/reports/${Uri.encodeComponent(id)}'),
  );

  /// 结束会话，参数 Map 透传（如 session_id、总结）。返回 data（可能含报告 id）。
  Future<Map<String, dynamic>> end({Map<String, Object?>? data}) async {
    final response = await _client.post('/api/v1/session/end', data: data);
    return _dataAsMap(response);
  }

  Map<String, dynamic> _dataAsMap(Map<String, dynamic> response) {
    final data = response['data'];
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }
}
