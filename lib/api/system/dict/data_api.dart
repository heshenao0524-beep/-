import '../../../network/lina_api_client.dart';

class DictDataApi {
  const DictDataApi(this._client);

  static final instance = DictDataApi(LiNaApiClient.instance);

  final LiNaApiClient _client;

  Future<Map<String, dynamic>> listData(Map<String, Object?> query) {
    return _client.get('/system/dict/data/list', queryParameters: query);
  }

  Future<Map<String, dynamic>> getData(Object dictCode) {
    return _client.get('/system/dict/data/$dictCode');
  }

  Future<Map<String, dynamic>> getDicts(String dictType) {
    return _client.get('/system/dict/data/type/$dictType');
  }

  Future<Map<String, dynamic>> addData(Map<String, Object?> data) {
    return _client.post('/system/dict/data', data: data);
  }

  Future<Map<String, dynamic>> updateData(Map<String, Object?> data) {
    return _client.put('/system/dict/data', data: data);
  }

  Future<Map<String, dynamic>> delData(Object dictCode) {
    return _client.delete('/system/dict/data/$dictCode');
  }
}
