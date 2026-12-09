import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_lina/api/business/schedule_api.dart';
import 'package:flutter_lina/call/call_controller.dart';
import 'package:flutter_lina/call/call_models.dart';
import 'package:flutter_lina/call/chat_inbox.dart';
import 'package:flutter_lina/call/plan_editor.dart';
import 'package:flutter_lina/coach/today_call_state_store.dart';
import 'package:flutter_lina/memory/memory_models.dart';
import 'package:flutter_lina/memory/memory_service.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/models/user_plan_schedule.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_lina/voice/live/live_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

class Obs {
  Obs(this.text, this.respond);
  final String text;
  final bool respond;
}

class FakeBridge implements LiveBridge {
  final controller = StreamController<BridgeEvent>.broadcast(sync: true);
  final observations = <Obs>[];
  final results = <String, Map<String, Object?>>{};
  final replies = <String, bool>{};
  bool closed = false;

  @override
  Stream<BridgeEvent> get events => controller.stream;
  @override
  Future<void> connect({
    required String systemPrompt,
    required List<ToolDef> tools,
  }) async {}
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
  }) => observations.add(Obs(t, respond));
  @override
  void cancelCurrentResponse() {}
  @override
  void setListenMode(ListenMode m) {}
  @override
  void sendToolResult(
    String id,
    Map<String, Object?> r, {
    bool respond = true,
  }) {
    results[id] = r;
    replies[id] = respond;
  }

  @override
  void pushMicAudio(Uint8List p) {}
  @override
  Future<void> close() async => closed = true;

  void emit(BridgeEvent e) => controller.add(e);
}

class FakeSchedule extends ScheduleApi {
  FakeSchedule(this.rows) : super(LiNaApiClient(baseUrl: 'http://localhost'));
  List<UserPlanSchedule> rows;
  final updated = <UserPlanSchedule>[];
  bool fail = false;

  @override
  Future<List<UserPlanSchedule>> listMine({
    DateTime? beginDate,
    DateTime? endDate,
    String? status,
  }) async => rows;

  @override
  Future<void> updateSchedule(UserPlanSchedule s) async {
    if (fail) throw StateError('x');
    updated.add(s);
  }
}

UserPlanSchedule todayAt(int h, {int id = 1}) {
  final n = DateTime.now();
  return UserPlanSchedule(
    id: id,
    planTemplateId: 7,
    scheduledDate: DateTime(n.year, n.month, n.day, h),
    planName: '胸部训练',
  );
}

String fmt(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} '
    '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

