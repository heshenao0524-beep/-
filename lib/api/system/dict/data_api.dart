import '../../../network/lina_api_client.dart';

class DictDataApi {
  const DictDataApi(this._client);

  static final instance = DictDataApi(LiNaApiClient.instance);

  final LiNaApiClient _client;

  Future<Map<String, dynamic>> getDicts(String dictType) {
    return _client.get('/system/dict/data/type/$dictType');
  }
}
