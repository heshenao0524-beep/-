import '../network/lina_api_client.dart';

class CommonApi {
  const CommonApi(this._client);

  static final instance = CommonApi(LiNaApiClient.instance);

  final LiNaApiClient _client;

  Future<Map<String, dynamic>> uploadFile({required String filePath}) {
    return _client.upload('/common/upload', name: 'file', filePath: filePath);
  }
}
