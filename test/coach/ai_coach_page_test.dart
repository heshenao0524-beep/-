import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lina/app/training_activity.dart';
import 'package:flutter_lina/call/call_models.dart';
import 'package:flutter_lina/api/business/schedule_api.dart';
import 'package:flutter_lina/call/chat_inbox.dart';
import 'package:flutter_lina/call/plan_editor.dart';
import 'package:flutter_lina/call/plan_tools.dart';
import 'package:flutter_lina/models/qwen_live_credential.dart';
import 'package:flutter_lina/models/user_plan_schedule.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_lina/voice/live/audio_sink.dart';
import 'package:flutter_lina/voice/live/live_chat_client.dart';
import 'package:flutter_lina/coach/persona_prompts.dart';
import 'package:flutter_lina/memory/memory_models.dart';
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/memory/profile_loader.dart';
import 'package:flutter_lina/pages/coach/ai_coach_page.dart';
import 'package:flutter_test/flutter_test.dart';

import '../voice/fake_transport.dart';
import '../support/coach_data_fixture.dart';
import '../call/call_controller_test.dart' as phone show FakeBridge, flush;
import 'package:flutter_lina/call/call_controller.dart';
import 'package:flutter_lina/coach/chat_history_store.dart';
import 'package:flutter_lina/coach/today_call_state_store.dart';
import 'package:flutter_lina/coach/user_data_tools.dart';
import 'package:flutter_lina/voice/live/live_bridge.dart';

/// 收到文字提问就像真服务一样回一句“好的”。
class _AutoReplyTransport extends FakeTransport {
  @override
  void send(String json) {
    super.send(json);
    final msg = jsonDecode(json) as Map;
    if (msg['type'] != 'session.item.create') return;
    final item = msg['item'] as Map?;
    if (item?['type'] != 'message') return;
    scheduleMicrotask(() => voice('好的'));
  }
}

/// 第一次提问回一个服务端 error 事件（像密钥无效那样），之后正常。
class _ErrorTransport extends FakeTransport {
  bool _failed = false;

  @override
  void send(String json) {
    super.send(json);
    final msg = jsonDecode(json) as Map;
    if (msg['type'] != 'session.item.create') return;
    final item = msg['item'] as Map?;
    if (item?['type'] != 'message') return;
    if (!_failed) {
      _failed = true;
      scheduleMicrotask(
        () => emit('error', {
          'error': {
            'type': 'invalid_request_error',
            'code': 'invalid_api_key',
            'message': 'invalid api key',
          },
        }),
      );
      return;
    }
    scheduleMicrotask(() => voice('好的'));
  }
}

class FakeSchedule extends ScheduleApi {
  FakeSchedule(this.rows) : super(LiNaApiClient(baseUrl: 'http://localhost'));
  List<UserPlanSchedule> rows;
  final updated = <UserPlanSchedule>[];
  bool failUpdate = false;
  @override
  Future<List<UserPlanSchedule>> listMine({
    DateTime? beginDate,
    DateTime? endDate,
    String? status,
  }) async => rows;
  @override
  Future<void> updateSchedule(UserPlanSchedule schedule) async {
    if (failUpdate) throw StateError('network');
    updated.add(schedule);
  }
}

class FakeSink implements AudioSink {
  final written = <Uint8List>[];
  int flushes = 0;
  @override
  void write(Uint8List pcm16) => written.add(pcm16);
  @override
  Future<void> flush() async => flushes++;
}

class StubProfile implements ProfileLoader {
  StubProfile([this.profile = const UserProfile()]);
  final UserProfile profile;
  @override
  Future<UserProfile> load({String? fallbackNickname}) async => profile;
}

final now = DateTime.now();
final _later = DateTime(
  now.year,
  now.month,
  now.day,
).add(const Duration(days: 1, hours: 19));

String _fmt(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} '
    '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
