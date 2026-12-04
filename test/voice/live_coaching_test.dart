import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_lina/coach/coach_session.dart';
import 'package:flutter_lina/coach/orchestrator.dart';
import 'package:flutter_lina/coach/perception_event.dart';
import 'package:flutter_lina/coach/ready_turn.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/models/qwen_live_credential.dart';
import 'package:flutter_lina/voice/live/live_endpoint.dart';
import 'package:flutter_lina/voice/live/qwen_live_bridge.dart';
import 'package:flutter_lina/voice/live/live_bridge.dart';
import 'package:flutter_lina/voice/live/live_chat_client.dart';
import 'package:flutter_lina/voice/live/live_session.dart';
import 'package:flutter_lina/voice/live/live_socket.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_transport.dart';
import '../support/coach_data_fixture.dart';
import 'package:flutter_lina/coach/coach_tools.dart';
import 'qwen_live_bridge_test.dart' show FakeSink;

typedef _Wire = FakeTransport;

Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Live foreground queries and records body data once, without changing exercise load', () async {
    final w=_Wire(), f=CoachDataFixture();
    final b=QwenLiveBridge(transportFactory:transportFor(w),audioSink:FakeSink(),credentialFetch:stubCredential);
    final m=TrainingStateMachine(initial:TrainingState.guiding);
    final o=Orchestrator(bridge:b,machine:m)..weightKg=15;
    final coach=CoachSession(bridge:b,machine:m,orchestrator:o,dataTools:f.session());
    addTearDown(() async {await coach.dispose();await b.close();});
    await b.connect(systemPrompt:'带教',tools:trainingTools);
    coach.startSet(targetReps:12,weightKg:15);
    coach.onPerception(const RepPhaseEvent(0,phase:RepPhase.peak,repIndex:1));
    coach.onPerception(const FormErrorEvent(1,errorType:'耸肩',repIndex:1));
    final tools=((w.sentOf('session.update').single['session'] as Map)['tools'] as List).map((t)=>t['name']);
    expect(tools,containsAll(['query_schedule_plan','query_training_records','query_user_profile','query_memories_and_settings','record_body_metrics']));
    w.tool('save',name:'record_body_metrics',args:'{"weight_kg":65}');
    w.tool('save',name:'record_body_metrics',args:'{"weight_kg":65}');
    await wait(10);
    w.tool('read',name:'query_user_profile',args:'{"topic":"body_metrics"}');
    await wait(10);
    w.tool('live',name:'query_training_records',args:'{"topic":"live_session"}');
    await wait(10);
    final results={for(final item in w.sentOf('session.item.create').map((e)=>e['item'] as Map)) if(item['type']=='function_call_output') item['call_id']:jsonDecode(item['output'])};
    expect(results['live']['items'].single['set_observations'],[{'label':'耸肩','count':1,'disputed':false}]);
    expect(f.writes,1);expect(results['save']['status'],'saved');expect(results['read']['items'].single['weight_kg'],65);expect(o.weightKg,15);expect(m.state,TrainingState.guiding);
    expect(w.sentOf('response.create'),isEmpty);
  });

  test('spoken Live sessions keep Qingyou style across prompt updates', () async {
    final wire = _Wire();
    final bridge = QwenLiveBridge(
      audioSink: FakeSink(),
      transportFactory: transportFor(wire),
      credentialFetch: stubCredential,
      voice: '',
    );
    addTearDown(bridge.close);
    await bridge.connect(systemPrompt: '训练开场', tools: []);
    await bridge.rollover('下一动作');

    final updates = wire.sentOf('session.update');
    expect(updates, hasLength(2));
    final first = updates.first['session'] as Map;
    final second = updates.last['session'] as Map;
    expect(first['instructions'], contains('训练开场'));
    expect(second['instructions'], contains('下一动作'));
    for (final session in [first, second]) {
      expect(session['voice'], 'qingyou');
      expect(session['instructions'], contains('倒数不拔高嗓门'));
    }
  });

  test('Live chat can use Qingyou without changing the silent verifier', () async {
    for (final voice in ['', null, 'default']) {
      final wire = _Wire();
      final client = LiveChatClient(
        instructions: '原有提示',
        tools: [],
        onToolCall: (_, _) async => {},
        transportFactory: transportFor(wire),
        credentialFetch: stubCredential,
        voice: voice,
      );
      addTearDown(client.dispose);
      await client.warmUp();
      final session = wire.sentOf('session.update').single['session'] as Map;
      expect(session['voice'], voice == '' ? 'qingyou' : isNull);
      expect(
        session['instructions'],
        voice == '' ? contains('声音连贯性') : '原有提示',
      );
    }
  });

  test('a rejected Live voice falls back without Qingyou style', () async {
    final rejected = _Wire()
      ..sessionError = {
        'type': 'invalid_request_error',
        'code': 'invalid_voice',
        'message': 'Unsupported voice',
      };
    final fallback = _Wire();
    var opens = 0;
    final bridge = QwenLiveBridge(
      audioSink: FakeSink(),
      transportFactory: ({required credential, required model}) async =>
          opens++ == 0 ? rejected : fallback,
      credentialFetch: stubCredential,
      voice: '',
    );
    addTearDown(bridge.close);
    await bridge.connect(systemPrompt: '原有提示', tools: []);

    final session = fallback.sentOf('session.update').single['session'] as Map;
    expect(opens, 2);
    expect(session.containsKey('voice'), isFalse);
    expect(session['instructions'], '原有提示');
  });

  test('spoken page cue keeps ownership when its first PCM trails subtitles', () async {
    final w = _Wire(), sink = FakeSink();
    final b = QwenLiveBridge(audioSink: sink,
      transportFactory: transportFor(w), credentialFetch: stubCredential);
    addTearDown(b.close);
    await b.connect(systemPrompt: 'Lina', tools: []);
    b.setListenMode(ListenMode.readyTurn);
    var starts = 0;
    b.sendObservation('摆好手机了吗？', respond: true, fromPage: true,
      priority: ObservationPriority.high, onPlaybackStart: (_) => starts++);
    expect(w.prompts.single, contains('请现在用声音带领用户'));
    w.emit('session.output_transcript.delta', {'delta': '摆好手机了吗？'});
    await wait(740); // old 550ms deadline closed the cue, muting its actual PCM
    expect(starts, 0);
    w.emit('session.output_audio.delta', {'delta': base64Encode(Uint8List(960)..fillRange(0, 960, 16))});
    await wait(0);
    expect(starts, 1);
    expect(sink.written, 1);
  });

  test('silent verifier commits only a complete envelope, before the PCM tail', () async {
    final w = _Wire();
    final v = ReadyTurnVerifier(createClient: () => LiveChatClient(
      instructions: '', tools: [], onToolCall: (_, _) async => {},
      transportFactory: transportFor(w), credentialFetch: stubCredential));
    addTearDown(v.reset);
    var returned = false;
    final result = v.decide('就位，可以开始了。', '准备好了吗？').then((v) {
      returned = true;
      return v;
    });
    await wait(0);
    w.voice('{"判定":"同意"', 0);
    await wait(0);
    expect(returned, false);
    w.emit('session.output_transcript.delta', {'delta': '}'});
    expect(await result.timeout(const Duration(milliseconds: 300)), ReadyDecision.confirm);
    expect(w.closed, true);
  });

  test('a counted beat is not a new unsolicited reply; interruption still flushes immediately', () async {
    final w = _Wire(), sink = FakeSink();
    final b = QwenLiveBridge(audioSink: sink,
      transportFactory: transportFor(w), credentialFetch: stubCredential);
    addTearDown(b.close);
    final events = <BridgeEvent>[];
    final sub = b.events.listen(events.add);
    addTearDown(sub.cancel);
    await b.connect(systemPrompt: '', tools: []);
    b.setListenMode(ListenMode.countdown);
    b.sendObservation('接住确认，再带倒数', respond: true, priority: ObservationPriority.high);
    w.voice('好，那我们开始。', 20);
    await wait(850);
    w.voice('三，', 880);
    await wait(0);
    expect(sink.written, 2);
    expect(events.whereType<CoachAudioStart>(), hasLength(1));
    final flushed = sink.flushed;
    w.input('等一下', 920);
    expect(sink.flushed, greaterThan(flushed));
  });

  test('ordinary Live ASR never cuts the foreground, even with overlapping uplink', () async {
    final w = _Wire(), sink = FakeSink();
    final b = QwenLiveBridge(audioSink: sink,
      transportFactory: transportFor(w), credentialFetch: stubCredential);
    addTearDown(b.close);
    final events = <BridgeEvent>[];
    final sub = b.events.listen(events.add);
    addTearDown(sub.cancel);
    await b.connect(systemPrompt: '', tools: []);
    final quiet = Uint8List(640);
    final speech = Uint8List(640)..fillRange(0, 640, 40);
    b.pushMicAudio(speech);
    for (var i = 0; i < 14; i++) {
      b.pushMicAudio(quiet);
      await wait(20);
    }
    w.voice('我听到了。', 6100);
    w.input('我想热身。', 8056); // provider ASR timestamp can follow the output it caused
    w.voice('先走两步。', 6500);
    await wait(0);
    expect(sink.flushed, 0);
    expect(sink.written, 2);
    expect(events.whereType<CoachAudioStart>(), hasLength(1));
    b.pushMicAudio(speech);
    w.input('等一下', 8200);
    w.voice('我们可以换个话题。', 6700);
    expect(sink.flushed, 0);
    expect(sink.written, 3);
    await wait(650);
    expect(events.whereType<UserSpeechStart>(), hasLength(1));
    expect(events.whereType<UserTranscript>().single.text, '我想热身。等一下');
  });
  test('a native answer can repeat itself on request before delayed ASR arrives', () async {
    final w = _Wire(), sink = FakeSink();
    final b = QwenLiveBridge(audioSink: sink, transportFactory: transportFor(w), credentialFetch: stubCredential);
    addTearDown(b.close);
    await b.connect(systemPrompt: '', tools: []);
    const answer = '我们先来看一下座椅的位置，再一起慢慢调整。';
    w.voice(answer, 0);
    await wait(650);
    w.voice(answer, 800);
    expect(sink.written, 2);
    expect(sink.flushed, 0);
  });

  test('queued speech catches up only on overdue quiet media, without an ASR event', () async {
    final w = _Wire(), sink = FakeSink();
    final b = QwenLiveBridge(audioSink: sink, nowMs: () => 0,
      transportFactory: transportFor(w), credentialFetch: stubCredential);
    addTearDown(b.close);
    await b.connect(systemPrompt: '', tools: []);
    var media = 0;
    void pcm(bool voice) {
      final bytes = Uint8List(960);
      if (voice) bytes.fillRange(0, 960, 16);
      w.emit('session.output_audio.delta', {'start_ms': media, 'end_ms': media+20,
        'delta': base64Encode(bytes)});
      media += 20;
    }
    pcm(false); // clock anchor, then simulate a network stall and catch-up burst
    await wait(720);
    w.emit('session.output_transcript.delta', {'delta':'先给你讲讲动作。'});
    for (int i=0; i<26; i++) { pcm(true); }
    expect(sink.flushed, 0);
    pcm(false); expect(sink.flushed, 0);
    pcm(false); expect(sink.flushed, 1);
    final before = sink.written;
    pcm(true); expect(sink.written, before+1); // no cancel/reconnect or lost new speech
    expect(w.prompts, isEmpty);
  });

  for (final stage in [TrainingState.prepareDemo, TrainingState.prepareCameraGuide,
      TrainingState.resting, TrainingState.forcedPause]) {
    test('Live $stage: respond to actual audio once, without a second page prompt', () async {
      final w = _Wire(), sink = FakeSink();
      final b = QwenLiveBridge(audioSink: sink, transportFactory: transportFor(w), credentialFetch: stubCredential);
      final machine = TrainingStateMachine(initial: stage);
      final coach = CoachSession(bridge: b, machine: machine,
          orchestrator: Orchestrator(bridge: b, machine: machine));
      addTearDown(() async { await coach.dispose(); await b.close(); });
      await b.connect(systemPrompt: 'Lina', tools: []);
      expect(b.ownsSpokenTurns, true);
      w.input('我能先问一下吗', 1800);
      w.voice('当然，你想问什么？', 1600);
      await wait(650);
      expect(sink.written, 1); expect(w.prompts, isEmpty);
      expect(machine.state, stage);
    });
  }
  test('千问平台只用固定网关，临时凭证不接受永久 Key 或过期令牌', () async {
    final token = parseLiveDeviceToken(
      '{"token":"st-fake","expires_at":2000}',
      1000,
    );
    expect(token.websocketUrl, qianwenLiveUrl);
    for (final url in [
      'wss://maas.qianwenaiapi.com.evil.test/api-ws/v1/live',
      'wss://fake@maas.qianwenaiapi.com/api-ws/v1/live',
      'ws://maas.qianwenaiapi.com/api-ws/v1/live',
    ]) {
      expect(() => verifiedLiveEndpoint(Uri.parse(url)), throwsFormatException);
    }
    for (final raw in [
      '{"token":"sk-test","expires_at":2000}',
      '{"token":"st-test","expires_at":900}',
    ]) {
      expect(() => parseLiveDeviceToken(raw, 1000), throwsFormatException);
    }
    await expectLater(
      openQwenSocket(
        credential: token,
        model: defaultLiveModel,
        dial: (uri, auth) {
          expect(uri.toString(), qianwenLiveUrl);
          expect(auth, 'Bearer st-fake');
          throw const _ReachedDial();
        },
      ),
      throwsA(isA<_ReachedDial>()),
    );
  });
  test(
    'workspace/region are validated before passing a bearer token to a socket',
    () async {
      final url = liveEndpoint('llm-test', 'cn-beijing');
      expect(url.queryParameters, {'model': liveGatewayModel});
      expect(verifiedLiveEndpoint(url), url);
      expect(
        () => liveEndpoint('WorkspaceId', 'cn-beijing'),
        throwsFormatException,
      );
      expect(() => liveEndpoint('ws', 'cn-x'), throwsFormatException);
      expect(
        () => verifiedLiveEndpoint(
          url.replace(host: 'ws.cn-beijing.example.com'),
        ),
        throwsFormatException,
      );
      for (final credential in [
        const QwenLiveCredential(
          websocketUrl: 'wss://dashscope.aliyuncs.com/api-ws/v1/realtime',
        ),
        QwenLiveCredential(
          websocketUrl: url.toString(),
          workspaceId: 'other',
          region: 'ap-southeast-1',
        ),
      ]) {
        await expectLater(
          openQwenSocket(
            credential: credential,
            model: defaultLiveModel,
            dial: (_, _) => throw StateError('must not dial'),
          ),
          throwsFormatException,
        );
      }
      final key = QwenLiveCredential.fromJson({
        'workspaceId': 'llm-test',
        'region': 'cn-beijing',
        'token': 'temporary-test',
      });
      await expectLater(
        openQwenSocket(
          credential: key,
          model: defaultLiveModel,
          dial: (endpoint, auth) {
            expect(endpoint, url);
            expect(auth, 'Bearer temporary-test');
            throw const _ReachedDial();
          },
        ),
        throwsA(isA<_ReachedDial>()),
      );
    },
  );

  test(
    'separate gateway/session model, duplex handshake, 20ms microphone, only foreground tools',
    () async {
      final w = _Wire(), s = LiveSession(transport: w);
      final events = <LiveEvent>[];
      s.events.listen(events.add);
      await s.configure(
        instructions: 'Lina',
        tools: const [
          {
            'type': 'function',
            'function': {'name': 'confirm_ready'},
          },
        ],
      );
      final config = w.sentOf('session.update').single['session'] as Map;
      expect(config['model'], liveVoiceModel);
      expect(config['model'], isNot(liveGatewayModel));
      expect(config['turn_detection'], {'type': 'duplex'});
      expect(config['delegation'], {'type': 'client'});
      expect(config['tools'], [
        {'type': 'function', 'name': 'confirm_ready'},
      ]);
      s.appendAudio(Uint8List(1280));
      expect(
        w
            .sentOf('session.input_audio.append')
            .map((m) => base64Decode(m['audio'] as String).length),
        [640, 640],
      );
      w.tool('one');
      w.tool('one');
      w.tool('malformed', args: 'not-json');
      expect(events.whereType<FunctionCallRequested>().length, 1);
      expect(s.liveToolResult('one', {'ok': true}, respond: true), isTrue);
      expect(s.liveToolResult('one', {'ok': true}, respond: true), isFalse);
      s.flushAudio();
      s.cancelOutput();
      await s.close();
      expect(
        w
            .sentOf('session.item.create')
            .map((m) => (m['item'] as Map)['call_id']),
        ['malformed', 'one'],
      );
      expect(
        w.sent.map((m) => m['type']),
        everyElement(startsWith('session.')),
      );
      expect(w.sent.map((m) => m['event_id']).toSet().length, w.sent.length);
    },
  );

  test(
    'wrong negotiated foreground model fails before sending microphone data',
    () async {
      final w = _Wire(autoReply: false), s = LiveSession(transport: w);
      final ready = expectLater(
        s.configure(instructions: ''),
        throwsStateError,
      );
      w.emit('session.updated', {
        'session': {
          'model': 'qwen-audio-3.1-realtime-flash',
          'delegation': {'type': 'client'},
        },
      });
      await ready;
      await s.close();
      expect(w.sentOf('session.input_audio.append'), isEmpty);
    },
  );

  test(
    'Client delegation is async, scoped to its socket, and only its latest result returns',
    () async {
      final tasks = <Completer<String>>[], w = _Wire();
      final s = LiveSession(
        transport: w,
        onLiveTask: (task) {
          tasks.add(Completer<String>());
          return tasks.last.future;
        },
      );
      final events = <LiveEvent>[];
      s.events.listen(events.add);
      await s.configure(instructions: '');
      void task(String id, {bool supplement = false}) =>
          w.emit('session.delegation.created', {
            'delegation_id': id,
            'summary': '查本组进度',
            if (supplement)
              'supplements': [
                {'summary': '也看次数'},
              ],
          });
      task('a');
      task('a');
      task('a', supplement: true);
      s.appendAudio(Uint8List(640));
      w.voice('我在听。', 1);
      expect(events.whereType<CoachAudioDelta>(), hasLength(1));
      expect(tasks, hasLength(2));
      tasks[1].complete('本组第六次');
      tasks.first.complete('过期');
      await wait(0);
      expect(
        w.sentOf('session.commentary.append').single,
        containsPair('content', '本组第六次'),
      );
      expect(
        w.sentOf('session.commentary.append').single,
        containsPair('delegation_id', 'a'),
      );
      task('b');
      await s.close();
      tasks.last.complete('断线后的结果');
      await wait(0);
      expect(w.sentOf('session.commentary.append'), hasLength(1));
    },
  );

  test(
    'ready input without a completed exchange asks again; next turn is not contaminated',
    () async {
      final w = _Wire(), s = LiveSession(transport: w);
      final ev = <LiveEvent>[];
      s.events.listen(ev.add);
      await s.configure(instructions: '');
      s.setReadyGate(true);
      w.input('准备', 1);
      await wait(2150);
      expect(ev.whereType<UserHeard>(), isEmpty);
      expect(ev.whereType<SpeechStopped>().single.reason, 'live_unconfirmed');
      w.input('等一下', 3000);
      w.voice('好。', 3100);
      await wait(700);
      expect(ev.whereType<UserHeard>().single.text, '等一下');
      await s.close();
    },
  );

  test(
    'held microphone recording streams full paced Live frames without legacy commits',
    () async {
      final w = _Wire(),
          c = LiveChatClient(
            instructions: 'Lina',
            tools: [],
            onToolCall: (_, _) async => {},
            credentialFetch: stubCredential,
            transportFactory: transportFor(w),
          );
      final played = <Uint8List>[];
      final answer = c.askAudio(
        Uint8List(642)..fillRange(0, 642, 127),
        speak: played.add,
      );
      await wait(85);
      final frames = w.sentOf('session.input_audio.append');
      expect(frames.length, greaterThanOrEqualTo(2));
      final tail = base64Decode(frames[1]['audio'] as String);
      expect(tail, hasLength(640));
      expect(tail.take(3), [127, 127, 0]);
      w.voice('我在听。', 200);
      expect(await answer, '我在听。');
      expect(played, hasLength(1));
      await c.dispose();
      expect(
        w.sent.map((e) => e['type']),
        everyElement(startsWith('session.')),
      );
    },
  );

  test(
    'late profile facts reach the foreground without faking a user utterance; switching clears old facts',
    () async {
      final w = _Wire(),
          b = QwenLiveBridge(
            audioSink: FakeSink(),
            transportFactory: transportFor(w),
            credentialFetch: stubCredential,
          );
      addTearDown(b.close);
      await b.connect(systemPrompt: 'Lina', tools: []);
      b.sendObservation('[观察] 他希望提醒简短。\n[需要回应] 不要复述', respond: false);
      await wait(0);
      String effective() =>
          (w.sentOf('session.update').last['session'] as Map)['instructions']
              as String;
      expect(effective(), contains('提醒简短'));
      expect(effective(), isNot(contains('需要回应')));
      expect(w.prompts, isEmpty);
      w.input('我想问', 150);
      b.sendObservation(
        '[观察] 第三次双手不同步。\n[需要回应] 现在纠正',
        respond: true,
        priority: ObservationPriority.coaching,
      );
      await wait(0);
      expect(effective(), contains('第三次双手不同步'));
      expect(effective(), isNot(contains('现在纠正')));
      expect(w.prompts, isEmpty);
      await b.rollover('下一动作背景');
      expect(effective(), startsWith('下一动作背景'));
      expect(effective(), isNot(contains('第三次双手不同步')));
      expect(effective(), isNot(contains('提醒简短')));
      expect(w.prompts, isEmpty);
    },
  );

  test(
    'continuous provider floor is not speech, does not keep turns open, text clock stops',
    () async {
      final w = _Wire();
      final c = LiveChatClient(
        instructions: 'test',
        tools: [],
        onToolCall: (_, _) async => {},
        credentialFetch: stubCredential,
        transportFactory: transportFor(w),
      );
      addTearDown(c.dispose);
      final answer = c.askText('问候');
      await wait(80);
      expect(w.sentOf('session.input_audio.append').length, greaterThan(0));
      final quiet = Uint8List(7680);
      for (int i = 0; i < quiet.length; i += 2) {
        quiet[i] = 6;
      }
      void floor() =>
          w.emit('session.output_audio.delta', {'delta': base64Encode(quiet)});
      floor();
      w.voice('你好。', 300);
      final timer = Timer.periodic(
        const Duration(milliseconds: 80),
        (_) => floor(),
      );
      try {
        expect(await answer.timeout(const Duration(seconds: 2)), '你好。');
      } finally {
        timer.cancel();
      }
      final frames = w.sentOf('session.input_audio.append').length;
      await wait(70);
      expect(w.sentOf('session.input_audio.append').length, frames);
    },
  );

  test(
    'a text turn waits for its foreground function, without an extra backend response',
    () async {
      final w = _Wire(), result = Completer<Map<String, Object?>>();
      var calls = 0;
      final c = LiveChatClient(
        instructions: 'Lina',
        tools: [],
        onToolCall: (_, _) {
          calls++;
          return result.future;
        },
        credentialFetch: stubCredential,
        transportFactory: transportFor(w),
      );
      addTearDown(c.dispose);
      final answer = c.askText('查询我的训练记录');
      await wait(0);
      expect(w.prompts, ['查询我的训练记录']);
      w.tool('history');
      w.tool('history');
      // Allow the local span to end before the asynchronous query resolves.
      await wait(650);
      result.complete({'ok': true, 'reps': 8});
      await wait(0);
      w.voice('上次做了八次。', 850);
      expect(await answer, '上次做了八次。');
      expect(calls, 1);
      expect(w.sentOf('response.create'), isEmpty);
    },
  );

  test(
    'a timed-out Live chat cannot leak its voice or text into the next question',
    () async {
      final old = _Wire(), next = _Wire();
      var connections = 0;
      final c = LiveChatClient(
        instructions: 'Lina',
        tools: [],
        onToolCall: (_, _) async => {},
        credentialFetch: stubCredential,
        transportFactory: ({required credential, required model}) async =>
            ++connections == 1 ? old : next,
        turnTimeout: const Duration(milliseconds: 1100),
      );
      addTearDown(c.dispose);
      await expectLater(c.askText('第一问'), throwsA(isA<TimeoutException>()));
      final answer = c.askText('第二问');
      await wait(0);
      old.voice('上一句', 1300);
      next.voice('这一次', 100);
      expect(await answer, '这一次');
      expect(connections, 2);
    },
  );

  test('Live 合并有效纠错；过期的不送，没播放的不回执', () async {
    final w = _Wire();
    final b = QwenLiveBridge(
      audioSink: FakeSink(),
      transportFactory: transportFor(w),
      credentialFetch: stubCredential,
    );
    addTearDown(b.close);
    await b.connect(systemPrompt: 'Lina', tools: []);
    w.voice('我们开始。', 100);
    final played = <String>[];
    for (final fact in ['右肩抬高', '手腕内扣', '旧的提醒']) {
      b.sendObservation(
        fact,
        respond: true,
        priority: ObservationPriority.coaching,
        expiresAt: fact == '旧的提醒' ? DateTime(2000) : null,
        onPlaybackStart: (_) => played.add(fact),
      );
    }
    expect(w.prompts, isEmpty);
    await wait(750);
    expect(w.prompts.single, contains('右肩抬高'));
    expect(w.prompts.single, contains('手腕内扣'));
    expect(w.prompts.single, isNot(contains('旧的提醒')));
    expect(played, isEmpty);
    w.voice('先把肩放松一点。', 1200);
    await wait(0);
    expect(played, ['右肩抬高', '手腕内扣']);
    expect(w.sentOf('response.create'), isEmpty);
  });

  test(
    'Live training: full ready turn, one acknowledgment/countdown, real form-feedback queue',
    () async {
      final w = _Wire(), sink = FakeSink();
      final decisions = <String>[];
      final b = QwenLiveBridge(
        audioSink: sink,
        transportFactory: transportFor(w),
        credentialFetch: stubCredential,
      );
      final machine = TrainingStateMachine(
        initial: TrainingState.prepareReadyCheck,
      );
      final coach = CoachSession(
        bridge: b,
        machine: machine,
        orchestrator: Orchestrator(bridge: b, machine: machine),
        decideReady: (text, _) async {
          decisions.add(text);
          return text == '我可以开始了'
              ? ReadyDecision.confirm
              : ReadyDecision.converse;
        },
      );
      addTearDown(() async {
        await coach.dispose();
        await b.close();
      });
      final confirmations = <String>[];
      coach.onReadyConfirmed = () {
        confirmations.add('start');
        machine.go(TrainingState.prepareCountdown);
        coach.beginCountdown();
      };
      await b.connect(systemPrompt: 'Lina', tools: []);
      coach.askReady(
        exerciseName: '蝴蝶机夹胸',
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 3,
      );
      w.voice('准备好了吗？', 100);
      await wait(700);
      w.input('准备好了', 1000);
      w.input('，先等等', 1120);
      w.voice('三二一', 1200);
      w.tool('premature');
      await wait(750);
      expect(sink.written, 1);
      expect(confirmations, isEmpty);
      expect(decisions, ['准备好了，先等等']);
      expect(w.prompts.last, contains('先等等'));
      w.voice('好，你先调整。', 1400);
      await wait(650);
      w.input('我可以开始了', 2400);
      w.voice('好。', 2500);
      await wait(750);
      expect(confirmations, ['start']);
      expect(w.prompts.where((p) => p.contains('同一句话里')), hasLength(1));
      w.voice('好，我们开始，三、二、一。', 3100);
      machine.go(TrainingState.guiding);
      coach.onPerception(
        const FormErrorEvent(
          1,
          errorType: '塌腕',
          repIndex: 1,
          side: 'left',
          cue: '保持手腕中立',
        ),
      );
      coach.onPerception(
        const RepPhaseEvent(2, phase: RepPhase.peak, repIndex: 1),
      );
      // 同帧 SDK 事件批处理结束，提醒已排队；之后才收到另一轮用户转写。
      await wait(0);
      expect(w.prompts.last, isNot(contains('保持手腕中立')));
      w.input('刚才说的我听懂了', 8200); // late ASR must not erase the pending correction
      await wait(750);
      expect(w.prompts.last, contains('保持手腕中立'));
      expect(w.prompts.last, contains('塌腕'));
      expect(w.sentOf('response.create'), isEmpty);
    },
  );
}

class _ReachedDial implements Exception {
  const _ReachedDial();
}
