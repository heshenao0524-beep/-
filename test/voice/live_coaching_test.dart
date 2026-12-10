import 'package:flutter_lina/voice/omni/coach_voice.dart';
import '../../tool/diagnostics/legacy_live/legacy_socket.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_lina/coach/coach_session.dart';
import 'package:flutter_lina/coach/countdown_cues.dart';
import 'package:flutter_lina/coach/orchestrator.dart';
import 'package:flutter_lina/coach/perception_event.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/models/qwen_live_credential.dart';
import 'package:flutter_lina/voice/audio_route.dart';
import '../../tool/diagnostics/legacy_live/live_endpoint.dart';
import '../../tool/diagnostics/legacy_live/qwen_live_bridge.dart';
import 'package:flutter_lina/voice/live/live_bridge.dart';
import '../../tool/diagnostics/legacy_live/live_chat_client.dart';
import '../../tool/diagnostics/legacy_live/live_session.dart';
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

  test('a voice pause keeps the foreground answer across the tool result', () async {
    final wire = _Wire(), sink = FakeSink();
    final pcm = <int>[];
    sink.onWrite = pcm.addAll;
    final bridge = QwenLiveBridge(audioSink: sink,
        transportFactory: transportFor(wire), credentialFetch: stubCredential);
    final machine = TrainingStateMachine(initial: TrainingState.guiding);
    final coach = CoachSession(bridge: bridge, machine: machine,
        orchestrator: Orchestrator(bridge: bridge, machine: machine));
    final replies = <CoachReplyComplete>[];
    final sub = bridge.events.where((e) => e is CoachReplyComplete)
        .cast<CoachReplyComplete>().listen(replies.add);
    addTearDown(() async {
      await sub.cancel();
      await coach.dispose();
      await bridge.close();
    });
    await bridge.connect(systemPrompt: '带教', tools: trainingTools);
    final head = signalPcm(7680);
    final tail = Uint8List(15360)..fillRange(0, 15360, 21);
    wire.voice('好，', 100, head);
    await wait(5);
    wire.tool('user-request', name: 'pause');
    await wait(5);
    expect(machine.state, TrainingState.forcedPause);
    expect(wire.toolOutputs, hasLength(1));
    wire.voice('先停一下。', 260, tail);
    await wait(1250);
    expect(pcm, [...head, ...tail], reason: 'do not mute or flush generated PCM just because the page is now paused');
    expect(replies.map((e) => e.text), ['好，先停一下。']);
    expect(wire.prompts, isEmpty, reason: 'do not manufacture another speaking turn');
  });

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

  test('chat and training negotiate the same speaker and voice direction', () async {
    final wire = _Wire();
    final client = LiveChatClient(instructions: '原有提示', tools: [], onToolCall: (_, _) async => {},
      transportFactory: transportFor(wire), credentialFetch: stubCredential);
    addTearDown(client.dispose);
    await client.warmUp();
    final session = wire.sentOf('session.update').single['session'] as Map;
    expect(session['voice'], linaLiveVoice);
    expect(session['instructions'], contains('声音连贯性'));
  });

  test('spoken page cue keeps ownership when its first PCM trails subtitles', () async {
    final w = _Wire(), sink = FakeSink();
    final b = QwenLiveBridge(audioSink: sink,
      transportFactory: transportFor(w), credentialFetch: stubCredential);
    addTearDown(b.close);
    await b.connect(systemPrompt: 'Lina', tools: []);
    b.setListenMode(ListenMode.full);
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
    test('Live $stage: follow the stage listening mode without a second page prompt', () async {
      final w = _Wire(), sink = FakeSink();
      final b = QwenLiveBridge(audioSink: sink, transportFactory: transportFor(w), credentialFetch: stubCredential);
      final machine = TrainingStateMachine(initial: stage);
      final coach = CoachSession(bridge: b, machine: machine,
          orchestrator: Orchestrator(bridge: b, machine: machine));
      addTearDown(() async { await coach.dispose(); await b.close(); });
      await b.connect(systemPrompt: 'Lina', tools: []);
      expect(b.ownsSpokenTurns, stage != TrainingState.resting);
      w.input('我能先问一下吗', 1800);
      w.voice('当然，你想问什么？', 1600);
      await wait(650);
      expect(sink.written, stage == TrainingState.resting ? 0 : 1); expect(w.prompts, isEmpty);
      expect(machine.state, stage);
    });
  }
  test('千问平台只用固定网关，临时凭证不接受永久 Key 或过期令牌', () async {
    final token = parseLiveDeviceToken(
      '{"token":"st-fake","expires_at":2000}',
      1000,
    );
    expect(token.websocketUrl, coachRealtimeUrl);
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
          'voice': 'qingyou',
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
    'a ready utterance is transcribed without waiting for the coach to reply',
    () async {
      final w = _Wire(), s = LiveSession(transport: w);
      final ev = <LiveEvent>[];
      s.events.listen(ev.add);
      await s.configure(instructions: '');
      w.input('准备', 1);
      await wait(650);
      expect(ev.whereType<UserHeard>().single.text, '准备');
      w.input('等一下', 3000);
      await wait(650);
      expect(ev.whereType<UserHeard>().last.text, '等一下');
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
      expect(w.prompts, [LiveChatClient.formatLiveChatPrompt('查询我的训练记录')]);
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

  test('组中说话时，新纠错不发孤儿 commentary.append、不切断原音频，播完后切新连接且提示先于音频发出', () async {
    final w1 = _Wire(), w2 = _Wire(), sink = FakeSink();
    var opens = 0;
    final b = QwenLiveBridge(
      audioSink: sink,
      transportFactory: ({required credential, required model}) async =>
          ++opens == 1 ? w1 : w2,
      credentialFetch: stubCredential,
    );
    addTearDown(b.close);
    await b.connect(systemPrompt: 'Lumi', tools: []);
    b.noteSetProgress('当前这组');
    b.pushMicAudio(Uint8List(640)); // 已开始上行收音
    w1.voice('好，手腕稳住。', 100);
    await wait(180);
    final flushes = sink.flushed;
    b.sendObservation(
      '[观察] 手肘低于刚才的位置',
      respond: true,
      priority: ObservationPriority.coaching,
    );
    expect(w1.sentOf('session.commentary.append'), isEmpty);
    expect(sink.flushed, flushes, reason: '不切断正在播放的上一句音频');

    // 等第一句自然收尾后，第二条纠错在干净新连接的首帧音频前发出
    await wait(700);
    b.pushMicAudio(Uint8List(640));
    expect(opens, 2);
    expect(w2.sentOf('session.commentary.append'), isEmpty);
    expect(w2.prompts.single, contains('手肘低于刚才的位置'));
    final firstMsgIdx = w2.sent.indexWhere((m) => m['type'] == 'session.item.create');
    final firstAudioIdx = w2.sent.indexWhere((m) => m['type'] == 'session.input_audio.append');
    expect(firstMsgIdx, greaterThan(0));
    expect(firstAudioIdx, greaterThan(firstMsgIdx), reason: '提示必须先于首帧上行音频');
  });

  test('安全提醒和用户正在说话时，运动纠错不抢话也不发孤儿 commentary.append', () async {
    final w = _Wire(), sink = FakeSink();
    final b = QwenLiveBridge(audioSink: sink, transportFactory: transportFor(w),
        credentialFetch: stubCredential);
    addTearDown(b.close);
    await b.connect(systemPrompt: 'Lumi', tools: []);
    b.noteSetProgress('当前这组');
    b.sendObservation('安全暂停', respond: true, priority: ObservationPriority.safety);
    w.voice('先停下', 100);
    await wait(180);
    b.sendObservation('肘偏低', respond: true, priority: ObservationPriority.coaching,
        expiresAt: DateTime.now().add(const Duration(milliseconds: 20)));
    await wait(700);
    w.voice('你说吧。', 1600);
    w.input('我想问一下', 1800);
    await wait(180);
    b.sendObservation('手腕向后折', respond: true, priority: ObservationPriority.coaching);
    expect(w.sentOf('session.commentary.append'), isEmpty);
    expect(sink.flushed, 0);
  });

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

  for (final interrupted in [false, true]) {
    test('倒数首拍先于当前确认工具到达：${interrupted ? "用户打断后不能接旧拍" : "同一语音段承接余下两拍"}', () async {
      final w = _Wire();
      final b = QwenLiveBridge(transportFactory: transportFor(w), audioSink: FakeSink(), credentialFetch: stubCredential);
      final m = TrainingStateMachine(initial: TrainingState.prepareReadyCheck);
      final s = CoachSession(bridge: b, machine: m, orchestrator: Orchestrator(bridge: b, machine: m));
      addTearDown(() async { await s.dispose(); await b.close(); });
      final starts = <String>[], replies = <CoachReplyComplete>[];
      final sub = b.events.where((e) => e is CoachReplyComplete).cast<CoachReplyComplete>().listen(replies.add);
      addTearDown(sub.cancel);
      s.onReadyConfirmed = () {
        m.go(TrainingState.prepareCountdown);
        s.beginCountdown(onPlaybackStart: starts.add);
      };
      await b.connect(systemPrompt: 'Lumi', tools: trainingTools);
      s.askReady(exerciseName: '推胸', firstExerciseOfDay: true, targetReps: 10, totalSets: 1);
      w.voice('准备好了吗？', 100);
      await wait(700);
      w.input('准备好了', 2000);
      w.voice('好，三', 2300, signalPcm(320 * 48));
      await wait(190);
      expect(starts, isEmpty, reason: '未确认之前不能用已播放的三开组');
      w.tool('this-ready');
      await wait(0);
      expect(w.toolOutputs.single['call_id'], 'this-ready');
      if (interrupted) {
        await wait(410); // original ASR settles, then the user starts a new turn
        w.input('等等', 3100);
      }
      w.voice('、二、一，开始。', 3500, signalPcm(800 * 48));
      await wait(2250);
      final valid = replies.where((r) => starts.contains(r.responseId) &&
          countdownCues(r.text, r.audioMs) != null);
      expect(valid, hasLength(interrupted ? 0 : 1));
      if (!interrupted) {
        expect(starts, hasLength(1));
        expect(w.prompts, hasLength(1), reason: '不另叫模型重说一次');
      }
    });
  }

  for (final cancel in [false, true]) {
    test('首拍仍在首包缓冲时确认：${cancel ? "取消后不回执" : "同段续数，送播前不回执"}', () async {
      final w = _Wire(), sink = FakeSink();
      final b = QwenLiveBridge(
        transportFactory: transportFor(w),
        audioSink: sink,
        credentialFetch: stubCredential,
      );
      final m = TrainingStateMachine(initial: TrainingState.prepareReadyCheck);
      final s = CoachSession(
        bridge: b,
        machine: m,
        orchestrator: Orchestrator(bridge: b, machine: m),
      );
      addTearDown(() async {
        await s.dispose();
        await b.close();
      });
      final starts = <String>[],
          replies = <CoachReplyComplete>[],
          beats = <CoachCountdownProgress>[];
      final sub = b.events.listen((e) {
        if (e is CoachReplyComplete) replies.add(e);
        if (e is CoachCountdownProgress) beats.add(e);
      });
      addTearDown(sub.cancel);
      s.onReadyConfirmed = () {
        m.go(TrainingState.prepareCountdown);
        s.beginCountdown(onPlaybackStart: starts.add);
      };
      await b.connect(systemPrompt: 'Lumi', tools: trainingTools);
      s.askReady(
        exerciseName: '推胸',
        firstExerciseOfDay: true,
        targetReps: 10,
        totalSets: 1,
      );
      w.voice('准备好了吗？', 100);
      await wait(700);
      w.subtitle('好，', 5520);
      w.input('准备好了', 5560);
      w.emit('session.output_transcript.delta', {
        'delta': '三',
        'start_ms': 5520,
        'end_ms': 6000,
      });
      final priorWrites = sink.written;
      w.voice('', 6000, signalPcm(160 * 48));
      w.tool('buffered-ready');
      await wait(0);
      expect(jsonDecode(w.toolOutputs.single['output'] as String)['ok'], true);
      expect(starts, isEmpty);
      expect(sink.written, priorWrites);
      if (cancel) b.cancelCurrentResponse();
      w.voice('、二、一，开始。', 6160, signalPcm(960 * 48));
      await wait(2500);
      if (cancel) {
        expect(starts, isEmpty);
        expect(beats, isEmpty);
        expect(sink.written, priorWrites);
        return;
      }
      final countdown = replies
          .where((r) => starts.contains(r.responseId))
          .single;
      expect(countdownCues(countdown.text, countdown.audioMs), isNotNull);
      expect(countdown.audioMs, 1120);
      expect(
        beats.any(
          (e) =>
              e.responseId == countdown.responseId &&
              e.text == '好，三' &&
              e.offsetMs == 480,
        ),
        isTrue,
      );
      expect(w.prompts, hasLength(1));
    });
  }

  test('组中背景与纠错在同一批到达：一次前台请求带齐两者，不与配置更新竞争', () async {
    final w = _Wire();
    final b = QwenLiveBridge(transportFactory: transportFor(w), audioSink: FakeSink(), credentialFetch: stubCredential);
    addTearDown(b.close);
    await b.connect(systemPrompt: 'Lumi', tools: []);
    b.sendObservation('[观察] 用户希望留意手肘', respond: false);
    b.sendObservation('[观察] 肘的位置比刚才低', respond: true, priority: ObservationPriority.coaching);
    await wait(0);
    expect(w.prompts.single, contains('希望留意手肘'));
    expect(w.prompts.single, contains('肘的位置比刚才低'));
    expect(w.sentOf('session.update'), hasLength(1), reason: '只有握手，不再重配整场会话');
  });

  test('开组进度不重配网关、不催开口，离组不再提上组目标', () async {
    final w = _Wire();
    final b = QwenLiveBridge(transportFactory: transportFor(w), audioSink: FakeSink(), credentialFetch: stubCredential);
    addTearDown(b.close);
    await b.connect(systemPrompt: 'Lumi', tools: []);
    b.noteSetProgress('本组目标8次');
    await wait(10); // the first rep need not arrive in the same microtask
    expect(w.sentOf('session.update'), hasLength(1));
    expect(w.prompts, isEmpty);
    b.sendObservation('肘放低了', respond: true, priority: ObservationPriority.coaching);
    expect(w.prompts.single, contains('目标8次'));
    w.voice('肘抬一点。', 100);
    await wait(700);
    b.discardTrainingCues();
    b.sendObservation('手腕往后折', respond: true, priority: ObservationPriority.coaching);
    expect(w.prompts.last, isNot(contains('目标8次')));
  });

  test('ready function can narrowly precede the ASR of already-sent audio, never silence or a later turn', () async {
    final w = _Wire();
    final b = QwenLiveBridge(transportFactory: transportFor(w), audioSink: FakeSink(), credentialFetch: stubCredential);
    final m = TrainingStateMachine(initial: TrainingState.prepareReadyCheck);
    final s = CoachSession(bridge: b, machine: m, orchestrator: Orchestrator(bridge: b, machine: m));
    addTearDown(() async { await s.dispose(); await b.close(); });
    final starts = <String>[];
    s.onReadyConfirmed = () { m.go(TrainingState.prepareCountdown); s.beginCountdown(onPlaybackStart: starts.add); };
    await b.connect(systemPrompt: 'Lumi', tools: trainingTools);
    s.askReady(exerciseName: '坐姿推胸', firstExerciseOfDay: true, targetReps: 10, totalSets: 1);
    w.voice('准备好了吗？', 100);
    await wait(680);
    b.pushMicAudio(Uint8List(640));
    w.tool('silence');
    await wait(0);
    expect(jsonDecode(w.toolOutputs.last['output'] as String)['ok'], false);
    b.pushMicAudio(signalPcm(640));
    w.tool('no-transcription');
    await wait(860);
    expect(jsonDecode(w.toolOutputs.last['output'] as String)['ok'], false);
    expect(m.state, TrainingState.prepareReadyCheck);
    b.pushMicAudio(signalPcm(640));
    w.tool('early');
    await wait(45);
    expect(m.state, TrainingState.prepareReadyCheck);
    w.input('就位了，可以开始', 2400);
    await wait(0);
    expect(m.state, TrainingState.prepareCountdown);
    expect(jsonDecode(w.toolOutputs.last['output'] as String)['ok'], true);
    w.voice('收到，三、二、一，开始！', 3100);
    await wait(200);
    expect(starts, hasLength(1));
    expect(w.prompts, hasLength(1));
  });

  test(
    'Live training: full ready turn, one acknowledgment/countdown, real form-feedback queue',
    () async {
      final w = _Wire(), sink = FakeSink();
      final starts = <String>[];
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
      );
      addTearDown(() async {
        await coach.dispose();
        await b.close();
      });
      final confirmations = <String>[];
      coach.onReadyConfirmed = () {
        confirmations.add('start');
        machine.go(TrainingState.prepareCountdown);
        coach.beginCountdown(onPlaybackStart: starts.add);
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
      w.input('准备好了，先等等', 1000);
      w.voice('好，你慢慢调整。', 1200);
      await wait(750);
      expect(confirmations, isEmpty);
      expect(sink.written, 2);
      w.input('我可以开始了', 2400);
      w.tool('ready-native'); // Before final ASR, without silence or another model.
      await wait(0);
      expect(confirmations, ['start']);
      expect(w.toolOutputs.last['call_id'], 'ready-native');
      expect(w.prompts, hasLength(1), reason: '只有准备问句，工具结果接续同一个回合');
      expect(starts, isEmpty);
      w.voice('好，我们开始，三、二、一，开始。', 3100);
      await wait(200);
      expect(starts, hasLength(1));
      await wait(420); // User ASR settles during the audible countdown, not before acceptance.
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
      // 同帧 SDK 事件批处理结束，提醒可以立即送出，也可以排在当前语音之后。
      await wait(0);
      w.input('刚才说的我听懂了', 8200); // late ASR must not erase the pending correction
      await wait(750);
      expect(w.prompts.last, contains('保持手腕中立'));
      expect(w.prompts.last, contains('塌腕'));
      expect(w.prompts.where((p) => p.contains('保持手腕中立')), hasLength(1));
      expect(w.sentOf('response.create'), isEmpty);
    },
  );

  test('双工网关在用户抢话时提前让出话权，排队纠错不会提前关掉正在收听用户暂停口令的连接', () async {
    final sockets = <_Wire>[];
    final sink = FakeSink();
    final b = QwenLiveBridge(
      audioSink: sink,
      transportFactory: ({required credential, required model}) async {
        final w = _Wire();
        sockets.add(w);
        scheduleMicrotask(() {
          w.emit('session.created', {'session': {'id': 's_${sockets.length}'}});
          w.emit('session.updated', {
            'session': {
              'model': 'qwen-audio-4.0-realtime-preview',
              'voice': 'qingyou',
              'delegation': {'type': 'client'},
              'turn_detection': {'type': 'duplex'},
            },
          });
        });
        return w;
      },
      credentialFetch: stubCredential,
    );
    final machine = TrainingStateMachine(initial: TrainingState.guiding);
    final coach = CoachSession(
      bridge: b,
      machine: machine,
      orchestrator: Orchestrator(bridge: b, machine: machine),
    );
    var paused = 0;
    coach.onPauseRequested = () {
      paused++;
      machine.go(TrainingState.forcedPause);
      return true;
    };
    addTearDown(() async {
      await coach.dispose();
      await b.close();
    });

    await b.connect(systemPrompt: 'Lumi', tools: trainingTools);
    b.pushMicAudio(Uint8List(640)); // 开启上行音频并预热备用会话
    await wait(20);

    // 第 1 下塌腕触发开口，切到预热连接
    b.sendObservation(
      '[观察] 左手塌腕',
      respond: true,
      priority: ObservationPriority.coaching,
    );
    final active = sockets[1];
    active.voice('手腕别向后折，手背和小臂保持', 100);
    await wait(60);

    // 第 2 下手肘偏低进入排队，同时用户抢话要求暂停（连续人声帧）
    b.sendObservation(
      '[观察] 手肘高度偏低',
      respond: true,
      priority: ObservationPriority.coaching,
    );
    for (var i = 0; i < 5; i++) {
      b.pushMicAudio(signalPcm(640));
    }

    // 网关因听到用户开口而提前静音让出话权（先触发本地 ResponseFinished，ASR/工具晚 900ms 才到）
    await wait(700);
    expect(
      active.sentOf('session.close'),
      isEmpty,
      reason: '用户刚说完、等待网关返回转写和 pause 工具前，不能提前轮换关掉当前连接',
    );

    await wait(400);
    active.input('我先歇会儿，这组等会儿接着来。', 1500);
    active.emit('session.event', {
      'event': {
        'type': 'response.output_item.done',
        'item': {
          'type': 'function_call',
          'status': 'completed',
          'call_id': 'f0:call_1',
          'name': 'pause',
          'arguments': '{}',
        },
      },
    });
    await wait(20);
    expect(paused, 1);
    expect(machine.state, TrainingState.forcedPause);
    expect(active.toolOutputs, hasLength(1));
    expect(jsonDecode(active.toolOutputs.single['output'] as String)['ok'], true);
  });

  test('语音通话双工打断：近场开口即刻清空播放并屏蔽旧长句残余流，轻声插话经服务端转写兜底打断，提问前延迟转写不误切新回复', () async {
    final sockets = <_Wire>[];
    final sink = FakeSink();
    final b = QwenLiveBridge(
      audioSink: sink,
      transportFactory: ({required credential, required model}) async {
        final w = _Wire();
        sockets.add(w);
        scheduleMicrotask(() {
          w.emit('session.created', {'session': {'id': 'c_${sockets.length}'}});
          w.emit('session.updated', {
            'session': {
              'model': 'qwen-audio-4.0-realtime-preview',
              'voice': 'qingyou',
              'delegation': {'type': 'client'},
              'turn_detection': {'type': 'duplex'},
            },
          });
        });
        return w;
      },
      credentialFetch: stubCredential,
      logArea: 'call',
    );
    addTearDown(b.close);

    await b.connect(systemPrompt: '电话', tools: const []);
    final quiet = Uint8List(640);
    b.pushMicAudio(quiet);
    await wait(20);
    final active = sockets.first;

    Uint8List pcm16WithAmp(int bytes, int amp) {
      final buf = Uint8List(bytes);
      final bd = ByteData.sublistView(buf);
      for (var i = 0; i + 1 < bytes; i += 2) {
        bd.setInt16(i, amp, Endian.little);
      }
      return buf;
    }

    // 1) 提问前已说的话，其延迟转写在教练新回复刚开口 150ms 后到达：绝不能误切新回复
    active.emit('session.output_transcript.delta', {
      'delta': '嗯，听到了，',
      'start_ms': 0,
      'end_ms': 480,
    });
    active.emit('session.output_audio.delta', {
      'delta': base64Encode(pcm16WithAmp(48000, 1800)), // 1000ms 语音
      'start_ms': 0,
      'end_ms': 1000,
    });
    await wait(120);
    active.input('有点小累。', 900);
    await wait(20);
    expect(sink.flushed, 0, reason: '提问前语音的延迟转写不能掐断正在回答它的新回复');

    // 2) 教练开始讲 10 秒长句，600ms 后用户近场开口插话（无需等服务端 ASR 即可在 ~260ms 内清空播放器）
    await wait(520);
    active.emit('session.output_audio.delta', {
      'delta': base64Encode(pcm16WithAmp(240000, 1800)), // 5000ms 积压语音
      'start_ms': 1000,
      'end_ms': 6000,
    });
    final writtenBeforeCut = sink.written;
    final loudUserVoice = pcm16WithAmp(640, 2600);
    for (var i = 0; i < 14; i++) {
      b.pushMicAudio(loudUserVoice);
    }
    await wait(10);
    expect(sink.flushed, 1, reason: '近场连续开口应在 ~260ms 内立即清空播放器');

    // 即使随后到达用户转写，服务端继续吐出旧话轮（start_ms=0）的残余文字和音频也必须被全部屏蔽
    active.input('好的，我知道了。', 3200);
    active.emit('session.output_transcript.delta', {
      'delta': '要是越来越疼就去看医生。',
      'start_ms': 0,
      'end_ms': 7200,
    });
    active.emit('session.output_audio.delta', {
      'delta': base64Encode(pcm16WithAmp(38400, 1800)),
      'start_ms': 6000,
      'end_ms': 6800,
    });
    await wait(20);
    expect(sink.written, writtenBeforeCut, reason: '被打断旧话轮的残余音频包绝不能重新漏进播放器');

    // 服务端开启新话轮（start_ms=8000 > 0）回答用户插话时，立即正常放行播放
    active.emit('session.output_transcript.delta', {
      'delta': '好，那今天好好歇着。',
      'start_ms': 8000,
      'end_ms': 8600,
    });
    active.emit('session.output_audio.delta', {
      'delta': base64Encode(pcm16WithAmp(24000, 1800)),
      'start_ms': 8000,
      'end_ms': 8500,
    });
    await wait(20);
    expect(sink.written, writtenBeforeCut + 1, reason: '新话轮应立即恢复播放');

    // 3) 远场/轻声插话（未触发本地高阈值），服务端转写到达时同样立即兜底打断并清空积压音频
    active.emit('session.output_audio.delta', {
      'delta': base64Encode(pcm16WithAmp(192000, 1800)), // 再积压 4000ms
      'start_ms': 8500,
      'end_ms': 12500,
    });
    await wait(600);
    final softUserVoice = pcm16WithAmp(640, 420); // 高于底噪 180，但低于外放本地硬切阈值 1350
    for (var i = 0; i < 5; i++) {
      b.pushMicAudio(softUserVoice);
    }
    final flushesBeforeAsr = sink.flushed;
    active.input('知道了，先换个话题。', 10500);
    await wait(20);
    expect(sink.flushed, flushesBeforeAsr + 1, reason: '轻声插话在服务端转写到达时必须立即兜底打断');

    // 4) 1x 实时分包流式下行（每包 200ms、包间剩余余量跌破 180ms 但话轮仍处于 active）：近场开口积分不断档
    active.emit('session.output_transcript.delta', {
      'delta': '这周安排了三次分化训练，',
      'start_ms': 14000,
      'end_ms': 14800,
    });
    for (var pkt = 0; pkt < 3; pkt++) {
      active.emit('session.output_audio.delta', {
        'delta': base64Encode(pcm16WithAmp(9600, 1800)), // 200ms 实时分包
        'start_ms': 14000 + pkt * 200,
        'end_ms': 14200 + pkt * 200,
      });
      await wait(pkt < 2 ? 210 : 120); // 累计 ~540ms，当前剩余播放余量仅 ~80ms (<180ms)
    }
    final flushesBeforeRealtimeCut = sink.flushed;
    for (var i = 0; i < 14; i++) {
      b.pushMicAudio(loudUserVoice);
    }
    await wait(10);
    expect(
      sink.flushed,
      flushesBeforeRealtimeCut + 1,
      reason: '1x 实时分包流式播报包间余量跌破 180ms 时，流式话轮未结束仍须立即响应开口打断',
    );
  });

  test('带练媒体外放回声防护：不戴耳机外放播报期间上行送静音帧防自激回声，播完尾音后即刻恢复收音；戴耳机保持全双工打断', () async {
    final sockets = <_Wire>[];
    final sink = FakeSink();
    final b = QwenLiveBridge(
      audioSink: sink,
      mediaSpeakerEchoGuard: true,
      transportFactory: ({required credential, required model}) async {
        final w = _Wire();
        sockets.add(w);
        scheduleMicrotask(() {
          w.emit('session.created', {'session': {'id': 'm_${sockets.length}'}});
          w.emit('session.updated', {
            'session': {
              'model': 'qwen-audio-4.0-realtime-preview',
              'voice': 'qingyou',
              'delegation': {'type': 'client'},
              'turn_detection': {'type': 'duplex'},
            },
          });
        });
        return w;
      },
      credentialFetch: stubCredential,
    )..currentAudioRoute = AudioOutputRoute.speaker;
    addTearDown(b.close);

    await b.connect(systemPrompt: '训练', tools: const []);
    final active = sockets.first;

    Uint8List pcm16WithAmp(int bytes, int amp) {
      final buf = Uint8List(bytes);
      final bd = ByteData.sublistView(buf);
      for (var i = 0; i + 1 < bytes; i += 2) {
        bd.setInt16(i, amp, Endian.little);
      }
      return buf;
    }

    // 1) 未戴耳机（speaker）：教练大音量外放 200ms 语音期间，麦克风录到的扬声器回声被替换为静音帧，不自激打断
    active.emit('session.output_transcript.delta', {
      'delta': '准备好了跟我说一声。',
      'start_ms': 0,
      'end_ms': 600,
    });
    active.emit('session.output_audio.delta', {
      'delta': base64Encode(pcm16WithAmp(9600, 2200)), // 200ms 有声播报
      'start_ms': 0,
      'end_ms': 200,
    });
    await wait(20);
    final sentBeforeEcho = active.sent.length;
    final speakerEcho = pcm16WithAmp(640, 2800);
    for (var i = 0; i < 6; i++) {
      b.pushMicAudio(speakerEcho);
    }
    expect(sink.flushed, 0, reason: '不戴耳机走媒体外放时不能被自己的扬声器回声打断');
    final appendedDuringSpeaker = active.sent
        .skip(sentBeforeEcho)
        .where((m) => m['type'] == 'session.input_audio.append')
        .toList();
    expect(appendedDuringSpeaker, hasLength(6));
    for (final msg in appendedDuringSpeaker) {
      final raw = base64Decode(msg['audio'] as String);
      expect(raw.every((byte) => byte == 0), isTrue, reason: '外放发声期上行必须送连续静音帧防回声');
    }

    // 2) 200ms 播完后 1100ms（三星深缓冲扬声器尾音排空期）仍保持静音防回声；1550ms 尾音窗口结束后恢复真实收音
    await wait(1100);
    final sentDuringDeepBufferTail = active.sent.length;
    b.pushMicAudio(speakerEcho);
    final tailFrame = active.sent
        .skip(sentDuringDeepBufferTail)
        .where((m) => m['type'] == 'session.input_audio.append')
        .single;
    expect(
      base64Decode(tailFrame['audio'] as String).every((byte) => byte == 0),
      isTrue,
      reason: '1.1s 硬件缓冲尾音排空期内仍须上行静音帧，防止尾词（如“点来”）漏入外放麦克风引发自言自语',
    );

    await wait(720);
    final sentBeforeUser = active.sent.length;
    final userReply = pcm16WithAmp(640, 1900);
    b.pushMicAudio(userReply);
    final appendedUser = active.sent
        .skip(sentBeforeUser)
        .where((m) => m['type'] == 'session.input_audio.append')
        .single;
    expect(
      base64Decode(appendedUser['audio'] as String).any((byte) => byte != 0),
      isTrue,
      reason: '教练外放与尾音窗口结束后须立即恢复真实麦克风收音',
    );

    // 3) 戴上耳机（headset）：即使教练正在播报，麦克风音频也原样全双工上行并支持随时开口打断
    b.currentAudioRoute = AudioOutputRoute.headset;
    active.emit('session.output_transcript.delta', {
      'delta': '左手手腕立住别往后折。',
      'start_ms': 2000,
      'end_ms': 3200,
    });
    active.emit('session.output_audio.delta', {
      'delta': base64Encode(pcm16WithAmp(48000, 1800)), // 1000ms
      'start_ms': 2000,
      'end_ms': 3000,
    });
    await wait(530);
    final sentBeforeHeadsetVoice = active.sent.length;
    for (var i = 0; i < 12; i++) {
      b.pushMicAudio(userReply);
    }
    await wait(10);
    final headsetAppended = active.sent
        .skip(sentBeforeHeadsetVoice)
        .where((m) => m['type'] == 'session.input_audio.append')
        .first;
    expect(
      base64Decode(headsetAppended['audio'] as String).any((byte) => byte != 0),
      isTrue,
      reason: '戴耳机无扬声器串音，播报期间上行须保持全双工',
    );
    expect(sink.flushed, 1, reason: '戴耳机播报期间用户开口应立即打断清空播放');
  });

  test('倒数开场应答句后停顿再按一秒一拍慢数：句号后 start_ms 推进不塌缩 offsetMs，且单段完整保留呼吸停顿', () async {
    final w = _Wire(), sink = FakeSink();
    var writtenBytes = 0;
    sink.onWrite = (pcm) => writtenBytes += pcm.length;
    final b = QwenLiveBridge(
      audioSink: sink,
      transportFactory: transportFor(w),
      credentialFetch: stubCredential,
    );
    addTearDown(b.close);
    final progress = <CoachCountdownProgress>[];
    final replies = <CoachReplyComplete>[];
    final sub = b.events.listen((e) {
      if (e is CoachCountdownProgress) progress.add(e);
      if (e is CoachReplyComplete) replies.add(e);
    });
    addTearDown(sub.cancel);

    await b.connect(systemPrompt: 'Lumi', tools: trainingTools);
    b.setListenMode(ListenMode.countdown);
    final starts = <String>[];
    b.sendObservation(
      '先回应确认，停顿一秒再慢数 3、2、1，开始',
      respond: true,
      priority: ObservationPriority.high,
      onPlaybackStart: starts.add,
    );

    // 第一分句：“好，那我们开始。”（start_ms=7440..7740，300ms 语音）：
    w.emit('session.output_transcript.delta', {
      'delta': '好，那我们开始。',
      'start_ms': 7440,
      'end_ms': 7740,
    });
    w.emit('session.output_audio.delta', {
      'delta': base64Encode(signalPcm(300 * 48)),
      'start_ms': 7440,
      'end_ms': 7740,
    });

    // 模拟 1.6s 呼吸停顿静音帧（总耗时 1720ms > 300+1300=1600ms，在 300+2200=2500ms 宽限内）：
    final quietChunk = Uint8List(400 * 48);
    for (var i = 0; i < 4; i++) {
      await wait(430);
      w.emit('session.output_audio.delta', {
        'delta': base64Encode(quietChunk),
        'start_ms': 7740 + i * 400,
        'end_ms': 8140 + i * 400,
      });
    }
    expect(replies, isEmpty, reason: '应答句后的 1.6s 准备停顿不得提前截断倒数语音段');

    // 第二分句：千问在句号后将 start_ms 推进到 9340，逐拍输出“三…… 二…… 一…… 开始。”
    for (final (word, endMs) in [
      ('三……', 9640),
      ('二……', 9940),
      ('一……', 10240),
      ('开始。', 10540),
    ]) {
      w.emit('session.output_transcript.delta', {
        'delta': word,
        'start_ms': 9340,
        'end_ms': endMs,
      });
    }
    w.emit('session.output_audio.delta', {
      'delta': base64Encode(signalPcm(1200 * 48)),
      'start_ms': 9340,
      'end_ms': 10540,
    });

    await wait(2700);
    expect(starts, hasLength(1));
    expect(replies, hasLength(1));
    expect(replies.single.responseId, starts.single);
    expect(
      writtenBytes,
      (300 + 1600 + 1200) * 48,
      reason: '倒数前 1.6s 自然停顿静音帧应完整送入播放器，不被裁短',
    );
    expect(
      progress.map((p) => (p.text, p.offsetMs)).toList(),
      [
        ('好，那我们开始。', 300),
        ('好，那我们开始。三……', 2200),
        ('好，那我们开始。三……二……', 2500),
        ('好，那我们开始。三……二……一……', 2800),
        ('好，那我们开始。三……二……一……开始。', 3100),
      ],
      reason: '多句倒数的字幕时间戳必须锚定整段起点 7440ms，且末拍在整段完成时完整发布',
    );
  });

  test('用户语音确认在 SpeechStopped 前触发备用会话轮换进组：_userSpeaking 自动复位，组内纠错正常触发不丢弃', () async {
    final sockets = <_Wire>[];
    final b = QwenLiveBridge(
      audioSink: FakeSink(),
      transportFactory: ({required credential, required model}) async {
        final t = _Wire();
        sockets.add(t);
        return t;
      },
      credentialFetch: stubCredential,
    );
    addTearDown(b.close);

    await b.connect(systemPrompt: 'Lumi', tools: trainingTools);
    b.setListenMode(ListenMode.full);
    b.pushMicAudio(Uint8List(640)); // 激活多连接 standby 预热
    await wait(30);
    expect(sockets.length, greaterThanOrEqualTo(2));

    // 用户说“准备好了”，旧会话刚触发 SpeechStarted（550ms SpeechStopped 尚未到期）：
    sockets.first.input('准备好了', 400);
    await wait(10);

    // 高优显式倒数在 550ms 内立即轮换到备用会话：
    b.setListenMode(ListenMode.countdown);
    b.sendObservation(
      '带他倒数 3、2、1，开始',
      respond: true,
      priority: ObservationPriority.high,
    );
    await wait(20);
    final cdSocket = sockets[1];
    cdSocket.voice('好，那我们开始。三…… 二…… 一…… 开始。', 100, signalPcm(400 * 48));
    await wait(1800);

    // 倒数结束进入做组（guiding），等待上行语音保持窗（2.1s）自然过期后触发组中纠错观察：
    b.setListenMode(ListenMode.full);
    await wait(600);
    final promptsBefore = sockets.fold<int>(0, (sum, s) => sum + s.prompts.length);
    b.sendObservation(
      '[观察] 观察到：耸肩\n[需要回应] 提醒他沉肩发力',
      respond: true,
      priority: ObservationPriority.coaching,
    );
    await wait(50);
    final promptsAfter = sockets.fold<int>(0, (sum, s) => sum + s.prompts.length);
    expect(
      promptsAfter,
      greaterThan(promptsBefore),
      reason: '旧会话退役后 _userSpeaking 必须清零，不得将组中纠错静默吞掉',
    );
  });

  test('外放大空间残余句尾回声（如“慢点来”→“点来”）自动拦截不自问自答，真实控制指令照常放行', () async {
    final w = _Wire(), sink = FakeSink();
    final b = QwenLiveBridge(
      audioSink: sink,
      transportFactory: transportFor(w),
      credentialFetch: stubCredential,
      mediaSpeakerEchoGuard: true,
      speakerEchoTailMs: 300,
    )..currentAudioRoute = AudioOutputRoute.speaker;
    addTearDown(b.close);

    final userTexts = <String>[];
    final coachReplies = <String>[];
    final sub = b.events.listen((e) {
      if (e is UserTranscript) userTexts.add(e.text);
      if (e is CoachReplyComplete) coachReplies.add(e.text);
    });
    addTearDown(sub.cancel);

    await b.connect(systemPrompt: 'Lumi', tools: trainingTools);
    b.setListenMode(ListenMode.full);

    // 教练刚说完“好，那咱们继续，慢点来。”
    b.sendObservation('鼓励一句', respond: true, priority: ObservationPriority.high);
    w.voice('好，那咱们继续，慢点来。', 100, signalPcm(200 * 48));
    await wait(800);
    expect(coachReplies, ['好，那咱们继续，慢点来。']);

    // 模拟大房间残余尾音回声“点来。”被服务端转写并试图自发接话：
    w.input('点来。', 1200);
    await wait(600);
    expect(userTexts, isEmpty, reason: '教练自身句尾回声“点来。”不得当作用户发言上报');
    w.voice('别着急，按你的节奏来。', 1850, signalPcm(200 * 48));
    await wait(700);
    expect(coachReplies, ['好，那咱们继续，慢点来。'], reason: '由自身残余尾音触发的自言自语回复必须被当场拦截清空');

    // 用户真实开口说控制指令“先暂停一下”：绝不拦截
    w.input('先暂停一下', 2600);
    await wait(620);
    expect(userTexts, ['先暂停一下']);
  });
}

class _ReachedDial implements Exception {
  const _ReachedDial();
}
