// 从 989869c 的故障重放反转为产品回归；不替代真机听感。
// 不读真凭据、不启动摄像头、不向后端写训练记录。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_lina/fitness/fitness_action.dart';
import 'package:pec_fly_sdk/pec_fly_sdk.dart';
import 'package:flutter_lina/coach/action_coverage.dart';
import 'package:flutter_lina/coach/coach_config.dart';
import 'package:flutter_lina/coach/ready_turn.dart';
import 'package:flutter_lina/coach/coach_prompts.dart';
import 'package:flutter_lina/coach/coach_session.dart';
import 'package:flutter_lina/coach/sdk_perception_adapter.dart';
import 'package:flutter_lina/coach/coach_link.dart';
import 'package:flutter_lina/coach/coach_runtime.dart';
import 'package:flutter_lina/coach/orchestrator.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/memory/profile_loader.dart';
import 'package:flutter_lina/models/exercise.dart';
import 'package:flutter_lina/pages/session/live_overlay.dart';
import 'package:flutter_lina/pages/session/session_page.dart';
import 'package:flutter_lina/voice/realtime/audio_sink.dart';
import 'package:flutter_lina/voice/realtime/qwen_realtime_bridge.dart';
import 'package:flutter_lina/voice/realtime/realtime_bridge.dart';
import 'package:flutter_lina/voice/training_speech.dart';
import 'package:flutter_test/flutter_test.dart';

import 'session_flow_page_test.dart' as fixture;
import 'support/chest_press_pose_replay.dart';
import '../coach/coach_runtime_test.dart' as runtime_fixture;
import '../voice/fake_transport.dart';

class _Sink implements AudioSink {
  int frames = 0;
  @override
  void write(Uint8List pcm16) => frames++;
  @override
  Future<void> flush() async {}
}

class _RecoverableMic extends fixture.FakeMic {
  bool available = false;
  @override
  Future<Stream<Uint8List>?> start() async => available ? super.start() : null;
}

class _Profile implements ProfileLoader {
  final gate = Completer<UserProfile>();
  @override
  Future<UserProfile> load({String? fallbackNickname}) => gate.future;
}

Future<void> drain() => Future<void>.delayed(Duration.zero);

/// 从 App 的实际资源读配置；这里测试的起点是 SDK 输入，不依赖 widget 资源通道。
FitnessAction _bundledAction(String id) {
  final source = File('assets/fitness/actions/$id.json');
  Map<String, dynamic> read(File f) =>
      jsonDecode(f.readAsStringSync().replaceFirst('\uFEFF', ''))
          as Map<String, dynamic>;
  final action = read(source);
  Map<String, dynamic> asset(String key) =>
      read(File.fromUri(source.absolute.uri.resolve(action[key] as String)));
  return FitnessAction(action, asset('default_profile'), asset('rules_file'));
}

