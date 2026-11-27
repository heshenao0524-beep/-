import '../../../network/lina_api_client.dart';

class DictTypeApi {
  const DictTypeApi(this._client);

  static final instance = DictTypeApi(LiNaApiClient.instance);

  final LiNaApiClient _client;

  Future<Map<String, dynamic>> listType(Map<String, Object?> query) {
    return _client.get('/system/dict/type/list', queryParameters: query);
  }

  Future<Map<String, dynamic>> getType(Object dictId) {
    return _client.get('/system/dict/type/$dictId');
  }

  Future<Map<String, dynamic>> addType(Map<String, Object?> data) {
    return _client.post('/system/dict/type', data: data);
  }

  Future<Map<String, dynamic>> updateType(Map<String, Object?> data) {
    return _client.put('/system/dict/type', data: data);
  }

  Future<Map<String, dynamic>> delType(Object dictId) {
    return _client.delete('/system/dict/type/$dictId');
  }

  Future<Map<String, dynamic>> refreshCache() {
    return _client.delete('/system/dict/type/refreshCache');
  }

  Future<Map<String, dynamic>> optionselect() {
    return _client.get('/system/dict/type/optionselect');
  }
}
