import 'dart:async';
import 'dart:convert';
import 'package:flutter_lina/voice/omni/coach_voice.dart';
import 'fake_transport.dart';

/// A Realtime wire that acknowledges the shared identity and supports native
/// (response_id, call_id) correlation. No audio clock or cloud connection.
class OmniTransport extends FakeTransport {
  OmniTransport() : super(autoReply: false);
  int _seq = 0;

  @override
  Stream<String> get messages {
    scheduleMicrotask(
      () => emit('session.created', {
        'session': {'model': coachRealtimeModel},
      }),
    );
    return super.messages;
  }

  @override
  void send(String raw) {
    super.send(raw);
    if (jsonDecode(raw)['type'] == 'session.update') {
      scheduleMicrotask(
        () => emit('session.updated', {
          'session': {'model': coachRealtimeModel, 'voice': coachRealtimeVoice},
        }),
      );
    }
  }

  Future<Map> workout() async {
    final id = 'q${++_seq}';
    emit('response.created', {
      'response': {'id': id},
    });
    emit('response.function_call_arguments.done', {
      'response_id': id,
      'call_id': id,
      'name': 'get_current_workout',
      'arguments': '{}',
    });
    emit('response.done', {
      'response': {'id': id, 'status': 'completed'},
    });
    await Future<void>.delayed(Duration.zero);
    final output = sentOf(
      'conversation.item.create',
    ).map((e) => e['item'] as Map).singleWhere((i) => i['call_id'] == id);
    return jsonDecode(output['output']) as Map;
  }

  void speak(String id) {
    emit('response.created', {
      'response': {'id': id},
    });
    emit('response.audio.delta', {'response_id': id, 'delta': 'AQI='});
    emit('response.done', {
      'response': {'id': id, 'status': 'completed'},
    });
  }
}
