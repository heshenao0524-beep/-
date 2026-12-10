import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_lina/api/business/schedule_api.dart';
import 'package:flutter_lina/call/call_models.dart';
import 'package:flutter_lina/call/call_session.dart';
import 'package:flutter_lina/call/chat_inbox.dart';
import 'package:flutter_lina/call/plan_editor.dart';
import 'package:flutter_lina/call/reminder_brief.dart';
import 'package:flutter_lina/coach/coach_runtime.dart' show MicInput;
import 'package:flutter_lina/memory/memory_models.dart';
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/memory/profile_loader.dart';
import 'package:flutter_lina/models/user_plan_schedule.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_lina/voice/live/live_bridge.dart';
import 'package:flutter_lina/voice/omni/omni_socket.dart';
import 'package:flutter_lina/voice/live/audio_sink.dart';
import 'package:flutter_test/flutter_test.dart';

import '../voice/fake_transport.dart';

class Obs {
  Obs(this.text, this.respond, [this.maxTokens]);
  final String text;
  final bool respond;
  final int? maxTokens;
}

class FakeBridge implements LiveBridge {
  final controller = StreamController<BridgeEvent>.broadcast(sync: true);
  final observations = <Obs>[];
  final mic = <Uint8List>[];
  String? prompt;
  List<ToolDef>? tools;
  bool failConnect = false;
  bool closed = false;

  @override
  Stream<BridgeEvent> get events => controller.stream;
  @override
  Future<void> connect({
    required String systemPrompt,
    required List<ToolDef> tools,
  }) async {
    if (failConnect) throw StateError('no network');
    prompt = systemPrompt;
    this.tools = tools;
  }

  @override
  Future<void> rollover(String s) async {}
  @override
  void sendObservation(
    String t, {
    required bool respond,
    bool fromPage = false,
    ObservationPriority priority = ObservationPriority.normal,
    int? maxOutputTokens,
    DateTime? expiresAt,
    void Function(String responseId)? onPlaybackStart,
  }) => observations.add(Obs(t, respond, maxOutputTokens));
  @override
  void cancelCurrentResponse() {}
  @override
  void setListenMode(ListenMode m) {}
  @override
  void sendToolResult(
    String id,
    Map<String, Object?> r, {
    bool respond = true,
  }) {}
  @override
  void pushMicAudio(Uint8List p) => mic.add(p);
  @override
  Future<void> close() async => closed = true;
}

class FakeMic implements MicInput {
  final stream = StreamController<Uint8List>();
  bool denied = false;
  bool disposed = false;

  @override
  Future<Stream<Uint8List>?> start() async => denied ? null : stream.stream;
  @override
  Future<void> dispose() async => disposed = true;
}

class StubProfile implements ProfileLoader {
  StubProfile([this.p = const UserProfile()]);
  final UserProfile p;
  bool fail = false;
  @override
  Future<UserProfile> load({String? fallbackNickname}) async {
    if (fail) throw StateError('x');
    return p;
  }
}

class FakeSchedule extends ScheduleApi {
  FakeSchedule([this.rows = const []])
    : super(LiNaApiClient(baseUrl: 'http://localhost'));
  final List<UserPlanSchedule> rows;
  @override
  Future<List<UserPlanSchedule>> listMine({
    DateTime? beginDate,
    DateTime? endDate,
    String? status,
  }) async => rows;
}

