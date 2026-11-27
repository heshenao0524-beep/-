import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/network/lina_api_client.dart';

void main() {
  late HttpServer server;
  late String baseUrl;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      final response = request.response..headers.contentType = ContentType.json;
      switch (request.uri.path) {
        case '/session-expired':
          response.write(
            jsonEncode({'code': 401, 'msg': '无效的会话，或者会话已过期，请重新登录。'}),
          );
        case '/session-expired-message':
          response.write(
            jsonEncode({'code': 500, 'msg': '无效的会话，或者会话已过期，请重新登录。'}),
          );
        case '/http-401':
          response.statusCode = HttpStatus.unauthorized;
          response.write('{}');
        default:
          response.write(jsonEncode({'code': 200}));
      }
      await response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
  });

  test('业务码 401：清 token、通知 UI 并抛会话过期异常', () async {
    final client = LiNaApiClient(baseUrl: baseUrl)
      ..authToken = 'token-before-expired';
    var notified = 0;
    client.onSessionExpired = () => notified++;

    await expectLater(
      client.get('/session-expired'),
      throwsA(isA<LiNaSessionExpiredException>()),
    );

    expect(notified, 1);
    expect(client.authToken, isNull);
  });

  test('业务码不是 401 但文案是会话过期：同样按过期处理', () async {
    final client = LiNaApiClient(baseUrl: baseUrl)
      ..authToken = 'token-before-expired';
    var notified = 0;
    client.onSessionExpired = () => notified++;

    await expectLater(
      client.get('/session-expired-message'),
      throwsA(isA<LiNaSessionExpiredException>()),
    );

    expect(notified, 1);
    expect(client.authToken, isNull);
  });

  test('HTTP 401：同样按会话过期处理', () async {
    final client = LiNaApiClient(baseUrl: baseUrl)..authToken = 'token';
    var notified = 0;
    client.onSessionExpired = () => notified++;

    await expectLater(
      client.get('/http-401'),
      throwsA(isA<LiNaSessionExpiredException>()),
    );

    expect(notified, 1);
    expect(client.authToken, isNull);
  });

  test('未携带 token 的登录请求返回 401：只报错，不触发全局跳转', () async {
    final client = LiNaApiClient(baseUrl: baseUrl)..authToken = 'keep-me';
    var notified = 0;
    client.onSessionExpired = () => notified++;

    await expectLater(
      client.post('/session-expired', useToken: false),
      throwsA(isA<LiNaSessionExpiredException>()),
    );

    expect(notified, 0);
    expect(client.authToken, 'keep-me');
  });

  test('本来就没有 token 的受保护请求返回 401：不触发全局跳转', () async {
    final client = LiNaApiClient(baseUrl: baseUrl);
    var notified = 0;
    client.onSessionExpired = () => notified++;

    await expectLater(
      client.get('/session-expired'),
      throwsA(isA<LiNaSessionExpiredException>()),
    );

    expect(notified, 0);
  });
}