void main() {
  testWidgets('档案慢不阻塞语音，无麦可恢复；问、答、倒数开始，倒数中可撤回', (t) async {
    t.view.physicalSize = const Size(900, 3200);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final bridge = fixture.FakeBridge();
    final profile = _Profile();
    CoachRuntime? runtime;
    var starts = 0;
    final input = _RecoverableMic();
    Future<CoachRuntime?> start({
      required Map<String, dynamic> action,
      required TrainingPromptInput prompt,
      required OpeningFacts facts,
      required ValueNotifier<CoachLink> link,
      TrainingStateMachine? machine,
      RealtimeBridge? bridgeOverride,
      void Function()? tone,
      MicInput? mic,
    }) async {
      starts++;
      return runtime = await CoachRuntime.start(
        action: action,
        prompt: prompt,
        facts: facts,
        link: link,
        machine: machine,
        bridgeOverride: bridge,
        mic: input,
        localSpeech: TrainingSpeech(engine: fixture.NoTts()),
        decideReady: (_, _) async => ReadyDecision.confirm,
      );
    }

    Future<void> settleIo() async {
      for (var i = 0; i < 15; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await t.pump();
      }
    }

    await t.pumpWidget(
      MaterialApp(
        home: SessionPage(
          exercises: const [fixture.squat],
          exerciseModels: const [
            Exercise(code: 'seated_chest_press', name: '推胸'),
          ],
          memory: MemoryService(
            store: LocalMemoryStore(MemoryKeyValueStore()),
            userId: 'probe',
          ),
          profileLoader: profile,
          startCoach: start,
          setBuilder: (_, _) => const SizedBox(),
        ),
      ),
    );
    await settleIo();
    await t.pump(const Duration(seconds: 10));
    expect(starts, 1);
    profile.gate.complete(const UserProfile());
    await settleIo();
    expect(starts, 1);
    expect(runtime!.link.value, CoachLink.microphoneUnavailable);
    await t.tap(find.text('看完了，摆放手机'));
    await settleIo();
    await t.tap(find.text('开始摆放机位'));
    await settleIo();
    await t.pump(const Duration(seconds: 15));
    expect(runtime!.machine.state, TrainingState.prepareReadyCheck);
    expect(t.widget<LiveOverlay>(find.byType(LiveOverlay)).onStart, isNull);
    expect(find.text('恢复收音'), findsOneWidget);
    void tool(String name) => bridge.controller.add(
      ToolCallEvent(ToolCall(callId: name, name: name, arguments: const {})),
    );
    tool('confirm_ready');
    await t.pump();
    expect(runtime!.machine.state, TrainingState.prepareReadyCheck);
    input.available = true;
    await t.tap(find.text('恢复收音'));
    await settleIo();
    expect(runtime!.link.value, CoachLink.ready);
    expect(
      bridge.observations.where((o) => o.text.contains('准备好了吗')),
      hasLength(1),
    );
    tool('confirm_ready'); // 即使模型凭空请求，沉默不能开组。
    await t.pump();
    expect(runtime!.machine.state, TrainingState.prepareReadyCheck);
    bridge.controller.add(const UserSpeechStart());
    bridge.controller.add(const UserTranscript('准备好了。'));
    await t.pump();
    expect(runtime!.machine.state, TrainingState.prepareCountdown);
    await t.pump();
    expect(find.text('已确认，跟 Lumi 倒数'), findsOneWidget);
    final stalePlayback = bridge.countdownPlayback!;
    tool('pause');
    await t.pump();
    stalePlayback('cancelled');
    await t.pump(const Duration(seconds: 8));
    expect(runtime!.machine.state, TrainingState.prepareReadyCheck);
    bridge.controller.add(const UserSpeechStart());
    bridge.controller.add(const UserTranscript('这回可以走起了'));
    await t.pump();
    await t.pump(const Duration(seconds: 6));
    expect(runtime!.machine.state, TrainingState.guiding);
    await t.pumpWidget(const SizedBox());
    await t.pump();
    await bridge.controller.close();
  });

  test('暂停后马上问新的问题：新一轮不会被上一个工具吞掉', () async {
    final bridge = fixture.FakeBridge();
    final machine = TrainingStateMachine(initial: TrainingState.guiding);
    final session = CoachSession(
      bridge: bridge,
      machine: machine,
      orchestrator: Orchestrator(bridge: bridge, machine: machine),
    );
    addTearDown(() async {
      await session.dispose();
      await bridge.controller.close();
    });
    bridge.controller.add(
      const ToolCallEvent(
        ToolCall(callId: 'pause-1', name: 'pause', arguments: {}),
      ),
    );
    await drain();
    expect(machine.state, TrainingState.forcedPause);
    expect(bridge.modes.last, ListenMode.intentOnly);
    bridge.controller.add(const UserSpeechStart());
    bridge.controller.add(const UserTranscript('为什么刚才提示我耸肩？'));
    await drain();
    expect(
      bridge.observations.where((o) => o.text.contains('为什么刚才')),
      hasLength(1),
    );
  });

  test('首页换动作后重连：重建的系统指令使用当前动作和组数', () async {
    final bridge = runtime_fixture.FakeBridge();
    final rt = (await CoachRuntime.start(
      action: const {'rep_cycle': 'push_return'},
      prompt: const TrainingPromptInput(),
      facts: const OpeningFacts(
        exerciseName: '首动作甲',
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 3,
      ),
      link: ValueNotifier(CoachLink.idle),
      bridgeOverride: bridge,
      mic: fixture.FakeMic(),
      localSpeech: TrainingSpeech(engine: fixture.NoTts()),
    ))!;
    addTearDown(() async {
      await rt.dispose();
      await bridge.controller.close();
    });
    expect(
      rt.switchAction({
        'action_id': 'rear_delt_fly',
        'rep_cycle': 'push_return',
      }),
      isTrue,
    );
    rt.prompt = rt.prompt.copyWith(currentAction: '次动作乙', totalSets: '5');
    await rt.reconnectNow();
    expect(bridge.rollovers, 1);
    expect(bridge.prompt, contains('次动作乙'));
    expect(bridge.prompt, isNot(contains('首动作甲')));
    expect(bridge.prompt, contains('1/5'));
  });

  test('桥接层自行重连也使用换动作后的实时提示词', () async {
    final first = FakeTransport(), next = FakeTransport();
    final bridge = QwenRealtimeBridge(
      transportFactory: transportChain(first, next),
      audioSink: _Sink(),
      credentialFetch: stubCredential,
    );
    final rt = (await CoachRuntime.start(
      action: const {'rep_cycle': 'push_return'},
      prompt: const TrainingPromptInput(currentAction: '首动作'),
      facts: const OpeningFacts(
        exerciseName: '首动作',
        firstExerciseOfDay: true,
        targetReps: 10,
        totalSets: 3,
      ),
      link: ValueNotifier(CoachLink.idle),
      bridgeOverride: bridge,
      mic: fixture.FakeMic(),
      localSpeech: TrainingSpeech(engine: fixture.NoTts()),
    ))!;
    addTearDown(rt.dispose);
    rt.prompt = rt.prompt.copyWith(currentAction: '当前动作');
    final recovered = bridge.events.firstWhere((e) => e is Reconnected);
    first.drop();
    await recovered.timeout(const Duration(seconds: 2));
    final instructions =
        (next.sentOf('session.update').last['session'] as Map)['instructions']
            as String;
    expect(instructions, contains('动作：当前动作'));
    expect(instructions, isNot(contains('动作：首动作')));
    expect(rt.link.value, CoachLink.ready);
  });

  test('未校准的侧平举指标，保留在复盘数据里，不进入实时纠错或强制暂停', () async {
    final cfg = _bundledAction('dumbbell_lateral_raise');
    expect(cfg.action['independently_validated'], false);
    expect(cfg.rules['rules']['raise_short']['feedback_enabled'], false);
    final sdk = PecFlySession.createSession(cfg.toMessage(), view: 'front');
    final adapter = SdkPerceptionAdapter.fromAction(cfg.action)!;
    final bridge = fixture.FakeBridge();
    final machine = TrainingStateMachine(initial: TrainingState.guiding);
    final o = Orchestrator(bridge: bridge, machine: machine)
      ..coverage = coverageFor(cfg.id);
    final session = CoachSession(
      bridge: bridge,
      machine: machine,
      orchestrator: o,
    );
    addTearDown(() async {
      await session.dispose();
      await bridge.controller.close();
    });
    var forced = 0;
    session.onForcePauseRequested = () => forced++;
    for (var n = 1; n <= 6; n++) {
      // 注入规则判定，不伪称从人体影像测得；debugSnapshot 不驱动计数器，所以单独补入次数。
      final f = sdk.debugSnapshot(
        {'timestamp_sec': n.toDouble(), 'valid': true, 'phase': 'LOWERING'},
        [
          {
            'rep_id': n,
            'status': 'complete_reversal_confirmed',
            'rules': {
              'raise_short': {'result': 'FAIL', 'message': '抬高一点'},
            },
          },
        ],
      );
      final ev = (f['events'] as List).single as Map;
      expect(ev['completed_rep_corrections'], contains('raise_short'));
      f['completed_reps'] = n;
      ev['completed_reps'] = n;
      for (final e in adapter.onFrame(f, n * 1500)) {
        session.onPerception(e);
      }
    }
    expect(o.stats.errors, isNot(contains('没抬到位')));
    expect(forced, 0);
  });

  group('真实桥接 + 可控服务事件', () {
    late FakeTransport transport;
    late _Sink sink;
    late QwenRealtimeBridge bridge;
    late List<BridgeEvent> events;
    setUp(() async {
      transport = FakeTransport();
      sink = _Sink();
      events = [];
      bridge = QwenRealtimeBridge(
        transportFactory: transportFor(transport),
        audioSink: sink,
        credentialFetch: stubCredential,
      );
      bridge.events.listen(events.add);
      await bridge.connect(systemPrompt: '说一句训练指导', tools: const []);
    });
    tearDown(() => bridge.close());

    test('准备阶段真机顺序：模型口头说开始但没调工具，等本轮语义确认才倒数', () async {
      final m = TrainingStateMachine(initial: TrainingState.prepareReadyCheck);
      final decisions = <Completer<ReadyDecision>>[];
      final s = CoachSession(
        bridge: bridge,
        machine: m,
        orchestrator: Orchestrator(bridge: bridge, machine: m),
        decideReady: (_, _) {
          decisions.add(Completer<ReadyDecision>());
          return decisions.last.future;
        },
      );
      addTearDown(s.dispose);
      var starts = 0, unclear = 0;
      s.onReadyConfirmed = () {
        starts++;
        m.go(TrainingState.prepareCountdown);
      };
      s.onReadyUnclear = () => unclear++;
      s.askReady(
        exerciseName: '夹胸',
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 3,
      );
      transport.replyAudio('这组准备好了吗？', Uint8List(480), responseId: 'question');
      await drain();
      expect(sink.frames, 1);
      void start(String id) =>
          transport.emit('input_audio_buffer.speech_started', {'item_id': id});
      void stop(String id, {bool invalid = false}) => transport.emit(
        'input_audio_buffer.speech_stopped',
        {'item_id': id, if (invalid) 'reason': 'turn_invalid'},
      );
      void heard(String id, String text) => transport.emit(
        'conversation.item.input_audio_transcription.completed',
        {'item_id': id, 'transcript': text},
      );
      // 真实问题的顺序：用户说完，自发语音先于用户转写到达。
      start('a');
      stop('a');
      transport.replyAudio(
        '好嘞，我这边开始倒数了。',
        Uint8List(480),
        responseId: 'bad_ack',
      );
      heard('a', '准备好了。');
      await drain();
      expect(sink.frames, 1);
      expect(
        events.whereType<CoachTranscript>().any(
          (e) => e.responseId == 'bad_ack',
        ),
        isFalse,
      );
      expect(decisions, hasLength(1));
      // 半路改口；旧语义结果回来不得生效。
      start('b');
      heard('b', '等等，还没调好。');
      await drain();
      decisions.first.complete(ReadyDecision.confirm);
      stop('b');
      await drain();
      expect(starts, 0);
      decisions.last.complete(ReadyDecision.converse);
      await drain();
      transport.replyAudio('不着急。', Uint8List(480), responseId: 'reply');
      await drain();
      expect(sink.frames, 2);
      start('c');
      heard('c', '好了');
      stop('c', invalid: true);
      transport.emit(
        'conversation.item.ambient_audio_transcription.completed',
        {'transcript': '好了'},
      );
      await drain();
      expect(decisions, hasLength(2));
      start('d');
      stop('d');
      heard('d', '要连线吗？');
      await drain();
      decisions.last.complete(ReadyDecision.converse);
      await drain();
      transport.replyAudio('不用连线。', Uint8List(480), responseId: 'answer');
      await drain();
      expect(starts, 0);
      start('e');
      stop('e');
      heard('e', '听不清楚的输入');
      await drain();
      decisions.last.completeError(TimeoutException('offline'));
      await drain();
      expect(unclear, 1);
      expect(starts, 0);
      transport.replyAudio('现在可以开始了吗？', Uint8List(480), responseId: 'retry');
      await drain();
      start('f');
      stop('f');
      heard('d', '过期转写');
      heard('f', '咱们来吧');
      heard('f', '咱们来吧');
      await drain();
      expect(decisions, hasLength(5));
      decisions.last.complete(ReadyDecision.confirm);
      await drain();
      expect(starts, 1);
      expect(m.state, TrainingState.prepareCountdown);
    });

    test('真实动作规则与语音桥：先不同步再同步，分别收到当次纠错和有证据的改善', () async {
      final action = _bundledAction('seated_chest_press');
      final sdk = PecFlySession.createSession(
        action.toMessage(),
        view: 'front',
      );
      final adapter = SdkPerceptionAdapter.fromAction(action.action)!;
      final machine = TrainingStateMachine(initial: TrainingState.guiding);
      final o = Orchestrator(
        machine: machine,
        bridge: bridge,
        config: const CoachConfig(verdictWait: Duration(milliseconds: 2500)),
      )..coverage = coverageFor(action.id);
      final session = CoachSession(
        machine: machine,
        bridge: bridge,
        orchestrator: o,
      );
      addTearDown(session.dispose);
      final verdicts = <(int, String)>[];
      List<String> context() => [
        for (final msg in transport.sentOf('conversation.item.create'))
          if (msg['item'] case {
            'role': 'user',
            'content': [{'text': final String text}],
          })
            text,
      ];
      Future<void> feed(int start, int end) async {
        for (var i = start; i <= end; i++) {
          final row = sdk.update(chestPressPose(i));
          for (final e in row['events'] as List) {
            if (e['coach_rule_results'] case {
              'bilateral_sync': final String v,
            }) {
              verdicts.add((e['completed_reps'] as int, v));
            }
          }
          for (final event in adapter.onFrame(row, i * 20)) {
            session.onPerception(event);
          }
          // 与逐帧输入一致：同一帧的感知事件先送完，再处理该帧的异步观察。
          await Future<void>.value();
        }
      }

      await feed(0, 340);
      expect(verdicts, [(1, 'FAIL')]);
      expect(o.stats.errors['双手不同步']!.reps, {1});
      expect(
        context().any((s) => s.contains('第1/12次') && s.contains('双手不同步')),
        isTrue,
      );
      expect(context().where((s) => s.contains('通过了检查')), isEmpty);
      expect(transport.sentOf('response.create'), hasLength(1));
      // 只验证桥把服务端音频交给播放端，不把模拟回复当成千问听感。
      transport.replyAudio('下一下试试两手一起推出。', Uint8List(480), responseId: 'rep1');
      await drain();
      expect(sink.frames, 1);
      await feed(341, 625);
      expect(verdicts, [(1, 'FAIL'), (2, 'PASS')]);
      expect(o.repCount, 2);
      expect(
        context().where(
          (s) => s.contains('第2/12次') && s.contains('不要再提前面说过的问题'),
        ),
        isEmpty,
        reason: '同一次的具体改善，不能被另一条「别再提」的普通报数抵消',
      );
      expect(
        context().where(
          (s) =>
              s.contains('第2次') && s.contains('双手不同步') && s.contains('通过了检查'),
        ),
        hasLength(1),
      );
      expect(transport.sentOf('response.create'), hasLength(2));
      transport.replyAudio('这一下，两手同步了。', Uint8List(480), responseId: 'rep2');
      await drain();
      expect(sink.frames, 2);
    });

    test('用户开口时纠错只写入上下文，不抢用户的回合', () async {
      transport.emit('input_audio_buffer.speech_started');
      await drain();
      bridge.sendObservation(
        '第3次双手不同步',
        respond: true,
        priority: ObservationPriority.coaching,
      );
      expect(
        transport.sentOf('conversation.item.create').last.toString(),
        contains('第3次双手不同步'),
      );
      expect(transport.sentOf('response.create'), isEmpty);
      transport.emit('input_audio_buffer.speech_stopped');
      await drain();
      bridge.sendObservation(
        '第4次双手仍不同步',
        respond: true,
        priority: ObservationPriority.coaching,
      );
      expect(transport.sentOf('response.create'), hasLength(1));
    });
    test('暂停清掉排队的旧组提示，不打断他正在听的解释', () async {
      bridge.sendObservation(
        '回答用户的问题',
        respond: true,
        priority: ObservationPriority.high,
      );
      transport.emit('response.created', {
        'response': {'id': 'answer'},
      });
      await drain();
      bridge.sendObservation(
        '第2次提醒',
        respond: true,
        priority: ObservationPriority.coaching,
      );
      bridge.discardTrainingCues();
      transport.emit('response.done', {
        'response': {'id': 'answer', 'status': 'completed'},
      });
      await drain();
      expect(transport.sentOf('response.cancel'), isEmpty);
      expect(transport.sentOf('response.create'), hasLength(1));
    });
    test('失败且无首包：发独立失败事件，不伪装成正常回复或念错误', () async {
      bridge.sendObservation(
        '演示开场',
        respond: true,
        priority: ObservationPriority.high,
      );
      transport.emit('response.created', {
        'response': {'id': 'intro'},
      });
      transport.emit('response.done', {
        'response': {
          'id': 'intro',
          'status': 'failed',
          'status_details': {
            'error': {'message': 'synthetic failure'},
          },
        },
      });
      await drain();
      expect(transport.sentOf('response.create'), hasLength(1));
      expect(sink.frames, 0);
      expect(events.whereType<CoachReplyFailed>(), hasLength(1));
      expect(events.whereType<CoachTranscript>(), isEmpty);
    });
    test('服务错误不是教练字幕，也不进播放器', () async {
      transport.replyAudio('生成失败，请稍后重试。', Uint8List(480));
      await drain();
      expect(events.whereType<CoachTranscript>(), isEmpty);
      expect(sink.frames, 0);
      expect(events.whereType<LeakDetected>(), hasLength(1));
    });
    test('音频早于日志字幕：在首段检查窗口内连同音频一起丢弃', () async {
      transport.emit('response.created', {
        'response': {'id': 'r1'},
      });
      transport.emit('response.audio.delta', {
        'response_id': 'r1',
        'delta': base64Encode(Uint8List(480)),
      });
      await drain();
      expect(sink.frames, 0);
      transport.emit('response.audio_transcript.delta', {
        'response_id': 'r1',
        'delta': '[观察] 系统日志',
      });
      await drain();
      expect(events.whereType<LeakDetected>(), hasLength(1));
      expect(sink.frames, 0);
      expect(transport.sentOf('response.cancel'), hasLength(1));
    });
    test('两帧报同错、上一句超过4秒：第二次仍然有效，得到一次真实的音频交付', () async {
      final o = Orchestrator(
        bridge: bridge,
        machine: TrainingStateMachine(initial: TrainingState.guiding),
      );
      bridge.sendObservation(
        '上一条正在生成',
        respond: true,
        priority: ObservationPriority.high,
      );
      transport.emit('response.created', {
        'response': {'id': 'other'},
      });
      await drain();
      final adapter = SdkPerceptionAdapter(
        effortPhase: 'PUSHING',
        returnPhase: 'RETURNING',
      );
      void sdkFrame(Map<String, dynamic> f) {
        for (final event in adapter.onFrame(f, 0)) {
          o.onPerception(event);
        }
      }

      void badRep(int n) {
        sdkFrame({
          'row': {'valid': true, 'phase': 'PUSHING'},
          'completed_reps': n - 1,
          'errors': [
            {'code': 'bilateral_sync', 'repId': n, 'message': '双手同时推'},
          ],
        });
        sdkFrame({
          'row': {'valid': true, 'phase': 'RETURNING'},
          'completed_reps': n,
        });
      }

      badRep(1);
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      badRep(2);
      // 第二次在 3.2 秒冷却内，第一条在 4 秒有效期内一直没等到上一句话结束。
      await Future<void>.delayed(const Duration(milliseconds: 3100));
      transport.emit('response.done', {
        'response': {'id': 'other', 'status': 'completed'},
      });
      await drain();
      expect(o.stats.errors['双手不同步']!.count, 2);
      expect(transport.sentOf('response.create'), hasLength(2));
      transport.replyAudio(
        '下一下，让两手一起推。',
        Uint8List(480),
        responseId: 'correction',
      );
      await drain();
      expect(sink.frames, 1);
      badRep(3);
      expect(
        transport.sentOf('response.create'),
        hasLength(2),
        reason: '已经开始播放的同错不连环催',
      );
    });
  });
}
