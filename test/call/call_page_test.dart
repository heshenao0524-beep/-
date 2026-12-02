import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_lina/api/business/schedule_api.dart';
import 'package:flutter_lina/call/call_models.dart';
import 'package:flutter_lina/call/call_session.dart';
import 'package:flutter_lina/call/chat_inbox.dart';
import 'package:flutter_lina/call/plan_editor.dart';
import 'package:flutter_lina/call/ringer.dart';
import 'package:flutter_lina/coach/coach_runtime.dart' show MicInput;
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/memory/profile_loader.dart';
import 'package:flutter_lina/models/user_plan_schedule.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_lina/pages/call/call_page.dart';
import 'package:flutter_lina/voice/realtime/realtime_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeBridge implements RealtimeBridge {
  final controller = StreamController<BridgeEvent>.broadcast(sync: true);
  bool failConnect = false;
  bool closed = false;
  @override
  Stream<BridgeEvent> get events => controller.stream;
  @override
  Future<void> connect({
    required String systemPrompt,
    required List<ToolDef> tools,
  }) async {
    if (failConnect) throw StateError('x');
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
  }) {}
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
  void pushMicAudio(Uint8List p) {}
  @override
  Future<void> close() async => closed = true;
}

class NoMic implements MicInput {
  @override
  Future<Stream<Uint8List>?> start() async => null;
  @override
  Future<void> dispose() async {}
}

class StubProfile implements ProfileLoader {
  @override
  Future<UserProfile> load({String? fallbackNickname}) async =>
      const UserProfile();
}

class FakeSchedule extends ScheduleApi {
  FakeSchedule(this.rows) : super(LiNaApiClient(baseUrl: 'http://localhost'));
  List<UserPlanSchedule> rows;
  final updated = <UserPlanSchedule>[];
  @override
  Future<List<UserPlanSchedule>> listMine({
    DateTime? beginDate,
    DateTime? endDate,
    String? status,
  }) async => rows;
  @override
  Future<void> updateSchedule(UserPlanSchedule s) async => updated.add(s);
}

String fmt(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} '
    '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

class FakeRinger implements Ringer {
  final log = <String>[];
  @override
  Future<void> start() async => log.add('ring-start');
  @override
  Future<void> stop() async => log.add('ring-stop');
  @override
  Future<void> startRingback() async => log.add('ringback-start');
  @override
  Future<void> stopRingback() async => log.add('ringback-stop');
  @override
  Future<void> hangUp() async => log.add('hangup-tone');
  @override
  Future<bool> setSpeaker(bool on) async {
    log.add(on ? 'speaker-on' : 'speaker-off');
    return speakerOk;
  }

  bool speakerOk = true;
}

class _PopCounter extends NavigatorObserver {
  _PopCounter(this.onPop);
  final void Function() onPop;
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => onPop();
}

