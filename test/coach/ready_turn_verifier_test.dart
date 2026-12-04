import 'package:flutter_lina/coach/ready_turn.dart';
import 'package:flutter_lina/voice/live/live_chat_client.dart';
import 'package:flutter_test/flutter_test.dart';

import '../voice/fake_transport.dart';

void main() {
  late List<FakeTransport> sockets;
  late ReadyTurnVerifier verifier;
  setUp(() {
    sockets = [];
    verifier = ReadyTurnVerifier(
      createClient: () {
        final socket = FakeTransport();
        sockets.add(socket);
        return LiveChatClient(
          instructions: '只作语义判定',
          tools: const [],
          onToolCall: (_, _) async => {},
          transportFactory: transportFor(socket),
          credentialFetch: stubCredential,
        );
      },
    );
  });
  tearDown(() => verifier.reset());
  Future<void> tick() => Future<void>.delayed(Duration.zero);

  test('预热只握手；答复抢在握手前也只建一次，一轮一连接', () async {
    verifier.prime();
    verifier.prime();
    final first = verifier.decide('就位了', '准备好了吗？');
    await tick();
    final s = sockets.single;
    expect(s.sentOf('session.update'), hasLength(1));
    expect(s.sentOf('session.item.create'), hasLength(1));
    s.subtitle('{"判定":"同意"}');
    expect(await first, ReadyDecision.confirm);
    expect(s.closed, isTrue);
    verifier.prime();
    await tick();
    expect(sockets, hasLength(2));
    expect(sockets.last.sentOf('session.item.create'), isEmpty);
    expect(sockets.last.sentOf('session.input_audio.append'), isEmpty);
    verifier.reset();
    await tick();
    expect(sockets.last.closed, isTrue);
  });

  test('撤销等待中的判定；晚到的肯定不流进下一轮', () async {
    final old = verifier.decide('可以', '现在开始？');
    final failed = expectLater(old, throwsA(anything));
    await tick();
    verifier.reset();
    await failed;
    final next = verifier.decide('我说的是他准备好了', '准备好了吗？');
    await tick();
    sockets.first.subtitle('{"判定":"同意"}');
    sockets.last.subtitle('{"判定":"对话"}');
    expect(await next, ReadyDecision.converse);
    expect(sockets.every((s) => s.closed), isTrue);
  });
}
