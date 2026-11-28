import 'dart:async';
import 'dart:io';

import 'package:flutter_lina/models/qwen_realtime_credential.dart';
import 'package:flutter_lina/voice/realtime/realtime_transport.dart';
import 'package:flutter_test/flutter_test.dart';

QwenRealtimeCredential cred(String token) => QwenRealtimeCredential(
  token: token,
  websocketUrl: 'wss://example.test/ws',
  expiresAt: 4102444800,
);

void main() {
  test('isCredentialRejection 不把端口号里的 401/403 当成凭证被拒', () {
    expect(isCredentialRejection(Exception('HTTP status 401')), isTrue);
    expect(
      isCredentialRejection(Exception('HTTP status 403 Forbidden')),
      isTrue,
    );
    expect(
      isCredentialRejection(
        Exception('SocketException: refused, address = x, port = 54013'),
      ),
      isFalse,
    );
  });

  group('connectWithCredentialRetry', () {
    test(
      'a rejected handshake refreshes the credential once and retries',
      () async {
        final forced = <bool>[];
        final tokens = <String>[];
        final result = await connectWithCredentialRetry<String>(
          fetch: ({bool forceRefresh = false}) async {
            forced.add(forceRefresh);
            return cred(forceRefresh ? 'new' : 'old');
          },
          open: (c) async {
            tokens.add(c.token);
            if (c.token == 'old') {
              throw const WebSocketException(
                "Connection to 'https://example.test:0/ws' was not upgraded to websocket",
              );
            }
            return 'ok';
          },
        );
        expect(result, 'ok');
        expect(forced, [false, true]);
        expect(tokens, ['old', 'new']);
      },
    );

    test('it retries only once', () async {
      var opens = 0;
      await expectLater(
        connectWithCredentialRetry<String>(
          fetch: ({bool forceRefresh = false}) async => cred('t'),
          open: (c) async {
            opens++;
            throw const WebSocketException('was not upgraded to websocket');
          },
        ),
        throwsA(isA<WebSocketException>()),
      );
      expect(opens, 2);
    });

    test('a network error is not retried', () async {
      var opens = 0;
      await expectLater(
        connectWithCredentialRetry<String>(
          fetch: ({bool forceRefresh = false}) async => cred('t'),
          open: (c) async {
            opens++;
            throw const SocketException('Connection refused');
          },
        ),
        throwsA(isA<SocketException>()),
      );
      expect(opens, 1);
    });

    test(
      'a handshake that never answers times out, and a late socket is closed',
      () async {
        final late = Completer<String>();
        final closed = <String>[];
        await expectLater(
          connectWithCredentialRetry<String>(
            fetch: ({bool forceRefresh = false}) async => cred('t'),
            open: (c) => late.future,
            timeout: const Duration(milliseconds: 20),
            onLate: closed.add,
          ),
          throwsA(isA<TimeoutException>()),
        );
        late.complete('socket');
        await Future<void>.delayed(Duration.zero);
        expect(closed, ['socket']);
      },
    );
  });
}
