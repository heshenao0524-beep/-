import '../../tool/diagnostics/legacy_live/legacy_socket.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter_lina/models/qwen_live_credential.dart';
import '../../tool/diagnostics/legacy_live/live_endpoint.dart';
import 'package:flutter_lina/voice/live/live_socket.dart';
import 'package:flutter_test/flutter_test.dart';

/// 只为了拿到一个 WebSocket 实例；不会被真的用。
class _FakeSocket implements WebSocket {
  final closed = Completer<void>();

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    closed.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  test('千问平台旧地址的临时 Bearer 凭证升级为同主机 Live 网关', () async {
    final transport = await openQwenSocket(
      credential: const QwenLiveCredential(
        model: 'qwen-audio-3.1-realtime-plus',
        token: 'st-test',
        websocketUrl:
            'wss://maas.qianwenaiapi.com/api-ws/v1/realtime?model=qwen-audio-3.1-realtime-plus',
      ),
      model: liveVoiceModel,
      dial: (uri, auth) async {
        expect(uri.toString(), qianwenLiveUrl);
        expect(auth, 'Bearer st-test');
        return _FakeSocket();
      },
    );
    expect(transport, isA<LiveTransport>());
    await transport.close();
  });

  test('旧地址仅接受同源且符合要求的临时凭证', () async {
    const origin = 'wss://maas.qianwenaiapi.com';
    const path = '/api-ws/v1/realtime';
    for (final (endpoint, token, tokenType) in [
      ('$origin$path', 'sk-example', 'Bearer'),
      ('$origin$path', 'st-example', 'Basic'),
      ('$origin:443$path', 'st-example', 'Bearer'),
      ('$origin:444$path', 'st-example', 'Bearer'),
      ('$origin$path#fragment', 'st-example', 'Bearer'),
      ('wss://@maas.qianwenaiapi.com$path', 'st-example', 'Bearer'),
      ('wss://maas.qianwenaiapi.com.example.org$path', 'st-example', 'Bearer'),
      ('wss://dashscope.aliyuncs.com$path', 'st-example', 'Bearer'),
      ('wss://h.test$path', 'st-example', 'Bearer'),
    ]) {
      await expectLater(
        openQwenSocket(
          credential: QwenLiveCredential(
            token: token,
            tokenType: tokenType,
            websocketUrl: endpoint,
          ),
          model: liveVoiceModel,
          dial: (_, _) => throw StateError('must not dial'),
        ),
        throwsFormatException,
        reason: endpoint,
      );
    }
  });

  test('非 Live 模型名一律拒绝建连', () async {
    await expectLater(
      openQwenSocket(
        credential: const QwenLiveCredential(
          token: 'st-abc',
          websocketUrl: qianwenLiveUrl,
        ),
        model: 'qwen-audio-3.1-realtime-flash',
        dial: (_, _) => throw StateError('must not dial'),
      ),
      throwsFormatException,
    );
  });
}
