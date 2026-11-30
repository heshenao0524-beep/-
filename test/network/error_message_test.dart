import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/network/lina_api_client.dart';

/// 接口报错的文案是直接弹给用户看的（各页面 `error.toString()`），
/// 不能出现“系统接口404异常”这种技术词。
void main() {
  late HttpServer server;
  late String baseUrl;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      // 真机上后端网关对没上线的路由返回的就是这个。
      request.response
        ..statusCode = int.parse(request.uri.path.substring(1))
        ..headers.contentType = ContentType.json;
      request.response.write('{"msg":"资源不存在","code":404}');
      await request.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
  });

  Future<LiNaRequestException> fail(String path) async {
    try {
      await LiNaApiClient(baseUrl: baseUrl).get(path);
    } on LiNaRequestException catch (e) {
      return e;
    }
    throw StateError('应该抛异常');
  }

  test('HTTP 404 reads as plain words, with the status kept on the exception', () async {
    final e = await fail('/404');
    expect(e.message, '这个功能服务器还没准备好，稍后再试');
    expect(e.code, 404);
    expect(e.message, isNot(contains('404')));
    expect(e.message, isNot(contains('接口')));
  });

  test('HTTP 500 reads as plain words', () async {
    final e = await fail('/500');
    expect(e.message, '服务器出了点问题，稍后再试');
    expect(e.code, 500);
  });

  test('other statuses read as plain words too', () async {
    final e = await fail('/418');
    expect(e.message, '服务暂时不可用，稍后再试');
    expect(e.code, 418);
  });
}
