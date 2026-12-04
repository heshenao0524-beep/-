import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lina/api/business/schedule_api.dart';
import 'package:flutter_lina/call/call_controller.dart';
import 'package:flutter_lina/call/call_models.dart';
import 'package:flutter_lina/call/call_session.dart';
import 'package:flutter_lina/call/chat_inbox.dart';
import 'package:flutter_lina/call/plan_editor.dart';
import 'package:flutter_lina/coach/care_cue_builder.dart';
import 'package:flutter_lina/coach/coach_config.dart';
import 'package:flutter_lina/coach/coach_context.dart';
import 'package:flutter_lina/coach/coach_prompts.dart';
import 'package:flutter_lina/coach/coach_runtime.dart';
import 'package:flutter_lina/coach/observation_builder.dart';
import 'package:flutter_lina/coach/orchestrator.dart';
import 'package:flutter_lina/coach/perception_event.dart';
import 'package:flutter_lina/coach/period_record_store.dart';
import 'package:flutter_lina/coach/sdk_perception_adapter.dart';
import 'package:flutter_lina/coach/today_call_state_store.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/fitness/rep_feedback.dart';
import 'package:flutter_lina/fitness/wrist_feedback_gate.dart';
import 'package:flutter_lina/memory/memory_models.dart';
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/memory/profile_loader.dart';
import 'package:flutter_lina/models/v1/training_profile.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_lina/pages/coach/ai_coach_page.dart';
import 'package:flutter_lina/pages/mine/training_profile_page.dart';
import 'package:flutter_lina/voice/live/leak_detector.dart';
import 'package:flutter_lina/voice/live/live_bridge.dart';
import 'package:flutter_lina/voice/live/live_chat_client.dart';
import 'package:flutter_test/flutter_test.dart';

import '../call/call_controller_test.dart' as phone show FakeBridge, flush;
import '../voice/fake_transport.dart';

class _SentObs {
  const _SentObs(this.text, this.respond, this.priority);
  final String text;
  final bool respond;
  final ObservationPriority priority;
}

class _AuditBridge implements LiveBridge {
  final sent = <_SentObs>[];
  String? connectedPrompt;
  final _events = StreamController<BridgeEvent>.broadcast();

  @override
  Stream<BridgeEvent> get events => _events.stream;

  @override
  Future<void> connect({
    required String systemPrompt,
    required List<ToolDef> tools,
  }) async {
    connectedPrompt = systemPrompt;
  }

  @override
  void setListenMode(ListenMode mode) {}

  @override
  void pushMicAudio(Uint8List pcm16) {}

  @override
  void sendObservation(
    String text, {
    required bool respond,
    ObservationPriority priority = ObservationPriority.normal,
    bool fromPage = false,
    void Function(String responseId)? onPlaybackStart,
    int? maxOutputTokens,
    DateTime? expiresAt,
  }) {
    sent.add(_SentObs(text, respond, priority));
    onPlaybackStart?.call('r1');
  }

  @override
  void sendToolResult(
    String callId,
    Map<String, Object?> result, {
    bool respond = true,
  }) {}

  @override
  void cancelCurrentResponse() {}

  @override
  Future<void> rollover(String systemPrompt) async {}

  @override
  Future<void> close() => _events.close();
}

class _StubProfile implements ProfileLoader {
  _StubProfile(this.profile);
  final UserProfile profile;

  @override
  Future<UserProfile> load({String? fallbackNickname}) async => profile;
}

class _NoopSchedule extends ScheduleApi {
  _NoopSchedule() : super(LiNaApiClient(baseUrl: 'http://localhost'));

  @override
  Future<List<Never>> listMine({
    DateTime? beginDate,
    DateTime? endDate,
    String? status,
  }) async => const [];
}

class _NoopMic implements MicInput {
  @override
  Future<Stream<Uint8List>?> start() async => const Stream.empty();
  @override
  Future<void> dispose() async {}
}

class _AutoReplyTransport extends FakeTransport {
  bool _configured = false;

