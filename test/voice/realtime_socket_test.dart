import 'dart:async';
import 'dart:io';

import 'package:flutter_lina/models/qwen_realtime_credential.dart';
import 'package:flutter_lina/voice/realtime/realtime_socket.dart';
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
  test('地址里的模型换成指定模型，凭证放进 Authorization 头', () async {
    final seen = <Uri>[];
    final auth = <String>[];
    final transport = await openQwenSocket(
      credential: const QwenRealtimeCredential(
        token: 'st-abc',
        websocketUrl:
            'wss://h.test/api-ws/v1/realtime?model=qwen-audio-3.1-realtime-plus',
      ),
      model: 'qwen-audio-3.1-realtime-flash',
      dial: (uri, authorization) async {
        seen.add(uri);
        auth.add(authorization);
        return _FakeSocket();
      },
    );
    expect(seen.single.host, 'h.test');
    expect(seen.single.path, '/api-ws/v1/realtime');
    expect(seen.single.queryParameters['model'], 'qwen-audio-3.1-realtime-flash');
    expect(auth.single, 'Bearer st-abc');
    await transport.close();
  });

  test('applyRealtimeModel 保留地址里的其他参数', () {
    expect(
      applyRealtimeModel('wss://h.test/api-ws/v1/realtime?model=a&x=1', 'b'),
      'wss://h.test/api-ws/v1/realtime?model=b&x=1',
    );
  });
}