Future<void> flush() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late FakeBridge bridge;
  late FakeSchedule api;
  late MemoryKeyValueStore kv;
  late MemoryService memory;
  late ChatInbox inbox;
  var training = false;
  var missed = 0;
  var safety = <String>[];

  CallController make(CallMode mode, {CallLimits? limits}) => CallController(
    bridge: bridge,
    mode: mode,
    editor: PlanEditor(api: api),
    inbox: inbox,
    memory: memory,
    callId: 'c1',
    limits: limits ?? const CallLimits(),
    trainingInProgress: () => training,
    onMissed: () => missed++,
    onSafety: safety.add,
  )..start();

  setUp(() {
    bridge = FakeBridge();
    api = FakeSchedule([todayAt(23)]);
    kv = MemoryKeyValueStore();
    memory = MemoryService(store: LocalMemoryStore(kv), userId: 'u1');
    inbox = ChatInbox(store: kv, userId: 'u1');
    training = false;
    missed = 0;
    safety = [];
  });

  ToolCall tool(String name, [Map<String, Object?> args = const {}]) =>
      ToolCall(callId: 'c-$name', name: name, arguments: args);

  group('silence', () {
    test('a user-initiated call ends after 3 minutes of silence', () {
      fakeAsync((a) {
        final c = make(CallMode.userInitiated)..markConnected();
        a.elapse(const Duration(minutes: 2, seconds: 59));
        expect(c.phase, CallPhase.active);
        a.elapse(const Duration(seconds: 2));
        expect(c.phase, CallPhase.ending, reason: '先让 Lina 说结束语');
        expect(c.endReason, CallEndReason.silenceTimeout);
        expect(bridge.observations.last.text, contains('一直没有说话'));
        expect(bridge.observations.last.respond, isTrue);
      });
    });

    test('the wrap-up note lets her hang up without saying goodbye twice', () {
      fakeAsync((a) {
        final c = make(CallMode.userInitiated)..markConnected();
        a.elapse(const Duration(minutes: 3, seconds: 1));
        final text = bridge.observations.last.text;
        // 真机：她已经道过别，静默计时到了又让她道了一次别，也没调 end_call。
        expect(text, contains('end_call'));
        expect(text, contains('已经是道别'));
        expect(c.endReason, CallEndReason.silenceTimeout);
      });
    });

    test('the user speaking restarts the 3 minutes', () {
      fakeAsync((a) {
        final c = make(CallMode.userInitiated)..markConnected();
        a.elapse(const Duration(minutes: 2));
        bridge.emit(const UserSpeechStart());
        a.elapse(const Duration(minutes: 2));
        expect(c.phase, CallPhase.active, reason: '开口后重新计时');
        a.elapse(const Duration(minutes: 1, seconds: 1));
        expect(c.phase, CallPhase.ending);
      });
    });

    test('time while the coach is talking does not count against the user', () {
      fakeAsync((a) {
        final c = make(CallMode.userInitiated)..markConnected();
        a.elapse(const Duration(minutes: 2));
        bridge.emit(const CoachAudioStart('r'));
        a.elapse(const Duration(minutes: 5)); // 教练讲很久
        expect(c.phase, CallPhase.active);
        bridge.emit(const CoachAudioEnd('r'));
        a.elapse(const Duration(minutes: 2, seconds: 59));
        expect(c.phase, CallPhase.active, reason: '教练说完才开始等用户');
        a.elapse(const Duration(seconds: 2));
        expect(c.phase, CallPhase.ending);
      });
    });

    test('a reminder call ends after 8 seconds of silence', () {
      fakeAsync((a) {
        final c = make(CallMode.reminder)..markConnected();
        a.elapse(const Duration(seconds: 7));
        expect(c.phase, CallPhase.active);
        a.elapse(const Duration(seconds: 2));
        expect(c.phase, CallPhase.ending);
      });
    });

    test('a reminder never answered counts as missed', () {
      fakeAsync((a) {
        make(CallMode.reminder).markConnected();
        a.elapse(const Duration(seconds: 9));
        expect(missed, 1);
      });
    });

    test('a reminder that he spoke in is not missed even if it goes quiet', () {
      fakeAsync((a) {
        make(CallMode.reminder).markConnected();
        bridge.emit(const UserSpeechStart());
        a.elapse(const Duration(seconds: 9));
        expect(missed, 0);
      });
    });

    test('a user-initiated call is never reported as missed', () {
      fakeAsync((a) {
        make(CallMode.userInitiated).markConnected();
        a.elapse(const Duration(minutes: 4));
        expect(missed, 0);
      });
    });
  });

  group('time limit', () {
    test('a reminder call stops at 2 minutes even while he keeps talking', () {
      fakeAsync((a) {
        final c = make(CallMode.reminder)..markConnected();
        // 他一直在说话，每 7 秒一次，累计到 119 秒还不应该结束。
        for (var i = 0; i < 17; i++) {
          a.elapse(const Duration(seconds: 7));
          bridge.emit(const UserSpeechStart());
        }
        expect(c.phase, CallPhase.active);
        a.elapse(const Duration(seconds: 2)); // 过了 120 秒
        expect(c.endReason, CallEndReason.durationLimit);
        expect(c.phase, CallPhase.ending, reason: '先让 Lina 说结束语');
      });
    });

    test('a user-initiated call has no overall limit', () {
      fakeAsync((a) {
        final c = make(CallMode.userInitiated)..markConnected();
        for (var i = 0; i < 30; i++) {
          a.elapse(const Duration(minutes: 1));
          bridge.emit(const UserSpeechStart());
        }
        expect(c.phase, CallPhase.active);
      });
    });
  });

  group('ending', () {
    test('after the goodbye line the call hangs up, after a short pause', () {
      fakeAsync((a) {
        final c = make(CallMode.userInitiated)..markConnected();
        a.elapse(const Duration(minutes: 3, seconds: 1));
        expect(c.phase, CallPhase.ending);
        bridge.emit(const CoachAudioStart('bye'));
        bridge.emit(const CoachAudioEnd('bye'));
        a.flushMicrotasks();
        expect(c.phase, CallPhase.ending, reason: '说完停一下再挂');
        a.elapse(const Duration(milliseconds: 2100));
        a.flushMicrotasks();
        expect(c.phase, CallPhase.ended);
        expect(bridge.closed, isTrue);
      });
    });
    test('if Lina never says goodbye it still hangs up', () {
      fakeAsync((a) {
        final c = make(CallMode.userInitiated)..markConnected();
        a.elapse(const Duration(minutes: 3, seconds: 1));
        a.elapse(const Duration(seconds: 7));
        a.flushMicrotasks();
        expect(c.phase, CallPhase.ended);
      });
    });

    test('hanging up by hand ends at once without a goodbye', () async {
      final c = make(CallMode.userInitiated)..markConnected();
      await c.hangUp();
      expect(c.phase, CallPhase.ended);
      expect(c.endReason, CallEndReason.userHangup);
      expect(bridge.observations, isEmpty);
    });

    test('end_call after she has said goodbye hangs up after a pause', () {
      fakeAsync((a) {
        final c = make(CallMode.userInitiated)..markConnected();
        bridge.emit(ToolCallEvent(tool('end_call')));
        a.flushMicrotasks();
        expect(c.phase, CallPhase.active, reason: '不秒挂');
        a.elapse(const Duration(milliseconds: 2100));
        a.flushMicrotasks();
        expect(c.phase, CallPhase.ended);
        expect(c.endReason, CallEndReason.coachEnded);
        expect(
          bridge.replies['c-end_call'],
          isFalse,
          reason: '结束语已经说过，回传结果不能再让她开口',
        );
      });
    });
    test('end_call while she is still speaking waits for her to finish', () {
      fakeAsync((a) {
        final c = make(CallMode.userInitiated)..markConnected();
        bridge.emit(const CoachAudioStart('r'));
        bridge.emit(ToolCallEvent(tool('end_call')));
        a.elapse(const Duration(seconds: 3));
        expect(c.phase, CallPhase.active, reason: '她还在说');
        bridge.emit(const CoachAudioEnd('r'));
        a.elapse(const Duration(milliseconds: 2100));
        a.flushMicrotasks();
        expect(c.phase, CallPhase.ended);
      });
    });
    test('a dropped connection ends the call', () async {
      final c = make(CallMode.userInitiated)..markConnected();
      bridge.emit(const Disconnected('x'));
      await flush();
      expect(c.phase, CallPhase.ended);
      expect(c.endReason, CallEndReason.disconnected);
    });

    test('a failed connection ends it without trying to say goodbye', () async {
      final c = make(CallMode.userInitiated);
      c.markConnectFailed();
      await flush();
      expect(c.endReason, CallEndReason.connectFailed);
      expect(bridge.observations, isEmpty);
    });

    test('ending twice does nothing the second time', () async {
      final c = make(CallMode.userInitiated)..markConnected();
      await c.hangUp();
      await c.hangUp();
      expect(await inbox.all(), isEmpty);
    });
  });

  group('changing the plan', () {
    Future<void> postpone(String when) async {
      bridge.emit(ToolCallEvent(tool('postpone_training', {'new_time': when})));
      await flush();
    }

    test(
      'changing the time from now on is held until hang up, then written',
      () async {
        final c = make(CallMode.userInitiated)..markConnected();
        bridge.emit(
          ToolCallEvent(tool('change_preferred_time', {'time': '23:45'})),
        );
        await flush();
        expect(bridge.results['c-change_preferred_time']!['ok'], true);
        expect(
          bridge.results['c-change_preferred_time']!['note'],
          contains('挂断后'),
        );
        expect(api.updated, isEmpty, reason: '通话中不写');
        await c.hangUp();
        expect(api.updated.single.scheduledDate.hour, 23);
        expect(api.updated.single.scheduledDate.minute, 45);
        final note = (await inbox.all()).single;
        expect(note.lines.single, contains('以后每天的训练改到 23:45'));
        expect(
          note.lines.single,
          contains('偏好时间暂时改不了'),
          reason: '后端接口没上线时如实告诉他',
        );
      },
    );

    test('a bad long-term time is refused and nothing is held', () async {
      final c = make(CallMode.userInitiated)..markConnected();
      bridge.emit(
        ToolCallEvent(tool('change_preferred_time', {'time': '晚上八点'})),
      );
      await flush();
      expect(bridge.results['c-change_preferred_time']!['ok'], false);
      expect(c.pending, isEmpty);
    });

    test('changing it twice in a call keeps only the last one', () async {
      final c = make(CallMode.userInitiated)..markConnected();
      bridge.emit(
        ToolCallEvent(tool('change_preferred_time', {'time': '23:10'})),
      );
      await flush();
      bridge.emit(
        ToolCallEvent(tool('change_preferred_time', {'time': '23:40'})),
      );
      await flush();
      expect(c.pending, hasLength(1));
      expect(c.pending.single.summary, contains('23:40'));
    });

    test('an agreed change is held until hang up, then written', () async {
      final c = make(CallMode.userInitiated)..markConnected();
      final to = DateTime.now().add(const Duration(minutes: 5));
      final later = DateTime(to.year, to.month, to.day, 23, 30);
      await postpone(fmt(later));
      expect(bridge.results['c-postpone_training']!['ok'], true);
      expect(bridge.results['c-postpone_training']!['note'], contains('挂断后'));
      expect(api.updated, isEmpty, reason: '通话中不写');
      expect(c.pending, hasLength(1));

      await c.hangUp();
      expect(api.updated, hasLength(1));
      expect(api.updated.single.scheduledDate, later);
    });

    test('hanging up leaves a message listing the change', () async {
      final c = make(CallMode.userInitiated)..markConnected();
      final n = DateTime.now();
      await postpone(fmt(DateTime(n.year, n.month, n.day, 23, 30)));
      await c.hangUp();
      final notice = (await inbox.all()).single;
      expect(notice.kind, InboxNotice.planChanged);
      expect(notice.lines.single, contains('23:00 → 23:30'));
    });

    test('phase 变成 ended 时，改动和通知已经写完', () async {
      final c = make(CallMode.userInitiated)..markConnected();
      final n = DateTime.now();
      await postpone(fmt(DateTime(n.year, n.month, n.day, 23, 30)));
      final hang = c.hangUp();
      await flush();
      // 收尾（写计划、落通知）完成之前不能是 ended。
      await hang;
      expect(c.phase, CallPhase.ended);
      expect(c.applied, hasLength(1));
      expect(await inbox.all(), hasLength(1));
    });

    test('一条改动抛异常，不影响后面的改动和通知', () async {
      final c = make(CallMode.userInitiated)..markConnected();
      final n = DateTime.now();
      await postpone(fmt(DateTime(n.year, n.month, n.day, 23, 30)));
      api.fail = true;
      await c.hangUp();
      expect(c.phase, CallPhase.ended);
      expect(c.applied.single.ok, isFalse);
      expect((await inbox.all()).single.text, contains('没改成'));
    });

    test('a call with no change leaves no message at all', () async {
      final c = make(CallMode.userInitiated)..markConnected();
      bridge.emit(ToolCallEvent(tool('get_plan')));
      await flush();
      await c.hangUp();
      expect(await inbox.all(), isEmpty);
    });

    test('a failed write is reported in the message, not hidden', () async {
      final c = make(CallMode.userInitiated)..markConnected();
      final n = DateTime.now();
      await postpone(fmt(DateTime(n.year, n.month, n.day, 23, 30)));
      api.fail = true;
      await c.hangUp();
      final notice = (await inbox.all()).single;
      expect(notice.text, contains('没改成'));
    });

    test('changing the same day twice keeps only the last', () async {
      final c = make(CallMode.userInitiated)..markConnected();
      final n = DateTime.now();
      await postpone(fmt(DateTime(n.year, n.month, n.day, 23, 20)));
      await postpone(fmt(DateTime(n.year, n.month, n.day, 23, 40)));
      expect(c.pending, hasLength(1));
      await c.hangUp();
      expect(api.updated.single.scheduledDate.minute, 40);
    });

    test('a time in the past is refused and nothing is held', () async {
      final c = make(CallMode.userInitiated)..markConnected();
      await postpone('2020-01-01 10:00');
      expect(bridge.results['c-postpone_training']!['ok'], false);
      expect(c.pending, isEmpty);
    });

    test('a bad time format is refused', () async {
      final c = make(CallMode.userInitiated)..markConnected();
      for (final bad in [
        '明天晚上八点',
        '2026-13-40 25:61',
        '2026-02-31 10:00',
        '',
      ]) {
        await postpone(bad);
        expect(
          bridge.results['c-postpone_training']!['ok'],
          false,
          reason: bad,
        );
      }
      expect(c.pending, isEmpty);
    });

    test('while a workout is running, today cannot be changed', () async {
      training = true;
      final c = make(CallMode.userInitiated)..markConnected();
      final n = DateTime.now();
      await postpone(fmt(DateTime(n.year, n.month, n.day, 23, 30)));
      final r = bridge.results['c-postpone_training']!;
      expect(r['ok'], false);
      expect(r['reason'], contains('训练页'));
      expect(c.pending, isEmpty);
    });

    test(
      'while a workout is running, the long-term time cannot be changed',
      () async {
        training = true;
        final c = make(CallMode.userInitiated)..markConnected();
        bridge.emit(
          ToolCallEvent(tool('change_preferred_time', {'time': '23:40'})),
        );
        await flush();
        expect(bridge.results['c-change_preferred_time']!['ok'], false);
        expect(c.pending, isEmpty);
      },
    );

    test(
      'while a workout is running, another day can still be changed',
      () async {
        training = true;
        final tomorrow = DateTime.now().add(const Duration(days: 1));
        api.rows = [
          UserPlanSchedule(
            id: 2,
            planTemplateId: 7,
            scheduledDate: DateTime(
              tomorrow.year,
              tomorrow.month,
              tomorrow.day,
              18,
            ),
          ),
        ];
        final c = make(CallMode.userInitiated)..markConnected();
        bridge.emit(
          ToolCallEvent(
            tool('postpone_training', {
              'new_time': fmt(
                DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 20),
              ),
              'date':
                  '${tomorrow.year}-${tomorrow.month.toString().padLeft(2, '0')}-${tomorrow.day.toString().padLeft(2, '0')}',
            }),
          ),
        );
        await flush();
        expect(bridge.results['c-postpone_training']!['ok'], true);
        expect(c.pending, hasLength(1));
      },
    );

    test(
      'closing the page without hanging up still saves the agreed change',
      () async {
        final c = make(CallMode.userInitiated)..markConnected();
        final n = DateTime.now();
        await postpone(fmt(DateTime(n.year, n.month, n.day, 23, 30)));
        await c.dispose();
        expect(api.updated, hasLength(1));
      },
    );

    test(
      'disposing while the hang-up is still saving waits for it and keeps the change',
      () async {
        final c = make(CallMode.userInitiated)..markConnected();
        final n = DateTime.now();
        await postpone(fmt(DateTime(n.year, n.month, n.day, 23, 30)));
        final hang = c.hangUp();
        // 挂断已经在写计划时页面被销毁：dispose 要等写完，改动不能丢。
        await c.dispose();
        await hang;
        expect(api.updated, hasLength(1));
        expect(c.phase, CallPhase.ended);
        expect(c.applied.single.ok, isTrue);
      },
    );

    test('get_plan reports what is planned without internal ids', () async {
      make(CallMode.userInitiated).markConnected();
      bridge.emit(ToolCallEvent(tool('get_plan')));
      await flush();
      final plans = bridge.results['c-get_plan']!['plans'] as List;
      expect(plans.single['name'], '胸部训练');
      expect(plans.single['time'], '23:00');
      expect(plans.single.containsKey('id'), isFalse);
      expect(plans.single.containsKey('planTemplateId'), isFalse);
    });
  });

  group('memory in a call', () {
    test(
      'what she is asked to remember goes to the shared memory, quietly',
      () async {
        make(CallMode.userInitiated).markConnected();
        bridge.emit(
          ToolCallEvent(tool('save_body_status', {'text': '最近膝盖不舒服'})),
        );
        await flush();
        expect(
          (await memory.snapshot()).bodyStatus.single,
          startsWith('最近膝盖不舒服'),
        );
        expect(bridge.replies['c-save_body_status'], isFalse);
        final src = (await memory.entries()).single.source;
        expect(src, MemorySource.call);
      },
    );

    test(
      'recall_exercise_history reads the profile and writes nothing',
      () async {
        final d = DateTime.now().subtract(const Duration(days: 2));
        await memory.recordSet(
          SetHistory(
            date: d,
            exerciseCode: 'squat',
            exerciseName: '深蹲',
            setIndex: 1,
            reps: 10,
            targetReps: 10,
            errors: const {},
          ),
        );
        make(CallMode.userInitiated).markConnected();
        bridge.emit(
          ToolCallEvent(tool('recall_exercise_history', {'exercise': '深蹲'})),
        );
        await flush();
        expect(bridge.results['c-recall_exercise_history']!['ok'], true);
        expect(
          '${bridge.results['c-recall_exercise_history']!['history']}',
          contains('深蹲'),
        );
        expect(bridge.replies['c-recall_exercise_history'], isTrue);

        bridge.emit(
          ToolCallEvent(tool('recall_exercise_history', {'exercise': '硬拉'})),
        );
        await flush();
        expect(
          bridge.results['c-recall_exercise_history']!['note'],
          contains('没有这个动作的训练记录'),
        );
        expect(await memory.entries(), isEmpty);
      },
    );

    test('recall with memory off reports no record', () async {
      await memory.setEnabled(false);
      make(CallMode.userInitiated).markConnected();
      bridge.emit(
        ToolCallEvent(tool('recall_exercise_history', {'exercise': '深蹲'})),
      );
      await flush();
      expect(bridge.results['c-recall_exercise_history']!['history'], isNull);
      expect(
        bridge.results['c-recall_exercise_history']!['note'],
        contains('没有这个动作'),
      );
    });

    test('with memory off it is refused and nothing is stored', () async {
      await memory.setEnabled(false);
      make(CallMode.userInitiated).markConnected();
      bridge.emit(ToolCallEvent(tool('save_preference', {'text': '少说点'})));
      await flush();
      expect(bridge.results['c-save_preference']!['ok'], false);
      await memory.setEnabled(true);
      expect(await memory.entries(), isEmpty);
    });

    test(
      'saying it hurts is reported, but the words are not stored as they are',
      () async {
        make(CallMode.userInitiated).markConnected();
        bridge.emit(const UserTranscript('我膝盖有点疼'));
        await flush();
        expect(safety, ['我膝盖有点疼']);
        expect(
          (await memory.snapshot()).bodyStatus,
          isEmpty,
          reason: '关键词命中只提示，记什么由模型决定',
        );
      },
    );

    test('what is remembered is what the model chose to save', () async {
      make(CallMode.userInitiated).markConnected();
      bridge.emit(const UserTranscript('我膝盖有点疼，今天还练吗'));
      bridge.emit(ToolCallEvent(tool('save_body_status', {'text': '右膝下楼梯会疼'})));
      await flush();
      final status = (await memory.snapshot()).bodyStatus;
      expect(status, hasLength(1));
      expect(status.single, startsWith('右膝下楼梯会疼'));
    });

    test(
      'a sentence that only mentions pain in passing is not stored',
      () async {
        make(CallMode.userInitiated).markConnected();
        bridge.emit(const UserTranscript('没有，疼的时候我会告诉你'));
        await flush();
        // 关键词仍然命中、屏幕上会提示；但这句话不会被直接记成身体状况。
        expect(safety, ['没有，疼的时候我会告诉你']);
        expect((await memory.snapshot()).bodyStatus, isEmpty);
      },
    );

    test('"it does not hurt" is not noted', () async {
      make(CallMode.userInitiated).markConnected();
      bridge.emit(const UserTranscript('一点都不疼'));
      await flush();
      expect(safety, isEmpty);
      expect(await memory.entries(), isEmpty);
    });
  });

  test('an unknown tool is refused', () async {
    make(CallMode.userInitiated).markConnected();
    bridge.emit(ToolCallEvent(tool('replace_exercise')));
    await flush();
    expect(bridge.results['c-replace_exercise']!['ok'], false);
  });

  test(
    'transient disconnect reconnects while keeping pending plan and call memos',
    () async {
      var reconnected = 0;
      final c = CallController(
        bridge: bridge,
        mode: CallMode.userInitiated,
        editor: PlanEditor(api: api),
        inbox: inbox,
        memory: memory,
        callId: 'c-rec',
        todayState: TodayCallStateStore(store: kv),
        reconnectBackoff: const [Duration.zero],
        delay: (_) => Future<void>.value(),
        reconnect: () async {
          reconnected++;
        },
      )..start()..markConnected();

      final n = DateTime.now();
      bridge.emit(
        ToolCallEvent(
          tool('postpone_training', {
            'new_time': fmt(DateTime(n.year, n.month, n.day, 23, 30)),
          }),
        ),
      );
      bridge.emit(
        ToolCallEvent(tool('note_today_state', {'text': '昨晚没睡好今天少报数'})),
      );
      await flush();

      bridge.emit(const Disconnected('glitch'));
      await flush();
      expect(reconnected, 1);
      expect(c.phase, CallPhase.active, reason: '闪断重连成功不挂断');

      await c.hangUp();
      final notices = await inbox.all();
      expect(notices.map((e) => e.kind), [
        InboxNotice.planChanged,
        InboxNotice.callMemo,
      ]);
      expect(notices.last.lines, ['今日状态：昨晚没睡好今天少报数']);
    },
  );

  group('real-device duplex farewell guard', () {
    test('模型只口头说“拜拜”忘调 end_call 时，播完停顿自动挂断；用户中途插话可取消', () {
      fakeAsync((a) {
        final c = make(CallMode.userInitiated)..markConnected();
        bridge.emit(const CoachAudioStart('r1'));
        bridge.emit(const CoachTranscript('r1', '拜拜。'));
        bridge.emit(const CoachAudioEnd('r1'));
        a.elapse(const Duration(milliseconds: 800));
        expect(c.phase, CallPhase.active);
        // 用户突然插话“哎等等”，取消挂断
        bridge.emit(const UserSpeechStart());
        a.elapse(const Duration(seconds: 3));
        expect(c.phase, CallPhase.active);

        // 随后双方正式道别“拜拜”且模型沉默，2 秒后自动挂断
        bridge.emit(const CoachAudioStart('r2'));
        bridge.emit(const CoachTranscript('r2', '嗯，那先这样，回头再聊。'));
        bridge.emit(const CoachAudioEnd('r2'));
        bridge.emit(const UserTranscript('拜拜。'));
        a.elapse(const Duration(milliseconds: 2100));
        a.flushMicrotasks();
        expect(c.phase, CallPhase.ended);
        expect(c.endReason, CallEndReason.coachEnded);
      });
    });

    test('用户先说“拜拜”而双工模型保持安静时，1.6s 后主动触发收尾挂断', () {
      fakeAsync((a) {
        final c = make(CallMode.userInitiated)..markConnected();
        bridge.emit(const UserTranscript('没别的事了，拜拜！'));
        a.elapse(const Duration(milliseconds: 1700));
        expect(c.phase, CallPhase.ending);
        bridge.emit(const CoachAudioStart('r3'));
        bridge.emit(const CoachAudioEnd('r3'));
        a.elapse(const Duration(milliseconds: 2100));
        a.flushMicrotasks();
        expect(c.phase, CallPhase.ended);
      });
    });
  });
}
