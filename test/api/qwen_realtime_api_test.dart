import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/api/business/qwen_realtime_api.dart';
import 'package:flutter_lina/models/qwen_realtime_credential.dart';
import 'package:flutter_lina/network/lina_api_client.dart';

void main() {
  test('调用 /app/qwen/realtime/credential 并解析凭证字段', () async {
    final client = _FakeClient();
    final api = QwenRealtimeApi(client);

    final credential = await api.fetchCredential();

    expect(client.path, '/app/qwen/realtime/credential');
    expect(client.calls, 1);
    expect(credential.token, 'st-test-1');
    expect(credential.model, 'qwen-audio-3.1-realtime-plus');
    expect(credential.tokenType, 'Bearer');
    expect(credential.authorizationHeader, 'Bearer st-test-1');
    expect(credential.websocketUrl, contains('realtime'));
    expect(credential.remainingSeconds, greaterThan(1700));
    expect(credential.isExpired, isFalse);
  });

  test('有效期内复用缓存，不重复请求后台', () async {
    final client = _FakeClient();
    final store = QwenRealtimeCredentialStore(QwenRealtimeApi(client));

    final first = await store.obtain();
    final second = await store.obtain();

    expect(client.calls, 1);
    expect(identical(first, second), isTrue);
  });

  test('forceRefresh 会强制重新申请', () async {
    final client = _FakeClient();
    final store = QwenRealtimeCredentialStore(QwenRealtimeApi(client));

    await store.obtain();
    final refreshed = await store.obtain(forceRefresh: true);

    expect(client.calls, 2);
    expect(refreshed.token, 'st-test-2');
  });

  test('并发调用只会请求一次后台', () async {
    final client = _FakeClient();
    final store = QwenRealtimeCredentialStore(QwenRealtimeApi(client));

    final results = await Future.wait([
      store.obtain(),
      store.obtain(),
      store.obtain(),
    ]);

    expect(client.calls, 1);
    expect(results.map((item) => item.token).toSet(), {'st-test-1'});
  });

  test('缓存临近过期时自动续期', () async {
    final client = _FakeClient(expiresIn: 30);
    final store = QwenRealtimeCredentialStore(
      QwenRealtimeApi(client),
      refreshAheadSeconds: 60,
    );

    final first = await store.obtain();
    expect(first.remainingSeconds, lessThanOrEqualTo(60));

    await store.obtain();
    expect(client.calls, 2);
  });

  test('退出登录清理缓存后重新申请', () async {
    final client = _FakeClient();
    final store = QwenRealtimeCredentialStore(QwenRealtimeApi(client));

    await store.obtain();
    store.clear();
    final again = await store.obtain();

    expect(client.calls, 2);
    expect(again.token, 'st-test-2');
  });

  test('没有过期时间的凭证视为已过期', () {
    const credential = QwenRealtimeCredential(token: 'st-x');
    expect(credential.isExpired, isTrue);
    expect(credential.remainingSeconds, 0);
  });
}

class _FakeClient extends LiNaApiClient {
  _FakeClient({this.expiresIn = 1800}) : super(baseUrl: 'http://localhost');

  final int expiresIn;

  int calls = 0;
  String? path;
  Map<String, Object?>? body;

  @override
  Future<Map<String, dynamic>> post(
    String path, {
    Map<String, Object?>? data,
    bool useToken = true,
  }) async {
    calls += 1;
    this.path = path;
    body = data;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return <String, dynamic>{
      'code': 200,
      'msg': '操作成功',
      'data': <String, dynamic>{
        'model': 'qwen-audio-3.1-realtime-plus',
        'token': 'st-test-$calls',
        'tokenType': 'Bearer',
        'expiresAt': now + expiresIn,
        'expiresIn': expiresIn,
        'issuedAt': now,
        'websocketUrl':
            'wss://maas.qianwenaiapi.com/api-ws/v1/realtime'
            '?model=qwen-audio-3.1-realtime-plus',
      },
    };
  }
}
