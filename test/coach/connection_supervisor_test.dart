import 'dart:async';

import 'package:flutter_lina/coach/coach_link.dart';
import 'package:flutter_lina/coach/connection_supervisor.dart';
import 'package:flutter_lina/voice/realtime/realtime_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> pump() => Future<void>.delayed(Duration.zero);

void main() {
  late StreamController<BridgeEvent> events;
  late List<CoachLink> links;
  late List<String> log;
  late int reconnectCalls;
  late int failFirst;

  ConnectionSupervisor make({int maxAttempts = 3}) {
    return ConnectionSupervisor(
      events: events.stream,
      maxAttempts: maxAttempts,
      delay: (_) async {},
      onLink: links.add,
      onDisconnectedTone: () => log.add('tone'),
      onRecovered: () => log.add('recovered'),
      reconnect: () async {
        reconnectCalls++;
        if (reconnectCalls <= failFirst) throw StateError('still down');
      },
    );
  }

  setUp(() {
    events = StreamController<BridgeEvent>.broadcast();
    links = [];
    log = [];
    reconnectCalls = 0;
    failFirst = 0;
  });

  test(
    'a drop plays one tone, reconnects and tells the page to resume',
    () async {
      final s = make()..markReady();
      events.add(const Disconnected('closed'));
      await pump();
      await pump();
      expect(links, [CoachLink.ready, CoachLink.reconnecting, CoachLink.ready]);
      expect(log, ['tone', 'recovered']);
      expect(reconnectCalls, 1);
      await s.dispose();
    },
  );

  test('retries up to the limit, then gives up as unavailable', () async {
    failFirst = 99;
    final s = make(maxAttempts: 3)..markReady();
    events.add(const Disconnected('closed'));
    await pump();
    await pump();
    expect(reconnectCalls, 3);
    expect(s.link, CoachLink.unavailable);
    expect(log, ['tone']);
    await s.dispose();
  });

  test('recovers on a later attempt', () async {
    failFirst = 2;
    final s = make()..markReady();
    events.add(const Disconnected('closed'));
    await pump();
    await pump();
    expect(reconnectCalls, 3);
    expect(s.link, CoachLink.ready);
    expect(log, ['tone', 'recovered']);
    await s.dispose();
  });

  test('a second drop while retrying is ignored', () async {
    final gate = Completer<void>();
    final s = ConnectionSupervisor(
      events: events.stream,
      delay: (_) async {},
      onLink: links.add,
      onDisconnectedTone: () => log.add('tone'),
      reconnect: () => gate.future,
    )..markReady();
    events.add(const Disconnected('a'));
    await pump();
    events.add(const Disconnected('b'));
    await pump();
    expect(log, ['tone']);
    gate.complete();
    await pump();
    await s.dispose();
  });

  test('drops before the first connection do not trigger recovery', () async {
    final s = make()..markConnecting();
    events.add(const Disconnected('closed'));
    await pump();
    expect(reconnectCalls, 0);
    expect(log, isEmpty);
    await s.dispose();
  });

  test('a drop while connecting is not lost for later drops', () async {
    // 连接中的 Disconnected 交给连接流程处理，不重复重连；连上后再断仍然要恢复。
    final s = make()..markConnecting();
    events.add(const Disconnected('dead before ready'));
    events.add(const Disconnected('send failed'));
    await pump();
    expect(reconnectCalls, 0);
    expect(links, [CoachLink.connecting]);
    s.markReady();
    events.add(const Disconnected('closed'));
    await pump();
    await pump();
    expect(reconnectCalls, 1);
    expect(s.link, CoachLink.ready);
    await s.dispose();
  });

  test('a drop while a manual reconnect runs does not start another', () async {
    failFirst = 99;
    final s = make(maxAttempts: 1)..markReady();
    events.add(const Disconnected('closed'));
    await pump();
    await pump();
    expect(s.link, CoachLink.unavailable);
    final before = reconnectCalls;
    final f = s.retryNow();
    events.add(const Disconnected('old connection closing'));
    await f;
    expect(reconnectCalls - before, 1);
    await s.dispose();
  });

  test('nothing happens after dispose', () async {
    final s = make()..markReady();
    await s.dispose();
    events.add(const Disconnected('closed'));
    await pump();
    expect(reconnectCalls, 0);
  });

  test('labels: only problems are flagged as warnings', () {
    expect(CoachLink.idle.label, isNull);
    expect(CoachLink.ready.isWarning, isFalse);
    expect(CoachLink.reconnecting.isWarning, isTrue);
    expect(CoachLink.unavailable.isWarning, isTrue);
    expect(CoachLink.reconnecting.label, contains('计数不受影响'));
  });

  group('retryNow (the user taps reconnect)', () {
    test('after the automatic retries ran out, one more round works', () async {
      failFirst = 3; // 自动三次都失败
      final s = make()..markReady();
      events.add(const Disconnected('closed'));
      await pump();
      await pump();
      expect(links.last, CoachLink.unavailable);
      failFirst = 0; // 网络好了
      await s.retryNow();
      expect(links.last, CoachLink.ready);
      expect(log, ['tone', 'recovered'], reason: '手动重连不再响提示音');
      await s.dispose();
    });

    test('if it still fails it goes back to unavailable', () async {
      failFirst = 99;
      final s = make()..markReady();
      events.add(const Disconnected('closed'));
      await pump();
      await pump();
      await s.retryNow();
      expect(links.last, CoachLink.unavailable);
      expect(reconnectCalls, 6, reason: '自动 3 次 + 手动 3 次');
      await s.dispose();
    });

    test('tapping twice at once does not start two rounds', () async {
      failFirst = 99;
      final s = make(maxAttempts: 1)..markReady();
      events.add(const Disconnected('closed'));
      await pump();
      await pump();
      final before = reconnectCalls;
      await Future.wait([s.retryNow(), s.retryNow()]);
      expect(reconnectCalls - before, 1);
      await s.dispose();
    });
  });
}
