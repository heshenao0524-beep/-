import 'dart:typed_data';
import 'dart:async';
import 'dart:convert';

import 'package:flutter_lina/voice/qwen_realtime_client.dart';
import 'package:flutter_lina/voice/realtime/realtime_transport.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeTransport implements RealtimeTransport {
  final incoming = StreamController<String>();
  final sent = <Map<String, dynamic>>[];

  @override
  Stream<String> get messages => incoming.stream;
  @override
  void send(String json) => sent.add(jsonDecode(json) as Map<String, dynamic>);
  @override
  Future<void> close() async {}

  void push(Map<String, Object?> e) => incoming.add(jsonEncode(e));
  List<Map<String, dynamic>> ofType(String t) =>
      sent.where((e) => e['type'] == t).toList();
}

Future<void> tick([int n = 1]) async {
  for (var i = 0; i < n; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late FakeTransport transport;

  QwenRealtimeClient client({
    String? instructions,
    List<Map<String, Object?>> tools = const [],
    Future<Map<String, Object?>> Function(String, Map<String, Object?>)? onTool,
  }) => QwenRealtimeClient(
    instructions: instructions,
    tools: tools,
    onToolCall: onTool,
    transportFactory: () async => transport,
  );

  setUp(() => transport = FakeTransport());

  /// 模拟服务端：握手后立即就绪。
  Future<String> ask(QwenRealtimeClient c, String text) {
    final f = c.askText(text);
    unawaited(() async {
      await tick(2);
      transport.push({'type': 'session.created'});
    }());
    return f;
  }

  test(
    'without options it behaves as before: default prompt, no tools',
    () async {
      final c = client();
      final f = ask(c, '你好');
      await tick(5);
      final update = transport.ofType('session.update').single;
      expect(update['session']['instructions'], contains('你是 Lina'));
      expect(update['session'].containsKey('tools'), isFalse);
      transport.push({'type': 'response.text.delta', 'delta': '你好呀'});
      transport.push({'type': 'response.done'});
      expect(await f, '你好呀');
      await c.dispose();
    },
  );

  test('a custom prompt and the tools reach the session', () async {
    final c = client(
      instructions: '你是 Lina，他叫小雨。',
      tools: const [
        {'type': 'function', 'name': 'save_preference'},
      ],
    );
    final f = ask(c, '你好');
    await tick(5);
    final s = transport.ofType('session.update').single['session'];
    expect(s['instructions'], '你是 Lina，他叫小雨。');
    expect(s['tools'], hasLength(1));
    transport.push({'type': 'response.text.delta', 'delta': 'x'});
    transport.push({'type': 'response.done'});
    await f;
    await c.dispose();
  });

  test(
    'a tool call is handled, its result goes back, and the reply follows',
    () async {
      final calls = <String>[];
      final c = client(
        tools: const [
          {'type': 'function', 'name': 'save_preference'},
        ],
        onTool: (name, args) async {
          calls.add('$name:${args['text']}');
          return {'ok': true};
        },
      );
      final f = ask(c, '以后少说点');
      await tick(5);
      // 第一轮：模型只发起工具调用，没有文字。
      transport.push({
        'type': 'response.function_call_arguments.done',
        'call_id': 'c1',
        'name': 'save_preference',
        'arguments': '{"text":"少说点"}',
      });
      transport.push({
        'type': 'response.done',
        'response': {'output': []},
      });
      await tick(5);
      expect(calls, ['save_preference:少说点']);
      final out = transport.ofType('conversation.item.create').last['item'];
      expect(out['type'], 'function_call_output');
      expect(out['call_id'], 'c1');
      expect(jsonDecode(out['output'] as String), {'ok': true});
      expect(
        transport.ofType('response.create'),
        hasLength(2),
        reason: '回传结果后要再触发一次回复',
      );
      // 第二轮：真正的文字回复。
      transport.push({'type': 'response.text.delta', 'delta': '好的，我记下了'});
      transport.push({'type': 'response.done'});
      expect(await f, '好的，我记下了', reason: '第一轮没有文字不能当成失败');
      await c.dispose();
    },
  );

  test(
    'a throwing tool handler reports failure to the model instead of hanging',
    () async {
      final c = client(onTool: (name, args) async => throw StateError('disk'));
      final f = ask(c, 'x');
      await tick(5);
      transport.push({
        'type': 'response.function_call_arguments.done',
        'call_id': 'c1',
        'name': 'save_body_status',
        'arguments': '{"text":"膝盖疼"}',
      });
      transport.push({'type': 'response.done'});
      await tick(5);
      final out = transport.ofType('conversation.item.create').last['item'];
      expect(jsonDecode(out['output'] as String)['ok'], false);
      transport.push({'type': 'response.text.delta', 'delta': '这次没记成'});
      transport.push({'type': 'response.done'});
      expect(await f, '这次没记成');
      await c.dispose();
    },
  );

  test('tool calls are ignored when no handler is given', () async {
    final c = client();
    final f = ask(c, 'x');
    await tick(5);
    transport.push({
      'type': 'response.function_call_arguments.done',
      'call_id': 'c1',
      'name': 'save_preference',
      'arguments': '{}',
    });
    await tick(3);
    expect(
      transport
          .ofType('conversation.item.create')
          .where((e) => e['item']['type'] == 'function_call_output'),
      isEmpty,
    );
    transport.push({'type': 'response.text.delta', 'delta': 'ok'});
    transport.push({'type': 'response.done'});
    expect(await f, 'ok');
    await c.dispose();
  });

  test('a malformed tool call is skipped', () async {
    var called = 0;
    final c = client(
      onTool: (n, a) async {
        called++;
        return {'ok': true};
      },
    );
    final f = ask(c, 'x');
    await tick(5);
    transport.push({
      'type': 'response.function_call_arguments.done',
      'call_id': '',
      'name': 'save_preference',
    });
    await tick(3);
    expect(called, 0);
    transport.push({'type': 'response.text.delta', 'delta': 'ok'});
    transport.push({'type': 'response.done'});
    await f;
    await c.dispose();
  });

  test('an empty reply with no tool call is still an error', () async {
    final c = client();
    final f = ask(c, 'x');
    await tick(5);
    transport.push({'type': 'response.done'});
    await expectLater(f, throwsA(isA<FormatException>()));
    await c.dispose();
  });

  group('speaking the reply in Lina\'s own voice', () {
    test(
      'asking with speak requests audio for that reply and plays it',
      () async {
        final c = client();
        final played = <Uint8List>[];
        final f = c.askText('你好', speak: played.add);
        await tick(2);
        transport.push({'type': 'session.created'});
        await tick(5);
        final create = transport.ofType('response.create').single;
        expect(create['response']['modalities'], ['audio', 'text']);
        transport.push({
          'type': 'response.audio_transcript.delta',
          'delta': '你好呀',
        });
        transport.push({
          'type': 'response.audio.delta',
          'delta': base64Encode([1, 2, 3, 4]),
        });
        transport.push({'type': 'response.done'});
        expect(await f, '你好呀');
        expect(played.single, [1, 2, 3, 4]);
        await c.dispose();
      },
    );

    test('without speak no audio is requested', () async {
      final c = client();
      final f = ask(c, '你好');
      await tick(5);
      expect(
        transport.ofType('response.create').single.containsKey('response'),
        isFalse,
      );
      transport.push({'type': 'response.text.delta', 'delta': '好'});
      transport.push({'type': 'response.done'});
      await f;
      await c.dispose();
    });

    test('the reply after a tool call is spoken too', () async {
      final c = client(onTool: (n, a) async => {'ok': true});
      final played = <Uint8List>[];
      final f = c.askText('记一下', speak: played.add);
      await tick(2);
      transport.push({'type': 'session.created'});
      await tick(5);
      transport.push({
        'type': 'response.function_call_arguments.done',
        'call_id': 'c1',
        'name': 'save_preference',
        'arguments': '{"text":"x"}',
      });
      transport.push({'type': 'response.done'});
      await tick(5);
      final creates = transport.ofType('response.create');
      expect(creates, hasLength(2));
      expect(creates.last['response']['modalities'], ['audio', 'text']);
      transport.push({
        'type': 'response.audio_transcript.delta',
        'delta': '记住了',
      });
      transport.push({
        'type': 'response.audio.delta',
        'delta': base64Encode([9, 9]),
      });
      transport.push({'type': 'response.done'});
      expect(await f, '记住了');
      expect(played, hasLength(1));
      await c.dispose();
    });

    test('a later typed message does not speak with the old player', () async {
      final c = client();
      final played = <Uint8List>[];
      final f1 = c.askText('一', speak: played.add);
      await tick(2);
      transport.push({'type': 'session.created'});
      await tick(5);
      transport.push({'type': 'response.audio_transcript.delta', 'delta': 'a'});
      transport.push({'type': 'response.done'});
      await f1;
      final f2 = c.askText('二');
      await tick(5);
      transport.push({'type': 'response.text.delta', 'delta': 'b'});
      transport.push({
        'type': 'response.audio.delta',
        'delta': base64Encode([5, 5]),
      });
      transport.push({'type': 'response.done'});
      await f2;
      expect(played, isEmpty);
      await c.dispose();
    });
  });

  group('concurrent use', () {
    test(
      'two questions at once share one connection and do not overwrite',
      () async {
        var made = 0;
        final c = QwenRealtimeClient(
          transportFactory: () async {
            made++;
            return transport;
          },
        );
        final f1 = c.askText('一');
        final f2 = c.askText('二');
        await tick(5);
        transport.push({'type': 'session.created'});
        await tick(5);
        expect(made, 1, reason: '并发提问只建一条连接');
        // 第二个问题要等第一个答完才发出。
        expect(transport.ofType('response.create'), hasLength(1));
        transport.push({'type': 'response.text.delta', 'delta': '答一'});
        transport.push({'type': 'response.done'});
        expect(await f1, '答一');
        await tick(5);
        expect(transport.ofType('response.create'), hasLength(2));
        transport.push({'type': 'response.text.delta', 'delta': '答二'});
        transport.push({'type': 'response.done'});
        expect(await f2, '答二');
        await c.dispose();
      },
    );
  });
}