void main() {
  late FakeBridge bridge;
  late FakeMic mic;
  late MemoryKeyValueStore kv;
  late MemoryService memory;
  late ChatInbox inbox;

  Future<CallSession> start(
    CallMode mode, {
    UserProfile profile = const UserProfile(),
    StubProfile? loader,
    String? trainingTime,
    ReminderBrief? brief,
  }) => CallSession.start(
    mode: mode,
    callId: 'c1',
    memory: memory,
    inbox: inbox,
    editor: PlanEditor(api: FakeSchedule()),
    profileLoader: loader ?? StubProfile(profile),
    bridgeFactory: () => bridge,
    mic: mic,
    trainingTime: trainingTime,
    todayPlan: '胸部训练',
    reminderBrief: brief,
  );

  setUp(() {
    bridge = FakeBridge();
    mic = FakeMic();
    kv = MemoryKeyValueStore();
    memory = MemoryService(store: LocalMemoryStore(kv), userId: 'u1');
    inbox = ChatInbox(store: kv, userId: 'u1');
  });

  test('connecting makes the call active and Lina speaks first', () async {
    final s = await start(CallMode.userInitiated);
    expect(s.controller.phase, CallPhase.active);
    expect(bridge.observations.single.respond, isTrue);
    expect(bridge.observations.single.text, contains('他主动打来的'));
    expect(bridge.observations.single.text, contains('还不知道他想聊什么'));
    await s.dispose();
  });

  test('the reminder facts reach Lina, with room to say them', () async {
    final s = await start(
      CallMode.reminder,
      trainingTime: '19:30',
      brief: ReminderBrief(
        trainingAt: DateTime(2026, 11, 27, 19, 30),
        now: DateTime(2026, 11, 27, 19),
        bodyParts: const ['胸', '肩'],
        minutes: 34,
      ),
    );
    expect(bridge.prompt, contains('胸、肩'));
    expect(bridge.prompt, contains('大约34分钟'));
    expect(bridge.prompt, contains('晚上7点半'));
    expect(bridge.prompt, contains('还有30分钟'));
    // 事实也要在触发开口的那条观察里，只在系统提示词里她会漏说。
    final opening = bridge.observations.single.text;
    expect(opening, contains('胸、肩'));
    expect(opening, contains('大约34分钟'));
    expect(opening, contains('晚上7点半'));
    expect(opening, contains('还有30分钟'));
    expect(
      bridge.observations.single.maxTokens,
      greaterThanOrEqualTo(160),
      reason: '80 个 token 会把部位、时长、时间截断',
    );
    await s.dispose();
  });

  test('a reminder call tells Lina to remind him about the training', () async {
    final s = await start(CallMode.reminder, trainingTime: '19:00');
    expect(bridge.observations.single.text, contains('提醒来电'));
    expect(bridge.observations.single.text, contains('让他知道上面的安排'));
    expect(bridge.observations.single.text, contains('不调用工具'));
    // 只给事实和要做到的事，不再规定一步步怎么说。
    expect(bridge.observations.single.text, isNot(contains('叫他名字')));
    expect(bridge.prompt, contains('19:00'));
    expect(bridge.prompt, contains('提醒来电'));
    await s.dispose();
  });

  test('the prompt carries the profile, memory and today plan', () async {
    await memory.addPreference('组中少说点');
    await memory.addBodyStatus('最近膝盖不舒服');
    final s = await start(
      CallMode.userInitiated,
      profile: const UserProfile(nickname: '小雨', goal: '减脂', injuries: ['膝盖']),
    );
    expect(bridge.prompt, contains('小雨'));
    expect(bridge.prompt, contains('减脂'));
    expect(bridge.prompt, contains('组中少说点'));
    expect(bridge.prompt, contains('最近膝盖不舒服'));
    expect(bridge.prompt, contains('胸部训练'));
    await s.dispose();
  });

  test('omitting todayPlan resolves today schedule from PlanEditor', () async {
    final fixedNow = DateTime(2026, 11, 27, 10);
    final s = await CallSession.start(
      mode: CallMode.userInitiated,
      callId: 'c2',
      memory: memory,
      inbox: inbox,
      editor: PlanEditor(
        api: FakeSchedule([
          UserPlanSchedule(
            id: 3,
            planTemplateId: 8,
            scheduledDate: DateTime(2026, 11, 27, 20, 0),
            planName: '背部塑形',
            estMinutes: 40,
          ),
        ]),
        now: () => fixedNow,
      ),
      profileLoader: StubProfile(),
      bridgeFactory: () => bridge,
      mic: mic,
    );
    expect(bridge.prompt, contains('今天的计划：20:00 背部塑形（约40分钟）'));
    await s.dispose();
  });

  test('the prompt is honest that only postponing works', () async {
    final s = await start(CallMode.userInitiated);
    expect(bridge.prompt, contains('只能改训练的时间'));
    expect(bridge.prompt, contains('只想改这一次，还是以后都想在这个时间练'));
    expect(bridge.prompt, contains('不要答应，不要假装改了'));
    expect(bridge.prompt, contains('跟他确认'));
    await s.dispose();
  });

  test('only tools that can really be done are offered', () async {
    final s = await start(CallMode.userInitiated);
    final names = bridge.tools!.map((t) => t.name).toSet();
    expect(names, {
      'query_schedule_plan',
      'query_training_records',
      'query_user_profile',
      'query_memories_and_settings',
      'record_body_metrics',
      'get_plan',
      'schedule_reminder_call',
      'postpone_training',
      'change_preferred_time',
      'save_preference',
      'recall_exercise_history',
      'save_body_status',
      'note_today_state',
      'record_period_status',
      'end_call',
    });
    expect(names.contains('replace_exercise'), isFalse);
    expect(names.contains('set_rest_day'), isFalse);
    await s.dispose();
  });

  test('a failing profile or memory does not stop the call', () async {
    final loader = StubProfile()..fail = true;
    final broken = MemoryService(store: _Broken(), userId: 'u1');
    final s = await CallSession.start(
      mode: CallMode.userInitiated,
      callId: 'c1',
      memory: broken,
      inbox: inbox,
      editor: PlanEditor(api: FakeSchedule()),
      profileLoader: loader,
      bridgeFactory: () => bridge,
      mic: mic,
    );
    expect(s.controller.phase, CallPhase.active);
    expect(bridge.prompt, contains('未提供名字'));
    await s.dispose();
  });

  group('when the connection fails', () {
    test('the call ends at once and says why', () async {
      bridge.failConnect = true;
      final s = await start(CallMode.userInitiated);
      // 收尾（关连接、落通知）做完才置 ended，这里等它几个微任务。
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(s.controller.phase, CallPhase.ended);
      expect(s.controller.endReason, CallEndReason.connectFailed);
      expect(bridge.observations, isEmpty);
      await s.dispose();
    });

    test('the microphone is not opened', () async {
      bridge.failConnect = true;
      final s = await start(CallMode.userInitiated);
      mic.stream.add(Uint8List(4));
      await Future<void>.delayed(Duration.zero);
      expect(bridge.mic, isEmpty);
      await s.dispose();
    });

    test('nothing is left in the chat', () async {
      bridge.failConnect = true;
      final s = await start(CallMode.userInitiated);
      await s.dispose();
      expect(await inbox.all(), isEmpty);
    });
  });

  group('microphone', () {
    test('his voice reaches Lina', () async {
      final s = await start(CallMode.userInitiated);
      mic.stream.add(Uint8List.fromList([1, 2, 3]));
      await Future<void>.delayed(Duration.zero);
      expect(bridge.mic, hasLength(1));
      await s.dispose();
    });

    test('muting stops it, unmuting brings it back', () async {
      final s = await start(CallMode.userInitiated);
      s.setMuted(true);
      mic.stream.add(Uint8List(4));
      await Future<void>.delayed(Duration.zero);
      expect(bridge.mic, isEmpty);
      s.setMuted(false);
      mic.stream.add(Uint8List(4));
      await Future<void>.delayed(Duration.zero);
      expect(bridge.mic, hasLength(1));
      await s.dispose();
    });

    test('without permission the call still connects', () async {
      mic.denied = true;
      final s = await start(CallMode.userInitiated);
      expect(s.controller.phase, CallPhase.active);
      await s.dispose();
    });
  });

  test('hanging up closes the connection and the microphone', () async {
    final s = await start(CallMode.userInitiated);
    await s.hangUp();
    await s.dispose();
    expect(bridge.closed, isTrue);
    expect(mic.disposed, isTrue);
    expect(s.controller.phase, CallPhase.ended);
  });

  test('a call with no change writes nothing to the chat', () async {
    final s = await start(CallMode.userInitiated);
    await s.hangUp();
    await s.dispose();
    expect(await inbox.all(), isEmpty);
  });
  group('speaker and echo', () {
    for (final mode in CallMode.values) {
      test('${mode.name} uses the same Realtime voice as training', () async {
        final wire = FakeTransport(autoReply: false);
        final real = CallSession.realBridge(
          transportFactory: ({required credential, required model}) async {
            expect(model, coachRealtimeModel);
            return wire;
          },
          sink: _NullSink(),
          credentialFetch: stubCredential,
        );
        final opening = CallSession.start(
          mode: mode,
          callId: 'c1',
          memory: memory,
          inbox: inbox,
          editor: PlanEditor(api: FakeSchedule()),
          profileLoader: StubProfile(const UserProfile()),
          bridgeFactory: () => real,
          mic: mic,
        );
        for (var i = 0; i < 100 && !wire.controller.hasListener; i++) {
          await Future<void>.delayed(Duration.zero);
        }
        wire.emit('session.created', {
          'session': {'model': coachRealtimeModel},
        });
        final config = wire.sentOf('session.update').single['session'] as Map;
        expect(config['audio']['output']['voice'], coachRealtimeVoice);
        expect(config['turn_detection'], {'type': 'semantic_vad'});
        final names = (config['tools'] as List).map((t) => t['name']);
        expect(names, contains('schedule_reminder_call'));
        expect(names, isNot(contains('keep_watching')));
        wire.emit('session.updated', {
          'session': {'model': coachRealtimeModel, 'voice': coachRealtimeVoice},
        });
        final session = await opening;
        expect(session.controller.phase, CallPhase.active);
        session.setSpeaker(false);
        session.setSpeaker(true);
        expect(wire.sentOf('response.create'), hasLength(1));
        await session.dispose();
      });
    }
  });
}

class _Broken implements MemoryStore {
  @override
  Future<UserMemory> load(String userId) async => throw StateError('disk');
  @override
  Future<void> save(String userId, UserMemory memory) async =>
      throw StateError('disk');
  @override
  Future<void> clear(String userId) async => throw StateError('disk');
}

class _NullSink implements AudioSink {
  @override
  void write(Uint8List pcm16) {}
  @override
  Future<void> flush() async {}
}