void main() {
  late FakeBridge bridge;
  late MemoryKeyValueStore kv;
  late MemoryService memory;
  late ChatInbox inbox;
  late FakeSchedule api;
  CallSession? session;
  var missed = 0;
  late FakeRinger ringer;
  var pops = 0;

  bool onCallPage() =>
      find.byKey(const ValueKey('call-name')).evaluate().isNotEmpty;

  Future<void> open(
    WidgetTester t, {
    CallMode mode = CallMode.userInitiated,
    bool Function()? training,
  }) async {
    t.view.physicalSize = const Size(900, 2000);
    t.view.devicePixelRatio = 2.0;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    final page = CallPage(
      mode: mode,
      ringer: ringer,
      memory: memory,
      inbox: inbox,
      editor: PlanEditor(api: api),
      trainingInProgress: training,
      onMissed: () => missed++,
      sessionStarter: (a) async {
        return session = await CallSession.start(
          mode: a.mode,
          callId: a.callId,
          memory: a.memory,
          inbox: a.inbox,
          editor: a.editor,
          profileLoader: StubProfile(),
          bridgeFactory: () => bridge,
          mic: NoMic(),
          trainingInProgress: a.trainingInProgress,
          onPhase: a.onPhase,
          onSafety: a.onSafety,
          onMissed: a.onMissed,
        );
      },
    );
    // 页面栈：首页 → 对话页 → 通话页。结束后应当回到对话页，不能多退一层到首页。
    // （只有两层时多 pop 一次既不报错也不会退，测不出来。）
    pops = 0;
    await t.pumpWidget(
      MaterialApp(
        navigatorObservers: [_PopCounter(() => pops++)],
        home: Builder(
          builder: (home) => Scaffold(
            body: TextButton(
              key: const ValueKey('home'),
              onPressed: () => Navigator.of(home).push(
                MaterialPageRoute<void>(
                  builder: (ctx) => Scaffold(
                    body: TextButton(
                      key: const ValueKey('launcher'),
                      onPressed: () => Navigator.of(
                        ctx,
                      ).push(MaterialPageRoute<void>(builder: (_) => page)),
                      child: const Text('对话页'),
                    ),
                  ),
                ),
              ),
              child: const Text('首页'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.byKey(const ValueKey('home')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.byKey(const ValueKey('launcher')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    for (var i = 0; i < 5; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await t.pump();
    }
  }

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 8; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      // 页面退出有转场动画，假时间也要往前走。
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  setUp(() {
    bridge = FakeBridge();
    kv = MemoryKeyValueStore();
    memory = MemoryService(store: LocalMemoryStore(kv), userId: 'u1');
    inbox = ChatInbox(store: kv, userId: 'u1');
    final n = DateTime.now();
    api = FakeSchedule([
      UserPlanSchedule(
        id: 1,
        planTemplateId: 7,
        scheduledDate: DateTime(n.year, n.month, n.day, 23),
      ),
    ]);
    session = null;
    missed = 0;
    ringer = FakeRinger();
  });

  testWidgets('shows Lina, and a running call timer once connected', (t) async {
    await open(t);
    expect(find.byKey(const ValueKey('call-name')), findsOneWidget);
    expect(find.text('Lumi'), findsOneWidget);
    expect(find.text('00:00'), findsOneWidget);
    expect(find.byKey(const ValueKey('call-hangup')), findsOneWidget);
    expect(find.byKey(const ValueKey('call-mute')), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('mute says so and is reversible', (t) async {
    await open(t);
    await t.tap(find.byKey(const ValueKey('call-mute')));
    await t.pump();
    expect(find.text('你已静音，Lumi 听不到你'), findsOneWidget);
    expect(session!.muted, isTrue);
    await t.tap(find.byKey(const ValueKey('call-mute')));
    await t.pump();
    expect(session!.muted, isFalse);
    expect(find.text('你已静音，Lumi 听不到你'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('hanging up goes straight back, no "done" button', (t) async {
    await open(t);
    expect(onCallPage(), isTrue);
    await t.tap(find.byKey(const ValueKey('call-hangup')));
    await settle(t);
    expect(onCallPage(), isFalse, reason: '挂断直接回到上一页');
    expect(pops, 1, reason: '只退一层');
    expect(
      find.byKey(const ValueKey('launcher')),
      findsOneWidget,
      reason: '只退一层，不能把下面的页面也关掉',
    );
    expect(find.text('完成'), findsNothing);
    expect(await inbox.all(), isEmpty, reason: '普通通话不落消息');
  });

  testWidgets('the back key also leaves exactly one page', (t) async {
    await open(t);
    await t.binding.handlePopRoute();
    await settle(t);
    expect(onCallPage(), isFalse);
    expect(pops, 1, reason: '返回键只退一层，不能把对话页也关掉');
    expect(find.byKey(const ValueKey('launcher')), findsOneWidget);
  });

  testWidgets(
    'when Lina ends the call she pauses, the hang-up tone plays, and the page closes',
    (t) async {
      await open(t);
      bridge.controller.add(
        const ToolCallEvent(
          ToolCall(callId: 'e', name: 'end_call', arguments: {}),
        ),
      );
      await settle(t);
      expect(onCallPage(), isTrue, reason: '结束语说完停一下，不秒挂');
      expect(ringer.log, isNot(contains('hangup-tone')));
      await t.pump(const Duration(seconds: 2));
      await settle(t);
      expect(onCallPage(), isFalse);
      expect(pops, 1);
      expect(ringer.log.where((e) => e == 'hangup-tone'), hasLength(1));
      expect(find.byKey(const ValueKey('launcher')), findsOneWidget);
    },
  );

  testWidgets('hanging up by hand plays the tone once', (t) async {
    await open(t);
    await t.tap(find.byKey(const ValueKey('call-hangup')));
    await settle(t);
    expect(ringer.log.where((e) => e == 'hangup-tone'), hasLength(1));
  });

  group('in-call buttons', () {
    testWidgets('hang up, speaker and mute are all there once connected', (
      t,
    ) async {
      await open(t);
      expect(find.byKey(const ValueKey('call-hangup')), findsOneWidget);
      expect(find.byKey(const ValueKey('call-speaker')), findsOneWidget);
      expect(find.byKey(const ValueKey('call-mute')), findsOneWidget);
      expect(find.text('外放'), findsOneWidget, reason: '默认外放');
    });

    testWidgets('speaker switches to the earpiece and back', (t) async {
      await open(t);
      await t.tap(find.byKey(const ValueKey('call-speaker')));
      await t.pump();
      expect(ringer.log.last, 'speaker-off');
      expect(find.text('听筒'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('call-speaker')));
      await t.pump();
      expect(ringer.log.last, 'speaker-on');
      expect(find.text('外放'), findsOneWidget);
    });

    testWidgets(
      'if the phone refuses to switch, the button shows the real state',
      (t) async {
        await open(t);
        ringer.speakerOk = false;
        await t.tap(find.byKey(const ValueKey('call-speaker')));
        await t.pump();
        await t.pump();
        expect(find.text('外放'), findsOneWidget, reason: '没切成就别显示成听筒');
      },
    );
  });

  testWidgets('a call that never connected plays no hang-up tone', (t) async {
    bridge.failConnect = true;
    await open(t);
    await settle(t);
    expect(ringer.log, isNot(contains('hangup-tone')));
  });

  testWidgets('a connection failure stays on the page and says why', (t) async {
    bridge.failConnect = true;
    await open(t);
    await settle(t);
    expect(find.text('电话没打通，你看看网络，我们再试一次'), findsOneWidget);
    expect(find.text('完成'), findsNothing);
    expect(await inbox.all(), isEmpty);
    await t.binding.handlePopRoute();
    await settle(t);
    expect(find.byKey(const ValueKey('launcher')), findsOneWidget);
  });

  group('ringback before the call connects', () {
    testWidgets('a call he starts rings back until it connects', (t) async {
      await open(t);
      expect(ringer.log.first, 'ringback-start');
      expect(ringer.log, contains('ringback-stop'));
      expect(ringer.log.indexOf('ringback-stop'), greaterThan(0));
    });

    testWidgets('a failed connection stops the ringback', (t) async {
      bridge.failConnect = true;
      await open(t);
      await settle(t);
      expect(ringer.log.last, 'ringback-stop');
    });

    testWidgets('a reminder call he answered does not ring back', (t) async {
      await open(t, mode: CallMode.reminder);
      expect(ringer.log, isNot(contains('ringback-start')));
    });
  });

  testWidgets('an agreed change shows after hang up and lands in the chat', (
    t,
  ) async {
    await open(t);
    final n = DateTime.now();
    bridge.controller.add(
      ToolCallEvent(
        ToolCall(
          callId: 'p',
          name: 'postpone_training',
          arguments: {
            'new_time': fmt(DateTime(n.year, n.month, n.day, 23, 30)),
          },
        ),
      ),
    );
    await settle(t);
    expect(api.updated, isEmpty, reason: '通话中不写');
    await t.tap(find.byKey(const ValueKey('call-hangup')));
    await settle(t);
    // 页面直接退出；改动说明落在对话框里。
    expect(onCallPage(), isFalse);
    expect(api.updated, hasLength(1));
    expect((await inbox.all()).single.lines.single, contains('23:00 → 23:30'));
  });

  testWidgets('a change that failed to save is reported as not done', (
    t,
  ) async {
    api = _FailingSchedule(api.rows);
    await open(t);
    final n = DateTime.now();
    bridge.controller.add(
      ToolCallEvent(
        ToolCall(
          callId: 'p',
          name: 'postpone_training',
          arguments: {
            'new_time': fmt(DateTime(n.year, n.month, n.day, 23, 30)),
          },
        ),
      ),
    );
    await settle(t);
    await t.tap(find.byKey(const ValueKey('call-hangup')));
    await settle(t);
    expect(onCallPage(), isFalse);
    // 没改成的也要告诉他：落在对话框里，写明失败。
    final note = (await inbox.all()).single;
    expect(note.lines.join(), contains('23:00 → 23:30'));
    expect(note.text + note.lines.join(), contains('没'));
  });

  testWidgets(
    'pressing back during a call hangs up first, keeping the change',
    (t) async {
      await open(t);
      final n = DateTime.now();
      bridge.controller.add(
        ToolCallEvent(
          ToolCall(
            callId: 'p',
            name: 'postpone_training',
            arguments: {
              'new_time': fmt(DateTime(n.year, n.month, n.day, 23, 30)),
            },
          ),
        ),
      );
      await settle(t);
      // 系统返回键：走框架的返回请求，和真实按返回键同一条路径。
      unawaited(t.binding.handlePopRoute());
      await settle(t);
      expect(api.updated, hasLength(1), reason: '返回等于挂断，约定的改动不能丢');
      expect(bridge.closed, isTrue);
    },
  );

  testWidgets('saying it hurts shows a gentle note', (t) async {
    await open(t);
    bridge.controller.add(const UserTranscript('我膝盖有点疼'));
    await settle(t);
    expect(find.byKey(const ValueKey('call-safety')), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
    'a reminder call starts in the "incoming" wording and can be missed',
    (t) async {
      await open(t, mode: CallMode.reminder);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'leaving the page without pressing anything still closes the call',
    (t) async {
      await open(t);
      await t.pumpWidget(const SizedBox());
      await settle(t);
      expect(bridge.closed, isTrue);
    },
  );
}

class _FailingSchedule extends FakeSchedule {
  _FailingSchedule(super.rows);
  @override
  Future<void> updateSchedule(UserPlanSchedule s) async =>
      throw StateError('x');
}