String _date(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

void main() {
  late MemoryKeyValueStore kv;
  late FakeSchedule schedules;
  late FakeSink sink;
  late MemoryService memory;
  /// 每个客户端一个新通道：页面重建客户端时，旧通道已经关了。
  late FakeTransport Function() makeTransport;
  final transports = <FakeTransport>[];

  /// 页面一共建了几个客户端：失败后是否重建会话，看这个数。
  var clientsBuilt = 0;

  /// 设了它，客户端每次建连取凭证都走它（用来模拟没网、第二次才成功）。
  late Future<QwenLiveCredential> Function({bool forceRefresh})
  fetchCredential;
  String? capturedInstructions;
  String? capturedVoice;
  List<Map<String, Object?>>? capturedTools;
  Future<Map<String, Object?>> Function(String, Map<String, Object?>)?
  toolHandler;

  setUp(() {
    // 页面里的朗读用原生 flutter_tts，测试环境没有，换成空实现。
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('flutter_tts'),
          (call) async => 1,
        );
    kv = MemoryKeyValueStore();
    memory = MemoryService(store: LocalMemoryStore(kv), userId: 'u1');
    makeTransport = _AutoReplyTransport.new;
    transports.clear();
    fetchCredential = stubCredential;
    clientsBuilt = 0;
    capturedInstructions = null;
    capturedVoice = null;
    capturedTools = null;
    toolHandler = null;
    schedules = FakeSchedule([]);
    sink = FakeSink();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('flutter_tts'), null);
  });

  LiveChatClient buildClient({
    required String instructions,
    required List<Map<String, Object?>> tools,
    required Future<Map<String, Object?>> Function(String, Map<String, Object?>)
    onToolCall,
    String? voice,
  }) => LiveChatClient(
    instructions: instructions,
    tools: tools,
    onToolCall: onToolCall,
    voice: voice,
    transportFactory: ({required credential, required model}) async {
      final t = makeTransport();
      transports.add(t);
      return t;
    },
    credentialFetch: fetchCredential,
  );

  Future<void> open(
    WidgetTester t, {
    UserProfile? profile,
    CoachDataTools? dataTools,
    TodayCallStateStore? todayState,
    ChatHistoryStore? historyStore,
  }) async {
    t.view.physicalSize = const Size(900, 2400);
    t.view.devicePixelRatio = 2.0;
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    await t.pumpWidget(
      MaterialApp(
        home: AiCoachPage(
          dataTools: dataTools,
          todayState: todayState ?? TodayCallStateStore(store: kv),
          historyStore: historyStore ?? ChatHistoryStore(store: kv),
          memory: memory,
          inbox: ChatInbox(store: kv, userId: 'u1'),
          profileLoader: StubProfile(profile ?? const UserProfile()),
          planEditor: PlanEditor(api: schedules, now: () => now),
          voiceSink: sink,
          clientFactory:
              ({
                required instructions,
                required tools,
                required onToolCall,
                voice,
              }) {
                clientsBuilt++;
                capturedInstructions = instructions;
                capturedVoice = voice;
                capturedTools = tools;
                toolHandler = onToolCall;
                return buildClient(
                  instructions: instructions,
                  tools: tools,
                  onToolCall: onToolCall,
                  voice: voice,
                );
              },
        ),
      ),
    );
    await t.pump();
  }

  Future<void> send(WidgetTester t, String text) async {
    await t.enterText(find.byType(TextField), text);
    await t.pump();
    final sendButton = find.byIcon(Icons.arrow_upward_rounded);
    if (sendButton.evaluate().isNotEmpty) {
      await t.tap(sendButton.first);
    } else {
      await t.testTextInput.receiveAction(TextInputAction.send);
    }
    for (var i = 0; i < 20; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  test('the chat prompt carries the same user facts as training', () {
    final text = buildChatPrompt(
      profile: const UserProfile(nickname: '小雨', goal: '减脂', injuries: ['膝盖']),
      memory: const MemorySnapshot(
        preferences: ['组中少说点'],
        bodyStatus: ['最近膝盖不舒服（3 天前）'],
        recentSummaries: ['昨天：蝴蝶机夹胸做了3组'],
      ),
    );
    expect(text, contains('小雨'));
    expect(text, contains('减脂'));
    expect(text, contains('膝盖'));
    expect(text, contains('组中少说点'));
    expect(text, contains('最近膝盖不舒服（3 天前）'));
    expect(text, contains('昨天：蝴蝶机夹胸做了3组'));
    expect(text, contains('只记他亲口说的'));
    expect(text, contains('不要编'));
  });

  test('missing facts are marked, not invented', () {
    final text = buildChatPrompt(
      profile: const UserProfile(),
      memory: const MemorySnapshot(),
    );
    expect(text, contains('未提供名字'));
    expect(text, contains('目标：未知'));
    expect(text, contains('伤病史：无'));
  });

  test(
    'the call prompt differs between a reminder and a user-initiated call',
    () {
      const p = UserProfile(nickname: '小雨');
      const m = MemorySnapshot();
      final reminder = buildCallPrompt(
        profile: p,
        memory: m,
        reminder: true,
        trainingTime: '19:00',
      );
      final manual = buildCallPrompt(profile: p, memory: m, reminder: false);
      expect(reminder, contains('提醒来电'));
      expect(reminder, contains('end_call'));
      expect(reminder, contains('19:00'));
      expect(manual, contains('用户主动打'));
      // 用户主动打的也要能挂：他说再见、没别的事了，Lina 说完结束语就挂。
      expect(manual, contains('end_call'));
      expect(reminder, contains('提醒他别忘了今天的训练'));
      expect(reminder, contains('不提“系统”“日志”“工具”'));
    },
  );

  testWidgets('body data saved by chat is visible on both outgoing and reminder calls', (t) async {
    final fixture = CoachDataFixture();
    await open(t, dataTools:fixture.session());
    await send(t, '帮我记今天体重六十八公斤');
    await t.runAsync(() async {
      final saved = await toolHandler!('record_body_metrics', {'weight_kg':68});
      expect(saved['status'],'saved');
      for (final mode in CallMode.values) {
        final b=phone.FakeBridge();
        final c=CallController(bridge:b,mode:mode,editor:PlanEditor(api:schedules),
          inbox:ChatInbox(store:kv,userId:'u1'),memory:memory,callId:'phone',dataTools:fixture.session())..start()..markConnected();
        try {
          b.controller.add(const ToolCallEvent(ToolCall(callId:'read',name:'query_user_profile',arguments:{'topic':'body_metrics'})));
          await phone.flush();
          expect((b.results['read']!['items'] as List).single['weight_kg'],68);
          expect(b.replies['read'],true);
        } finally {await c.dispose(); await b.controller.close();}
      }
    });
  });

  group('the chat coach uses the same voice setting as training and calls', () {
    test('an empty or default setting means no voice is specified', () {
      expect(AiCoachPage.clientVoice(''), isNull);
      expect(AiCoachPage.clientVoice('  '), isNull);
      expect(AiCoachPage.clientVoice('default'), isNull);
      expect(AiCoachPage.clientVoice('longanlingxin'), 'longanlingxin');
    });

    testWidgets('with nothing configured the session carries no voice field', (
      t,
    ) async {
      await open(t);
      await send(t, '你好');
      expect(capturedVoice, isNull);
      final session =
          transports.single.sentOf('session.update').single['session'] as Map;
      expect(session['voice'], isNull);
    });
  });

  group('the chat coach picks up memory written outside the conversation', () {
    testWidgets('a summary written after training reaches the next message', (
      t,
    ) async {
      await open(t);
      await send(t, '你好');
      expect(clientsBuilt, 1);
      expect(capturedInstructions, isNot(contains('蝴蝶机夹胸做了3组')));

      // 训练结束写入摘要；对话页在 Tab 里一直没销毁。
      await t.runAsync(
        () => memory.addSummary('蝴蝶机夹胸做了3组', MemorySource.training),
      );
      await send(t, '我刚练完');

      expect(clientsBuilt, 2, reason: '外部写了新记忆，下一条消息前要重新读');
      expect(capturedInstructions, contains('蝴蝶机夹胸做了3组'));
    });

    testWidgets('without outside changes the session and its context stay', (
      t,
    ) async {
      await open(t);
      await send(t, '你好');
      await send(t, '再问一句');
      expect(clientsBuilt, 1, reason: '不能每条消息都重连');
    });

    testWidgets('what the coach saved itself does not trigger a rebuild', (
      t,
    ) async {
      await open(t);
      await send(t, '你好');
      final r = await t.runAsync(
        () => toolHandler!('save_preference', {'text': '组中少说点'}),
      );
      expect(r!['ok'], isTrue);
      await send(t, '好的');
      expect(clientsBuilt, 1, reason: '这条是对话里自己写的，模型已经知道，重建会丢上下文');
    });

    testWidgets('recall_exercise_history finds, misses and is read-only', (
      t,
    ) async {
      await memory.recordSet(
        SetHistory(
          date: DateTime.now().subtract(const Duration(days: 1)),
          exerciseCode: 'squat',
          exerciseName: '深蹲',
          setIndex: 1,
          reps: 10,
          targetReps: 10,
          errors: const {},
        ),
      );
      await open(t);
      await send(t, '你好');
      final hit = await t.runAsync(
        () => toolHandler!('recall_exercise_history', {'exercise': '深蹲'}),
      );
      expect(hit!['ok'], isTrue);
      expect('${hit['history']}', contains('深蹲'));
      final miss = await t.runAsync(
        () => toolHandler!('recall_exercise_history', {'exercise': '硬拉'}),
      );
      expect(miss!['history'], isNull);
      expect(miss['note'], contains('没有这个动作的训练记录'));
      await send(t, '好的');
      expect(clientsBuilt, 1, reason: '只读，不能触发重建');
    });

    testWidgets('switching memory off outside also rebuilds', (t) async {
      await memory.addPreference('组中少说点');
      await open(t);
      await send(t, '你好');
      expect(capturedInstructions, contains('组中少说点'));
      await t.runAsync(() => memory.setEnabled(false));
      await send(t, '在吗');
      expect(clientsBuilt, 2);
      expect(capturedInstructions, isNot(contains('组中少说点')));
    });
  });

  testWidgets(
    'the first message builds the client with memory and the save tools',
    (t) async {
      await memory.addPreference('组中少说点');
      await memory.addBodyStatus('最近膝盖不舒服');
      await open(
        t,
        profile: const UserProfile(nickname: '小雨', goal: '减脂'),
      );
      expect(capturedInstructions, isNull, reason: '没发消息前不连');
      await send(t, '今天练什么');
      expect(capturedInstructions, contains('小雨'));
      expect(capturedInstructions, contains('组中少说点'));
      expect(capturedInstructions, contains('最近膝盖不舒服'));
      expect(capturedTools!.map((e) => e['name']), [
        'query_schedule_plan',
        'query_training_records',
        'query_user_profile',
        'query_memories_and_settings',
        'record_body_metrics',
        'save_preference',
        'save_body_status',
        'note_today_state',
        'record_period_status',
        'recall_exercise_history',
        'get_plan',
        'change_preferred_time',
        'change_training_time',
      ]);
    },
  );

  testWidgets(
    'today schedule and note_today_state flow from chat without polluting permanent memory',
    (t) async {
      final todayAt = DateTime(now.year, now.month, now.day, 19, 30);
      schedules.rows = [
        UserPlanSchedule(
          id: 9,
          planTemplateId: 3,
          scheduledDate: todayAt,
          planName: '胸肩力量',
          estMinutes: 45,
        ),
      ];
      final todayStore = TodayCallStateStore(store: kv);
      await memory.setEnabled(false);
      await open(t, todayState: todayStore);
      await send(t, '今天有点困，少报点数');
      expect(capturedInstructions, contains('今天的计划：19:30 胸肩力量（约45分钟）'));

      final res = await t.runAsync(
        () => toolHandler!('note_today_state', {'text': '今天有点困，少报点数'}),
      );
      expect(res, {'ok': true});
      expect(await todayStore.read('u1'), '今天有点困，少报点数');
      await send(t, '好的');
      expect(clientsBuilt, 1, reason: '写当天临时状态不应重建聊天会话');
      await memory.setEnabled(true);
      expect(await memory.entries(), isEmpty, reason: '当天临时状态不写入长期记忆');
    },
  );

  testWidgets(
    'streaming subtitle updates the coach bubble before settle and rolls back on mid-stream drop',
    (t) async {
      makeTransport = FakeTransport.new;
      await open(t);
      await t.enterText(find.byType(TextField), '怎么热身');
      await t.pump();
      await t.tap(find.byIcon(Icons.arrow_upward_rounded).first);
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();

      // 第一段流式字幕到达时，不等 550ms 静默判定即展示气泡并收起“正在想…”
      transports.single.subtitle('先做肩绕环');
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump();
      expect(find.text('先做肩绕环'), findsOneWidget);
      expect(find.textContaining('正在想'), findsNothing);

      // 中途断连：半截流式气泡应回滚，只保留系统重试提示
      transports.single.drop();
      for (var i = 0; i < 10; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await t.pump(const Duration(milliseconds: 20));
      }
      expect(find.text('先做肩绕环'), findsNothing);
      expect(find.byKey(const ValueKey('chat-system-notice')), findsOneWidget);
    },
  );

  testWidgets(
    'what the coach is asked to remember in chat is saved to the shared memory',
    (t) async {
      await open(t);
      await send(t, '以后少说点');
      final r1 = await t.runAsync(
        () => toolHandler!('save_preference', {'text': '少说点'}),
      );
      final r2 = await t.runAsync(
        () => toolHandler!('save_body_status', {'text': '肩膀酸'}),
      );
      expect(r1, {'ok': true});
      expect(r2, {'ok': true});
      final snap = await t.runAsync(() => memory.snapshot());
      expect(snap!.preferences, ['少说点']);
      expect(snap.bodyStatus.single, startsWith('肩膀酸'));
      // 来源记为聊天，训练页读同一份。
      final entries = await t.runAsync(() => memory.entries());
      expect(entries!.every((e) => e.source == MemorySource.chat), isTrue);
    },
  );

  testWidgets(
    'with memory off, the coach is told it was not saved and nothing is stored',
    (t) async {
      await memory.setEnabled(false);
      await open(t);
      await send(t, '以后少说点');
      final r = await t.runAsync(
        () => toolHandler!('save_preference', {'text': '少说点'}),
      );
      expect(r!['ok'], false);
      expect(r['reason'], contains('关闭'));
      await memory.setEnabled(true);
      expect((await memory.snapshot()).preferences, isEmpty);
    },
  );

  testWidgets('empty and unknown tool calls are refused', (t) async {
    await open(t);
    await send(t, 'x');
    final empty = await t.runAsync(
      () => toolHandler!('save_preference', {'text': '  '}),
    );
    final unknown = await t.runAsync(
      () => toolHandler!('delete_everything', {'text': 'x'}),
    );
    expect(empty!['ok'], false);
    expect(unknown!['ok'], false);
    expect((await memory.entries()), isEmpty);
  });

  group('phone button and notices', () {
    Future<void> openWith(
      WidgetTester t, {
      required ChatInbox inbox,
      Widget Function(BuildContext, CallMode)? callBuilder,
    }) async {
      t.view.physicalSize = const Size(900, 2400);
      t.view.devicePixelRatio = 2.0;
      addTearDown(() {
        t.view.resetPhysicalSize();
        t.view.resetDevicePixelRatio();
      });
      await t.pumpWidget(
        MaterialApp(
          home: AiCoachPage(
            memory: memory,
            inbox: inbox,
            profileLoader: StubProfile(),
            callBuilder: callBuilder,
          ),
        ),
      );
      for (var i = 0; i < 4; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await t.pump();
      }
    }

    PendingChange change(String s) =>
        PendingChange(kind: 'postpone', summary: s, scheduleId: 1);

    testWidgets(
      'the call button opens the call page as a user-initiated call',
      (t) async {
        CallMode? seen;
        await openWith(
          t,
          inbox: ChatInbox(store: kv, userId: 'u1'),
          callBuilder: (ctx, mode) {
            seen = mode;
            return const Scaffold(body: Text('通话页'));
          },
        );
        await t.tap(find.byTooltip('打电话给 Lumi'));
        await t.pumpAndSettle();
        expect(find.text('通话页'), findsOneWidget);
        expect(seen, CallMode.userInitiated);
      },
    );

    testWidgets('a plan change from a call shows in the chat', (t) async {
      final inbox = ChatInbox(store: kv, userId: 'u1');
      await inbox.recordCallChanges([
        AppliedChange(change: change('今天的训练：19:00 → 20:30'), ok: true),
      ], callId: 'c1');
      await openWith(t, inbox: inbox);
      expect(find.text('刚才电话里说好的，我已经帮你改好了'), findsOneWidget);
      expect(find.text('今天的训练：19:00 → 20:30'), findsOneWidget);
    });

    testWidgets('a missed call shows in the chat', (t) async {
      final inbox = ChatInbox(store: kv, userId: 'u1');
      await inbox.recordMissedCall(
        callId: 'r1',
        scheduledAt: DateTime(2026, 11, 26, 18, 30),
      );
      await openWith(t, inbox: inbox);
      expect(find.text('未接来电'), findsOneWidget);
      expect(find.text('18:30 的来电'), findsOneWidget);
    });

    testWidgets('tapping a missed call clears it, and it stays cleared', (
      t,
    ) async {
      final inbox = ChatInbox(store: kv, userId: 'u1');
      await inbox.recordMissedCall(
        callId: 'r1',
        scheduledAt: DateTime(2026, 11, 26, 18, 30),
      );
      await openWith(t, inbox: inbox);
      await t.tap(find.text('未接来电'));
      await t.pump();
      expect(find.text('未接来电'), findsNothing);
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      expect(await inbox.all(), isEmpty, reason: '删掉了，下次打开不会再出现');
    });

    testWidgets('clearing one notice keeps the others', (t) async {
      final inbox = ChatInbox(store: kv, userId: 'u1');
      await inbox.recordMissedCall(
        callId: 'r1',
        scheduledAt: DateTime(2026, 11, 26, 18, 30),
      );
      await inbox.recordMissedCall(
        callId: 'r2',
        scheduledAt: DateTime(2026, 11, 26, 19, 30),
      );
      await openWith(t, inbox: inbox);
      await t.tap(find.text('18:30 的来电'));
      await t.pump();
      expect(find.text('18:30 的来电'), findsNothing);
      expect(find.text('19:30 的来电'), findsOneWidget);
    });

    testWidgets('an ordinary chat with no calls shows no notices', (t) async {
      await openWith(
        t,
        inbox: ChatInbox(store: kv, userId: 'u1'),
      );
      expect(find.byKey(const ValueKey('notice-call-c1')), findsNothing);
      expect(find.text('电话'), findsNothing);
      expect(find.text('未接来电'), findsNothing);
    });

    testWidgets('showing them counts as reading them', (t) async {
      final inbox = ChatInbox(store: kv, userId: 'u1');
      await inbox.recordCallChanges([
        AppliedChange(change: change('x'), ok: true),
      ], callId: 'c1');
      expect(await inbox.unreadCount(), 1);
      await openWith(t, inbox: inbox);
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      expect(await t.runAsync(inbox.unreadCount), 0);
      // 已读不删除：再次打开仍能看到。
      expect(find.text('刚才电话里说好的，我已经帮你改好了'), findsOneWidget);
    });

    testWidgets('coming back from a call refreshes the notices', (t) async {
      final inbox = ChatInbox(store: kv, userId: 'u1');
      await openWith(
        t,
        inbox: inbox,
        callBuilder: (ctx, mode) => Scaffold(
          body: TextButton(
            onPressed: () async {
              // 通话页挂断时落一条消息，然后返回。
              await inbox.recordCallChanges([
                AppliedChange(change: change('今天的训练：19:00 → 20:30'), ok: true),
              ], callId: 'c9');
              if (ctx.mounted) Navigator.of(ctx).pop();
            },
            child: const Text('挂断'),
          ),
        ),
      );
      expect(find.text('今天的训练：19:00 → 20:30'), findsNothing);
      await t.tap(find.byTooltip('打电话给 Lumi'));
      await t.pumpAndSettle();
      await t.tap(find.text('挂断'));
      await t.pumpAndSettle();
      for (var i = 0; i < 4; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await t.pump();
      }
      expect(find.text('今天的训练：19:00 → 20:30'), findsOneWidget);
    });

    testWidgets('a failed change is shown as not done', (t) async {
      final inbox = ChatInbox(store: kv, userId: 'u1');
      await inbox.recordCallChanges([
        AppliedChange(
          change: change('今天的训练：19:00 → 20:30'),
          ok: false,
          reason: '这次没存上，你到计划页自己改一下',
        ),
      ], callId: 'c1');
      await openWith(t, inbox: inbox);
      expect(find.text('刚才电话里说的修改没改成，你到计划页自己改一下'), findsOneWidget);
      expect(find.textContaining('没改成：'), findsOneWidget);
    });

    testWidgets('a broken inbox does not stop the chat page from opening', (
      t,
    ) async {
      await openWith(
        t,
        inbox: ChatInbox(store: _BrokenKv(), userId: 'u1'),
      );
      expect(find.byType(TextField), findsOneWidget);
    });
  });

  testWidgets('chat and training read the very same memory', (t) async {
    await open(t);
    await send(t, 'x');
    await t.runAsync(
      () => toolHandler!('save_body_status', {'text': '最近膝盖不舒服'}),
    );
    // 训练页用同一个存储、同一个用户，拿到的快照里就有它。
    final training = MemoryService(store: LocalMemoryStore(kv), userId: 'u1');
    final snap = await t.runAsync(() => training.snapshot());
    expect(snap!.bodyStatus.single, startsWith('最近膝盖不舒服'));
    expect(snap.bodyStatusNote, contains('最近膝盖不舒服'));
  });

  testWidgets(
    'a profile or memory failure does not stop the chat from starting',
    (t) async {
      t.view.physicalSize = const Size(900, 2400);
      t.view.devicePixelRatio = 2.0;
      addTearDown(() {
        t.view.resetPhysicalSize();
        t.view.resetDevicePixelRatio();
      });
      final broken = MemoryService(store: _BrokenStore(), userId: 'u1');
      await t.pumpWidget(
        MaterialApp(
          home: AiCoachPage(
            memory: broken,
            inbox: ChatInbox(store: kv, userId: 'u1'),
            profileLoader: _ThrowingProfile(),
            clientFactory:
                ({
                  required instructions,
                  required tools,
                  required onToolCall,
                  voice,
                }) {
                  capturedInstructions = instructions;
                  return buildClient(
                    instructions: instructions,
                    tools: tools,
                    onToolCall: onToolCall,
                  );
                },
          ),
        ),
      );
      await t.pump();
      await send(t, '你好');
      expect(capturedInstructions, isNotNull);
      expect(capturedInstructions, contains('未提供名字'));
    },
  );
  group('the chat coach can see and change the plan', () {
    Future<void> ready(WidgetTester t) async {
      schedules.rows = [
        UserPlanSchedule(id: 1, planTemplateId: 7, scheduledDate: _later),
      ];
      await open(t);
      await send(t, '帮我改一下时间');
      expect(toolHandler, isNotNull);
    }

    testWidgets('it can read the plan', (t) async {
      await ready(t);
      final r = await t.runAsync(() => toolHandler!('get_plan', {}));
      final plans = r!['plans'] as List;
      expect(plans, hasLength(1));
      expect((plans.single as Map)['time'], '19:00');
    });

    testWidgets(
      'changing the time saves at once and tells reminders to replan',
      (t) async {
        await ready(t);
        final signals = <void>[];
        final sub = ScheduleChanges.stream.listen(signals.add);
        addTearDown(sub.cancel);
        final to = _later.add(const Duration(hours: 1, minutes: 30));
        final r = await t.runAsync(
          () => toolHandler!('change_training_time', {
            'new_time': _fmt(to),
            'date': _date(_later),
          }),
        );
        await t.runAsync(() => Future<void>.delayed(Duration.zero));
        expect(r!['ok'], isTrue);
        expect(schedules.updated.single.scheduledDate, to);
        expect(signals, hasLength(1), reason: '改了时间，提醒来电要按新时间重排');
      },
    );

    testWidgets('changing it from now on moves later trainings and replans', (
      t,
    ) async {
      schedules.rows = [
        UserPlanSchedule(id: 1, planTemplateId: 7, scheduledDate: _later),
        UserPlanSchedule(
          id: 2,
          planTemplateId: 7,
          scheduledDate: _later.add(const Duration(days: 1)),
        ),
      ];
      await open(t);
      await send(t, '你好');
      final signals = <void>[];
      final sub = ScheduleChanges.stream.listen(signals.add);
      addTearDown(sub.cancel);
      final r = await t.runAsync(
        () => toolHandler!('change_preferred_time', {'time': '21:15'}),
      );
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(r!['ok'], isTrue);
      expect(schedules.updated.map((u) => u.scheduledDate.hour), [21, 21]);
      expect(schedules.updated.map((u) => u.scheduledDate.minute), [15, 15]);
      expect(r['note'], contains('偏好时间暂时改不了'), reason: '后端接口没上线时如实说');
      expect(signals, hasLength(1));
    });

    testWidgets('a refused change saves nothing and does not replan', (
      t,
    ) async {
      await ready(t);
      final signals = <void>[];
      final sub = ScheduleChanges.stream.listen(signals.add);
      addTearDown(sub.cancel);
      final r = await t.runAsync(
        () => toolHandler!('change_training_time', {'new_time': '明晚八点'}),
      );
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(r!['ok'], isFalse);
      expect(schedules.updated, isEmpty);
      expect(signals, isEmpty);
    });

    testWidgets(
      'during training today\'s plan is locked, after it goes through',
      (t) async {
        final today = DateTime(now.year, now.month, now.day, 23);
        schedules.rows = [
          UserPlanSchedule(id: 1, planTemplateId: 7, scheduledDate: today),
        ];
        await open(t);
        await send(t, '帮我改一下时间');
        addTearDown(() => TrainingActivity.inProgress.value = false);
        final to = today.add(const Duration(minutes: 50));
        final args = {'new_time': _fmt(to), 'date': _date(today)};
        TrainingActivity.inProgress.value = true;
        final locked = await t.runAsync(
          () => toolHandler!('change_training_time', args),
        );
        expect(locked!['ok'], isFalse);
        expect(locked['reason'], contains('训练进行中'));
        expect(schedules.updated, isEmpty);
        final longTerm = await t.runAsync(
          () => toolHandler!('change_preferred_time', {'time': '21:15'}),
        );
        expect(longTerm!['ok'], isFalse);
        expect(schedules.updated, isEmpty);
        // 每次改动时才读开关：训练结束后同一个页面立刻能改。
        TrainingActivity.inProgress.value = false;
        final r = await t.runAsync(
          () => toolHandler!('change_training_time', args),
        );
        expect(r!['ok'], isTrue);
        expect(schedules.updated, hasLength(1));
      },
      skip: now.hour >= 22,
    ); // 要把今天 23 点的训练往后挪，太晚时间会过期

    testWidgets('a failed save tells the coach and does not replan', (t) async {
      await ready(t);
      schedules.failUpdate = true;
      final signals = <void>[];
      final sub = ScheduleChanges.stream.listen(signals.add);
      addTearDown(sub.cancel);
      final to = _later.add(const Duration(hours: 1));
      final r = await t.runAsync(
        () => toolHandler!('change_training_time', {
          'new_time': _fmt(to),
          'date': _date(_later),
        }),
      );
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(r!['ok'], isFalse);
      expect(signals, isEmpty);
    });

    test('the chat prompt says what it can and cannot change', () {
      final text = buildChatPrompt(
        profile: const UserProfile(),
        memory: const MemorySnapshot(),
      );
      expect(text, contains('change_training_time'));
      expect(text, contains('他同意了就改'));
      expect(text, contains('只能改训练的时间'));
      expect(text, contains('设置 → 提醒来电'));
    });
  });

  group(
    'when the model cannot be reached, the app never answers as the coach',
    () {
      const question = '今天有点累，训练怎么调整？';
      const notice = '我这边没连上，这条没发出去，你再发一次';
      final localAdvice = ['组数减半', '3×12', '我在。', '按首页的排期'];

      Future<void> settle(WidgetTester t) async {
        for (var i = 0; i < 20; i++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await t.pump(const Duration(milliseconds: 50));
        }
      }

      testWidgets('no network: a plain notice with a retry, no coaching text', (
        t,
      ) async {
        fetchCredential = ({bool forceRefresh = false}) async =>
            throw StateError('no network');
        await open(t);
        await send(t, question);
        expect(find.text(notice), findsOneWidget);
        expect(find.text('重试'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('chat-system-notice')),
          findsOneWidget,
        );
        for (final fragment in localAdvice) {
          expect(find.textContaining(fragment), findsNothing);
        }
      });

      testWidgets('a server error event is shown the same way', (t) async {
        makeTransport = _ErrorTransport.new;
        await open(t);
        await send(t, '你好');
        expect(find.text(notice), findsOneWidget);
        expect(
          find.byKey(const ValueKey('chat-system-notice')),
          findsOneWidget,
        );
      });

      testWidgets(
        'retry sends the same question again without duplicating it',
        (t) async {
          var attempts = 0;
          fetchCredential = ({bool forceRefresh = false}) async {
            attempts++;
            if (attempts == 1) throw StateError('no network');
            return stubCredential();
          };
          await open(t);
          await send(t, question);
          expect(find.text(question), findsOneWidget);

          await t.tap(find.text('重试'));
          await settle(t);
          expect(find.text(notice), findsNothing);
          expect(find.text(question), findsOneWidget);
          expect(find.text('好的'), findsOneWidget);
          expect(attempts, 2);
        },
      );

      testWidgets('a server error keeps the session and its context', (
        t,
      ) async {
        makeTransport = _ErrorTransport.new;
        await open(t);
        await send(t, '你好');
        expect(find.text(notice), findsOneWidget);
        await t.tap(find.text('重试'));
        await settle(t);
        expect(clientsBuilt, 1, reason: '服务端报错连接还在，不该把对话上下文一起丢掉');
      });

      testWidgets('a failed connection starts a fresh session on retry', (
        t,
      ) async {
        var attempts = 0;
        fetchCredential = ({bool forceRefresh = false}) async {
          attempts++;
          if (attempts == 1) throw StateError('no network');
          return stubCredential();
        };
        await open(t);
        await send(t, question);
        expect(clientsBuilt, 1);
        await t.tap(find.text('重试'));
        await settle(t);
        expect(clientsBuilt, 2, reason: '连接没建起来，重试要重新读档案和记忆');
        expect(find.text('好的'), findsOneWidget);
      });

      testWidgets('retry does not wipe what he is typing meanwhile', (t) async {
        var attempts = 0;
        fetchCredential = ({bool forceRefresh = false}) async {
          attempts++;
          if (attempts == 1) throw StateError('no network');
          return stubCredential();
        };
        await open(t);
        await send(t, question);
        await t.enterText(find.byType(TextField), '另一句还没发的话');
        await t.pump();
        await t.tap(find.text('重试'));
        await settle(t);
        expect(find.text('好的'), findsOneWidget);
        final field = t.widget<TextField>(find.byType(TextField));
        expect(field.controller!.text, '另一句还没发的话');
      });

      testWidgets('an old notice cannot be retried once he moved on', (
        t,
      ) async {
        var attempts = 0;
        fetchCredential = ({bool forceRefresh = false}) async {
          attempts++;
          if (attempts == 1) throw StateError('no network');
          return stubCredential();
        };
        await open(t);
        await send(t, question);
        expect(find.text('重试'), findsOneWidget);
        await send(t, '换个问题');
        expect(find.text('好的'), findsOneWidget);
        expect(find.text('重试'), findsNothing);
      });

      testWidgets('the failure is logged with its exception type', (t) async {
        final logs = <String>[];
        final old = debugPrint;
        debugPrint = (String? m, {int? wrapWidth}) => logs.add(m ?? '');
        try {
          fetchCredential = ({bool forceRefresh = false}) async =>
              throw StateError('no network');
          await open(t);
          await send(t, question);
        } finally {
          // 测试结束前必须还原，否则框架会报「基础变量被改动」。
          debugPrint = old;
        }
        expect(
          logs.any((l) => l.contains('[Lina][chat] 文字提问失败：StateError')),
          isTrue,
        );
      });

      testWidgets('a good reply is logged by length only, never by content', (
        t,
      ) async {
        final logs = <String>[];
        final old = debugPrint;
        debugPrint = (String? m, {int? wrapWidth}) => logs.add(m ?? '');
        try {
          await open(t);
          await send(t, '你好');
        } finally {
          debugPrint = old;
        }
        expect(find.text('好的'), findsOneWidget);
        expect(logs.any((l) => l.contains('[Lina][chat] 教练回复 2 字')), isTrue);
        expect(logs.any((l) => l.contains('好的')), isFalse);
      });
    },
  );

  group('the chat coach speaks in Lina\'s own voice', () {
    testWidgets('a typed message does not speak', (t) async {
      await open(t);
      await send(t, '你好');
      expect(sink.written, isEmpty, reason: '文字提问即使收到下行音频也不外放');
      expect(transports.single.prompts, ['你好']);
    });
  });

  testWidgets('today chat history is persisted, restored and viewable in sheet', (
    t,
  ) async {
    final store = ChatHistoryStore(store: kv);
    await open(t, historyStore: store);
    await send(t, '今天练完拉伸什么');
    expect((await store.loadToday('u1')).length, 2);

    // 重新挂载新页面：自动恢复当天的对话气泡，且打开历史面板能查看并清空。
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump();
    await open(t, historyStore: store);
    for (var i = 0; i < 4; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await t.pump();
    }
    expect(find.text('今天练完拉伸什么'), findsOneWidget);

    await t.tap(find.byTooltip('历史对话'));
    await t.pumpAndSettle();
    expect(find.text('历史对话'), findsOneWidget);
    expect(find.text('清空记录'), findsOneWidget);
    await t.tap(find.text('清空记录'));
    await t.pumpAndSettle();
    expect(await store.listAll('u1'), isEmpty);
  });
}

class _BrokenStore implements MemoryStore {
  @override
  Future<UserMemory> load(String userId) async => throw StateError('disk');
  @override
  Future<void> save(String userId, UserMemory memory) async =>
    throw StateError('disk');
  @override
  Future<void> clear(String userId) async => throw StateError('disk');
}

class _ThrowingProfile implements ProfileLoader {
  @override
  Future<UserProfile> load({String? fallbackNickname}) async =>
    throw StateError('network');
}

class _BrokenKv implements KeyValueStore {
  @override
  Future<String?> read(String key) async => throw StateError('disk');
  @override
  Future<void> write(String key, String value) async =>
    throw StateError('disk');
  @override
  Future<void> delete(String key) async => throw StateError('disk');
}