  @override
  void send(String json) {
    super.send(json);
    final msg = jsonDecode(json) as Map;
    if (msg['type'] == 'session.update') {
      _configured = true;
      return;
    }
    if (!_configured || msg['type'] != 'session.item.create') return;
    final item = msg['item'] as Map?;
    if (item?['type'] != 'message') return;
    scheduleMicrotask(() => voice('收到，今天慢慢来就好'));
  }
}

Map<String, dynamic> _finalRepFrame({
  required int repId,
  required int completedReps,
  required String phase,
}) => {
  'row': {'valid': true, 'phase': phase},
  'completed_reps': completedReps,
  'events': [
    {
      'feedback_stage': 'final',
      'status': 'complete_settled_return',
      'rep_id': repId,
      'completed_reps': completedReps,
      'start': {'timestamp_sec': (repId - 1) * 2.0},
      'end': {'timestamp_sec': repId * 2.0 - 0.5},
      'completed_rep_corrections': <String, Object?>{},
      'coach_rule_results': <String, Object?>{},
    },
  ],
  'errors': const <Object?>[],
};

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('flutter_tts'),
          (call) async => 1,
        );
    PeriodRecordStore.useStoreForTesting(null);
    TodayCallStateStore.useStoreForTesting(null);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('flutter_tts'), null);
    PeriodRecordStore.useStoreForTesting(null);
    TodayCallStateStore.useStoreForTesting(null);
  });

  group('链路 1：实时带训手腕正反馈、防假夸、异步手腕对齐与大白话零泄露', () {
    test('塌腕改好触发 RulePassEvent 即刻夸奖；遮挡未评估绝不假造通过', () {
      final bridge = _AuditBridge();
      final machine = TrainingStateMachine(initial: TrainingState.guiding);
      final orchestrator = Orchestrator(
        bridge: bridge,
        machine: machine,
        config: const CoachConfig(verdictWait: Duration.zero),
      )..startSet(targetReps: 10);
      final adapter = SdkPerceptionAdapter(
        effortPhase: 'CLOSING',
        returnPhase: 'OPENING',
      );
      final corrections = <RepCorrection>[];
      final feedback = RepFeedback(corrections.add);

      // 第 1 次：左手塌腕 -> 触发塌腕纠错，且携带零基础白话做法。
      for (final e in adapter.onFrame({
        'row': {'valid': true, 'phase': 'CLOSING'},
        'completed_reps': 0,
        'events': const [],
      }, 100)) {
        orchestrator.onPerception(e);
      }
      for (final e in adapter.onFrame(
        _finalRepFrame(repId: 1, completedReps: 1, phase: 'OPENING'),
        1200,
      )) {
        orchestrator.onPerception(e);
      }
      feedback.observeWrist(
        1.0,
        const WristFeedbackUpdate(
          left: WristState.dorsiflexion,
          right: WristState.normal,
        ),
      );
      feedback.finish(
        (_finalRepFrame(repId: 1, completedReps: 1, phase: 'OPENING')['events']
                as List)
            .single
            as Map,
      );
      expect(corrections.last.wrist?.left, isTrue);
      expect(corrections.last.wristNormalObserved, isFalse);
      final v1 = adapter.wristVerdict(
        1200,
        repId: 1,
        left: corrections.last.wrist?.left,
        right: corrections.last.wrist?.right,
        normalObserved: corrections.last.wristNormalObserved,
      );
      expect(v1, isA<FormErrorEvent>());
      orchestrator.onPerception(v1!);

      // 第 2 次：手腕被遮挡（unavailable / unclear）-> 绝不伪造 RulePassEvent。
      for (final e in adapter.onFrame({
        'row': {'valid': true, 'phase': 'CLOSING'},
        'completed_reps': 1,
        'events': const [],
      }, 2100)) {
        orchestrator.onPerception(e);
      }
      for (final e in adapter.onFrame(
        _finalRepFrame(repId: 2, completedReps: 2, phase: 'OPENING'),
        3200,
      )) {
        orchestrator.onPerception(e);
      }
      feedback.observeWrist(
        3.0,
        const WristFeedbackUpdate(
          left: WristState.unavailable,
          right: WristState.unclear,
        ),
      );
      feedback.finish(
        (_finalRepFrame(repId: 2, completedReps: 2, phase: 'OPENING')['events']
                as List)
            .single
            as Map,
      );
      expect(corrections.last.wristNormalObserved, isFalse);
      final v2 = adapter.wristVerdict(
        3200,
        repId: 2,
        left: corrections.last.wrist?.left,
        right: corrections.last.wrist?.right,
        normalObserved: corrections.last.wristNormalObserved,
      );
      expect(v2, isNull, reason: '遮挡或不可见不能当成手腕改好了');
      expect(
        bridge.sent.where((s) => s.text.contains('通过了检查')),
        isEmpty,
      );

      // 第 3 次：明确观测到双腕中立（WristState.normal）-> 发出 RulePassEvent('塌腕') 即刻夸奖！
      for (final e in adapter.onFrame({
        'row': {'valid': true, 'phase': 'CLOSING'},
        'completed_reps': 2,
        'events': const [],
      }, 4100)) {
        orchestrator.onPerception(e);
      }
      for (final e in adapter.onFrame(
        _finalRepFrame(repId: 3, completedReps: 3, phase: 'OPENING'),
        5200,
      )) {
        orchestrator.onPerception(e);
      }
      feedback.observeWrist(
        5.0,
        const WristFeedbackUpdate(
          left: WristState.normal,
          right: WristState.normal,
        ),
      );
      feedback.finish(
        (_finalRepFrame(repId: 3, completedReps: 3, phase: 'OPENING')['events']
                as List)
            .single
            as Map,
      );
      expect(corrections.last.wristNormalObserved, isTrue);
      final v3 = adapter.wristVerdict(
        5200,
        repId: 3,
        left: corrections.last.wrist?.left,
        right: corrections.last.wrist?.right,
        normalObserved: corrections.last.wristNormalObserved,
      );
      expect(v3, isA<RulePassEvent>());
      orchestrator.onPerception(v3!);
      expect(bridge.sent.last.text, contains('第3次，刚才的「塌腕」这项通过了检查'));
      expect(bridge.sent.last.priority, ObservationPriority.coaching);
    });

    test('真机异步腕部模型晚到 80ms 时，暂缓释放顶点，绝不先夸没错再报塌腕', () {
      fakeAsync((async) {
        final bridge = _AuditBridge();
        final machine = TrainingStateMachine(initial: TrainingState.guiding);
        final orchestrator = Orchestrator(
          bridge: bridge,
          machine: machine,
          config: const CoachConfig(
            verdictWait: Duration(milliseconds: 2500),
          ),
        )..startSet(targetReps: 10);

        RepCorrection? resolved;
        final feedback = RepFeedback((c) => resolved = c);

        // 顶点与 SDK end 到达，但腕部采样还在路上（waitForWrist: true）。
        orchestrator.onPerception(
          const RepPhaseEvent(500, phase: RepPhase.peak, repIndex: 1),
        );
        orchestrator.onPerception(
          const RepPhaseEvent(900, phase: RepPhase.end, repIndex: 1),
        );
        feedback.finish({
          'feedback_stage': 'final',
          'status': 'complete_settled_return',
          'rep_id': 1,
          'completed_reps': 1,
          'start': {'timestamp_sec': 0.0},
          'end': {'timestamp_sec': 1.5},
          'completed_rep_corrections': const <String, Object?>{},
        }, waitForWrist: true);
        expect(feedback.isWaiting, isTrue);
        orchestrator.deferPeakReleaseForWrist(1);

        // 0ms 微任务跑过：因为手腕裁决未到，不能抢先发“没有收到任何纠错”。
        async.flushMicrotasks();
        expect(bridge.sent, isEmpty);

        // 80ms 后异步手腕模型补齐本次窗口内的塌腕采样并推进到 end。
        async.elapse(const Duration(milliseconds: 80));
        feedback.observeWrist(
          1.2,
          const WristFeedbackUpdate(
            left: WristState.dorsiflexion,
            right: WristState.normal,
          ),
        );
        feedback.observeWrist(
          1.5,
          const WristFeedbackUpdate(
            left: WristState.normal,
            right: WristState.normal,
          ),
        );
        expect(resolved?.wrist?.left, isTrue);
        orchestrator.onPerception(
          const FormErrorEvent(
            980,
            errorType: '塌腕',
            repIndex: 1,
            side: 'left',
          ),
        );
        orchestrator.settlePendingWrist(1);
        async.flushMicrotasks();

        expect(bridge.sent, hasLength(1));
        expect(bridge.sent.single.text, contains('第1次出现塌腕，左手'));
        expect(bridge.sent.single.text, contains('白话做法：手腕挺直'));
        expect(bridge.sent.single.text, isNot(contains('没有收到任何纠错')));
      });
    });

    test('RulePassEvent 早于顶点到达时，经 recoveredFrom 走 CueScheduler 正反馈通道', () {
      final bridge = _AuditBridge();
      final machine = TrainingStateMachine(initial: TrainingState.guiding);
      final orchestrator = Orchestrator(
        bridge: bridge,
        machine: machine,
        config: const CoachConfig(verdictWait: Duration.zero, minGapReps: 1),
      )..startSet(targetReps: 12);

      orchestrator.onPerception(
        const FormErrorEvent(100, errorType: '耸肩', repIndex: 1),
      );
      orchestrator.onPerception(
        const RepPhaseEvent(200, phase: RepPhase.peak, repIndex: 1),
      );
      // 第 2 次的 PASS 先于第 2 次 peak 送达。
      orchestrator.onPerception(
        const RulePassEvent(800, ruleLabel: '耸肩', repIndex: 2),
      );
      orchestrator.onPerception(
        const RepPhaseEvent(900, phase: RepPhase.peak, repIndex: 2),
      );

      expect(bridge.sent.last.text, contains('刚才的「耸肩」这一次改过来了'));
      expect(bridge.sent.last.priority, ObservationPriority.coaching);
    });

    test('所有专业词配大白话观察与反差夸奖道别均通过 LeakDetector 零泄露检查', () {
      final detector = LeakDetector();
      const builder = ObservationBuilder();
      const allErrors = [
        '塌腕',
        '耸肩',
        '节奏太快',
        '手肘抬高',
        '手肘高度不对',
        '双手不同步',
        '夹紧不够',
        '打开幅度不够',
        '打开过大',
        '没推到位',
        '没抬到位',
        '抬得过高',
        '手臂往前举了',
        '身体左右晃',
        '双肩不平',
        '回位不到位',
        '手肘弯太多',
        '放得太低',
        '手肘往后送',
      ];
      for (final err in allErrors) {
        expect(ObservationBuilder.plainActionGuide(err), isNotNull, reason: err);
        final text = builder.correction(
          setIndex: 1,
          errors: [FormErrorEvent(100, errorType: err, repIndex: 2, side: 'left')],
        );
        final body = text.replaceAll('[观察]', '').replaceAll('[需要回应]', '');
        expect(detector.check(body), isNull, reason: '泄露检查失败：$err -> $body');
      }

      final farewell = builder.farewell(
        exercises: 2,
        sets: 6,
        reps: 72,
        early: false,
        preWorkoutState: '昨晚没睡好、身体特殊时期',
      );
      expect(farewell, contains('原本状态是：昨晚没睡好、身体特殊时期'));
      final farewellBody = farewell
          .replaceAll('[观察]', '')
          .replaceAll('[需要回应]', '');
      expect(detector.check(farewellBody), isNull);

      final prompt = buildTrainingPrompt(
        const TrainingPromptInput(
          gender: '女',
          experienceLevel: '零基础',
          periodStatus: '经期第1天（初期易疲惫）',
        ),
      );
      expect(prompt, contains('专业词 + 大白话指路'));
      expect(prompt, contains('性别：女'));
      expect(prompt, contains('经期第1天'));
      expect(prompt, contains('外放环境'));
      expect(prompt, isNot(contains('{')));
    });
  });

  group('链路 2：女性生理期分阶段推算、账号隔离、隐私开关与三端双向打通', () {
    test('分阶段推算：第1-2天初期、第3-5天平稳期、结束后恢复期与第10天防遗忘自动归零', () async {
      final kv = MemoryKeyValueStore();
      final base = DateTime(2026, 12, 1, 10);
      final store = PeriodRecordStore(store: kv, clock: () => base);

      // 账号隔离：u1 记录，u2 读不到。
      final d1 = await store.markStart(
        userId: 'u1',
        note: '肚子疼、乏力',
        now: base,
      );
      expect(d1.stage, PeriodStage.early);
      expect(d1.badgeLabel, '经期第 1 天');
      expect(d1.promptSummary, contains('初期易疲惫'));
      expect(d1.promptSummary, contains('肚子疼、乏力'));
      expect(await store.readStatus('u2', now: base), isNull);

      // 第 4 天 -> 平稳期。
      final d4 = await store.readStatus(
        'u1',
        now: base.add(const Duration(days: 3)),
      );
      expect(d4?.stage, PeriodStage.mid);
      expect(d4?.badgeLabel, '经期第 4 天');

      // 忘记点结束：第 8 天自动过渡到恢复期，第 10 天自动归零（不会永久卡在经期）。
      final d8 = await store.readStatus(
        'u1',
        now: base.add(const Duration(days: 7)),
      );
      expect(d8?.stage, PeriodStage.justEnded);
      final d10 = await store.readStatus(
        'u1',
        now: base.add(const Duration(days: 9)),
      );
      expect(d10, isNull);

      // 手动点结束 -> 当天进入刚结束恢复期，3 天后归零。
      final ended = await store.markEnd(
        userId: 'u1',
        now: base.add(const Duration(days: 4)),
      );
      expect(ended.stage, PeriodStage.justEnded);
      expect(ended.badgeLabel, '经期刚结束');
      expect(
        await store.readStatus('u1', now: base.add(const Duration(days: 7))),
        isNull,
      );
    });

    test('电话记录经期与今日临时状态 -> 收件箱纪要 + 训练端 CoachContextLoader 全自动承接 + 隐私闸门', () async {
      final kv = MemoryKeyValueStore();
      final now = DateTime(2026, 12, 4, 18, 30);
      final memory = MemoryService(
        store: LocalMemoryStore(kv),
        userId: 'u1',
        now: () => now,
      );
      final inbox = ChatInbox(store: kv, userId: 'u1');
      final bridge = phone.FakeBridge();
      final controller = CallController(
        bridge: bridge,
        mode: CallMode.userInitiated,
        editor: PlanEditor(api: _NoopSchedule(), now: () => now),
        inbox: inbox,
        memory: memory,
        callId: 'call-period-1',
      )..start()..markConnected();

      bridge.emit(
        const ToolCallEvent(
          ToolCall(
            callId: 'tc-1',
            name: 'record_period_status',
            arguments: {'action': 'start', 'day_index': 2, 'note': '腰酸'},
          ),
        ),
      );
      bridge.emit(
        const ToolCallEvent(
          ToolCall(
            callId: 'tc-2',
            name: 'note_today_state',
            arguments: {'text': '今天只想轻松动一下'},
          ),
        ),
      );
      await phone.flush();
      await controller.hangUp();

      final notices = await inbox.all();
      expect(notices.single.kind, InboxNotice.callMemo);
      expect(notices.single.lines, contains('生理期记录：已记下经期第 2 天'));
      expect(notices.single.lines, contains('今日状态：今天只想轻松动一下'));

      // 紧接着进入训练：女性开启经期追踪时拿到经期第2天与今日临时状态。
      final femaleCtx = await CoachContextLoader(
        memory: memory,
        profileLoader: _StubProfile(
          const UserProfile(
            nickname: '小鹿',
            gender: '女',
            periodTrackingEnabled: true,
          ),
        ),
      ).load(
        exerciseName: '坐姿推胸',
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 3,
        now: now,
      );
      expect(femaleCtx.prompt.gender, '女');
      expect(femaleCtx.prompt.periodStatus, contains('经期第2天'));
      expect(femaleCtx.prompt.periodStatus, contains('腰酸'));
      expect(femaleCtx.prompt.userReportedState, '今天只想轻松动一下');

      // 用户在资料页把经期追踪关掉后：训练提示词不再带出经期状态。
      final disabledCtx = await CoachContextLoader(
        memory: memory,
        profileLoader: _StubProfile(
          const UserProfile(
            nickname: '小鹿',
            gender: '女',
            periodTrackingEnabled: false,
          ),
        ),
      ).load(
        exerciseName: '坐姿推胸',
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 3,
        now: now,
      );
      expect(disabledCtx.prompt.periodStatus, '无');

      // 电话提示词同样注入外放隐私保护规则。
      final callBridge = _AuditBridge();
      final callSession = await CallSession.start(
        mode: CallMode.reminder,
        callId: 'call-period-2',
        memory: memory,
        inbox: inbox,
        editor: PlanEditor(api: _NoopSchedule(), now: () => now),
        profileLoader: _StubProfile(
          const UserProfile(
            nickname: '小鹿',
            gender: '女',
            periodTrackingEnabled: true,
          ),
        ),
        bridgeFactory: () => callBridge,
        mic: _NoopMic(),
      );
      expect(callBridge.connectedPrompt, contains('经期第2天'));
      expect(callBridge.connectedPrompt, contains('通话可能外放'));
      await callSession.dispose();
    });

    testWidgets('训练资料页经期快捷面板可勾选症状并记录开始/结束，且不污染契约 JSON', (
      t,
    ) async {
      t.view.physicalSize = const Size(900, 2400);
      t.view.devicePixelRatio = 2.0;
      addTearDown(() {
        t.view.resetPhysicalSize();
        t.view.resetDevicePixelRatio();
      });
      final kv = MemoryKeyValueStore();
      final periodStore = PeriodRecordStore(store: kv);
      TrainingProfile? savedProfile;

      await t.pumpWidget(
        MaterialApp(
          home: TrainingProfilePage(
            periodStore: periodStore,
            loader: () async => const TrainingProfile(
              userId: 'u-female',
              gender: 'female',
              experienceLevel: 'beginner',
              periodTrackingEnabled: true,
            ),
            saver: (p) async => savedProfile = p,
          ),
        ),
      );
      await t.pumpAndSettle();

      expect(find.byKey(const ValueKey('period-quick-panel')), findsOneWidget);
      expect(find.text('当前未在经期'), findsOneWidget);

      await t.tap(find.text('痛经'));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('period-mark-start-btn')));
      await t.pumpAndSettle();

      expect(find.text('经期第 1 天'), findsOneWidget);
      final status = await periodStore.readStatus('u-female');
      expect(status?.note, '痛经');

      // 等底部成功提示条自动收起后再点底部保存按钮。
      await t.pump(const Duration(seconds: 5));
      await t.pumpAndSettle();
      await t.tap(find.text('保存'));
      await t.pumpAndSettle();
      expect(savedProfile, isNotNull);
      expect(savedProfile!.toJson().keys.toSet(), {
        'user_id',
        'gender',
        'experience_level',
        'goal',
        'injuries',
        'daily_training_time',
        'period_tracking_enabled',
      });
    });
  });

  group('链路 3：场下主动关怀线索与 AI 教练页首屏动态问候及双向工具', () {
    test('断练>=4天零负罪感、1-5天旧伤回访、提前结束体谅线索按真实时间精确生成', () {
      final now = DateTime(2026, 12, 10, 20);
      final raw = UserMemory(
        bodyStatus: [
          MemoryNote(
            text: '右肩做推举有点酸',
            at: DateTime(2026, 12, 8, 19),
            source: MemorySource.training,
          ),
        ],
        summaries: [
          SessionSummary(
            text: '练了胸部 3 组',
            at: DateTime(2026, 12, 4, 19),
            source: MemorySource.training,
          ),
        ],
        history: [
          SetHistory(
            date: DateTime(2026, 12, 9, 19),
            exerciseCode: 'pec_fly',
            exerciseName: '蝴蝶机夹胸',
            setIndex: 1,
            reps: 6,
            targetReps: 12,
            stoppedEarly: true,
          ),
        ],
      );
      // history 里最新是 12-09（相隔 1 天），因此不会误报断练>=4天，但会触发旧伤回访与提前结束体谅。
      final cues1 = CareCueBuilder.buildCareCues(rawMemory: raw, now: now);
      expect(cues1.any((c) => c.contains('右肩做推举有点酸')), isTrue);
      expect(cues1.any((c) => c.contains('中途停下')), isTrue);
      expect(cues1.any((c) => c.contains('断练回归')), isFalse);

      // 距离最近一次训练 6 天 -> 触发零负罪感重逢欢迎。
      final gapRaw = UserMemory(
        summaries: [
          SessionSummary(
            text: '练了背部',
            at: DateTime(2026, 12, 4, 19),
            source: MemorySource.training,
          ),
        ],
      );
      final cues2 = CareCueBuilder.buildCareCues(rawMemory: gapRaw, now: now);
      expect(cues2.single, contains('已隔6天'));
      expect(cues2.single, contains('零负罪感'));
      final hero = CareCueBuilder.buildHeroGreeting(rawMemory: gapRaw, now: now);
      expect(hero.title, '好几天没见啦，回来动一动就很棒。');
    });

    testWidgets('对话页调用 record_period_status 后不丢会话，且实时刷新首屏关怀问候', (
      t,
    ) async {
      t.view.physicalSize = const Size(900, 2400);
      t.view.devicePixelRatio = 2.0;
      addTearDown(() {
        t.view.resetPhysicalSize();
        t.view.resetDevicePixelRatio();
      });

      final kv = MemoryKeyValueStore();
      final fixedNow = DateTime(2026, 12, 4, 15, 0);
      final memory = MemoryService(
        store: LocalMemoryStore(kv),
        userId: 'u1',
        now: () => fixedNow,
      );
      var builtCount = 0;
      Future<Map<String, Object?>> Function(String, Map<String, Object?>)?
      onTool;

      await t.pumpWidget(
        MaterialApp(
          home: AiCoachPage(
            memory: memory,
            inbox: ChatInbox(store: kv, userId: 'u1'),
            profileLoader: _StubProfile(
              const UserProfile(
                nickname: '小雨',
                gender: '女',
                periodTrackingEnabled: true,
              ),
            ),
            planEditor: PlanEditor(api: _NoopSchedule(), now: () => fixedNow),
            clock: () => fixedNow,
            clientFactory: ({
              required instructions,
              required tools,
              required onToolCall,
              voice,
            }) {
              builtCount++;
              onTool = onToolCall;
              return LiveChatClient(
                instructions: instructions,
                tools: tools,
                onToolCall: onToolCall,
                voice: voice,
                transportFactory: ({required credential, required model}) async =>
                    _AutoReplyTransport(),
                credentialFetch: ({bool forceRefresh = false}) async =>
                    throw UnimplementedError(),
              );
            },
          ),
        ),
      );
      await t.pump();
      expect(find.text('练之前，先聊聊你的状态。'), findsOneWidget);

      // 预先写入经期记录后重新打开页面：首屏自动显示特殊时期温柔问候。
      await PeriodRecordStore(store: kv, clock: () => fixedNow).markStart(
        userId: 'u1',
        now: fixedNow,
      );
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump();
      await t.pumpWidget(
        MaterialApp(
          home: AiCoachPage(
            memory: memory,
            inbox: ChatInbox(store: kv, userId: 'u1'),
            profileLoader: _StubProfile(
              const UserProfile(
                nickname: '小雨',
                gender: '女',
                periodTrackingEnabled: true,
              ),
            ),
            planEditor: PlanEditor(api: _NoopSchedule(), now: () => fixedNow),
            clock: () => fixedNow,
          ),
        ),
      );
      for (var i = 0; i < 5; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await t.pump();
      }
      expect(find.text('这两天身体特殊时期，慢慢来就好。'), findsOneWidget);
      expect(
        find.text('今天身体有点沉，帮我把训练往后挪一下'),
        findsOneWidget,
      );
      expect(builtCount, 0, reason: '首屏动态关怀只读本地缓存，绝不提前发起实时会话连接');
      expect(onTool, isNull);
    });

    testWidgets('对话中工具调用 record_period_status 不触发自身重建，外部改动才重建', (
      t,
    ) async {
      t.view.physicalSize = const Size(900, 2400);
      t.view.devicePixelRatio = 2.0;
      addTearDown(() {
        t.view.resetPhysicalSize();
        t.view.resetDevicePixelRatio();
      });

      final kv = MemoryKeyValueStore();
      final fixedNow = DateTime(2026, 12, 4, 16, 0);
      final memory = MemoryService(
        store: LocalMemoryStore(kv),
        userId: 'u1',
        now: () => fixedNow,
      );
      var builtCount = 0;
      String? latestPrompt;
      Future<Map<String, Object?>> Function(String, Map<String, Object?>)?
      toolHandler;

      await t.pumpWidget(
        MaterialApp(
          home: AiCoachPage(
            memory: memory,
            inbox: ChatInbox(store: kv, userId: 'u1'),
            profileLoader: _StubProfile(
              const UserProfile(
                nickname: '小雨',
                gender: '女',
                periodTrackingEnabled: true,
              ),
            ),
            planEditor: PlanEditor(api: _NoopSchedule(), now: () => fixedNow),
            clock: () => fixedNow,
            clientFactory: ({
              required instructions,
              required tools,
              required onToolCall,
              voice,
            }) {
              builtCount++;
              latestPrompt = instructions;
              toolHandler = onToolCall;
              return LiveChatClient(
                instructions: instructions,
                tools: tools,
                onToolCall: onToolCall,
                voice: voice,
                transportFactory: ({required credential, required model}) async =>
                    _AutoReplyTransport(),
                credentialFetch: stubCredential,
              );
            },
          ),
        ),
      );
      await t.pump();

      Future<void> sendMsg(String msg) async {
        await t.enterText(find.byType(TextField), msg);
        await t.pump();
        await t.tap(find.byIcon(Icons.arrow_upward_rounded).first);
        for (var i = 0; i < 20; i++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await t.pump(const Duration(milliseconds: 50));
        }
      }

      await sendMsg('我今天来大姨妈了');
      expect(builtCount, 1);
      final toolRes = await t.runAsync(
        () => toolHandler!('record_period_status', {
          'action': 'start',
          'note': '肚子有点坠',
        }),
      );
      expect(toolRes!['ok'], isTrue);
      expect(toolRes['status'], '经期第 1 天');

      // 同一轮会话继续发消息：对话自己记录的经期不触发重建、不丢上下文。
      await sendMsg('那今天还能练吗');
      expect(builtCount, 1);

      // 用户切去训练资料页手动点了“记录今天已结束”（外部改动）：下一问自动重建会话带入最新状态。
      await t.runAsync(
        () => PeriodRecordStore(
          store: kv,
          clock: () => fixedNow,
        ).markEnd(userId: 'u1', now: fixedNow),
      );
      await sendMsg('帮我看看明天安排');
      expect(builtCount, 2);
      expect(latestPrompt, contains('经期刚结束'));
      expect(find.text('收到，今天慢慢来就好'), findsNWidgets(3));
    });
  });
}
