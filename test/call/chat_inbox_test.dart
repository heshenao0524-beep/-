import 'package:flutter_lina/call/call_models.dart';
import 'package:flutter_lina/call/chat_inbox.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_test/flutter_test.dart';

PendingChange change(String s) =>
    PendingChange(kind: 'postpone', summary: s, scheduleId: 1);

AppliedChange ok(String s) => AppliedChange(change: change(s), ok: true);
AppliedChange bad(String s, [String? why]) =>
    AppliedChange(change: change(s), ok: false, reason: why);

void main() {
  late MemoryKeyValueStore kv;
  final now = DateTime(2026, 11, 26, 19, 5);

  ChatInbox inbox({String user = 'u1'}) =>
      ChatInbox(store: kv, userId: user, now: () => now);

  setUp(() => kv = MemoryKeyValueStore());

  group('after a call', () {
    test('an ordinary call with no changes leaves no message', () async {
      final r = await inbox().recordCallChanges(const [], callId: 'c1');
      expect(r, isNull);
      expect(await inbox().all(), isEmpty);
    });

    test('a change that went through leaves one message listing it', () async {
      final r = await inbox().recordCallChanges([
        ok('今天的训练：19:00 → 20:30'),
      ], callId: 'c1');
      expect(r!.kind, InboxNotice.planChanged);
      expect(r.text, '刚才电话里说好的，我已经帮你改好了');
      expect(r.lines, ['今天的训练：19:00 → 20:30']);
      expect(await inbox().all(), hasLength(1));
    });

    test('several changes go into one message', () async {
      final r = await inbox().recordCallChanges([
        ok('甲'),
        ok('乙'),
      ], callId: 'c1');
      expect(r!.lines, ['甲', '乙']);
      expect(await inbox().all(), hasLength(1));
    });

    test('a failed change is reported honestly and not as done', () async {
      final r = await inbox().recordCallChanges([
        bad('今天的训练：19:00 → 20:30', '这次没存上，你到计划页自己改一下'),
      ], callId: 'c1');
      expect(r!.text, contains('没改成'));
      expect(r.text, isNot(contains('改好了')));
      expect(r.lines.single, startsWith('没改成：'));
    });

    test('a mix says some did not work', () async {
      final r = await inbox().recordCallChanges([
        ok('甲'),
        bad('乙'),
      ], callId: 'c1');
      expect(r!.text, contains('一部分没改成'));
      expect(r.lines, hasLength(2));
    });

    test('the same call cannot write twice', () async {
      await inbox().recordCallChanges([ok('甲')], callId: 'c1');
      await inbox().recordCallChanges([ok('甲')], callId: 'c1');
      expect(await inbox().all(), hasLength(1));
    });

    test('two different calls each leave their own message', () async {
      await inbox().recordCallChanges([ok('甲')], callId: 'c1');
      await inbox().recordCallChanges([ok('乙')], callId: 'c2');
      expect(await inbox().all(), hasLength(2));
    });
  });

  group('missed calls', () {
    test('leave a note with the scheduled time', () async {
      await inbox().recordMissedCall(
        callId: 'r1',
        scheduledAt: DateTime(2026, 11, 26, 18, 30),
      );
      final n = (await inbox().all()).single;
      expect(n.kind, InboxNotice.missedCall);
      expect(n.lines.single, '18:30 的来电');
    });

    test('the same missed call is not noted twice', () async {
      final t = DateTime(2026, 11, 26, 18, 30);
      await inbox().recordMissedCall(callId: 'r1', scheduledAt: t);
      await inbox().recordMissedCall(callId: 'r1', scheduledAt: t);
      expect(await inbox().all(), hasLength(1));
    });

    test('removing one leaves the others', () async {
      await inbox().recordMissedCall(
        callId: 'r1',
        scheduledAt: DateTime(2026, 11, 26, 18),
      );
      await inbox().recordMissedCall(
        callId: 'r2',
        scheduledAt: DateTime(2026, 11, 26, 19),
      );
      await inbox().remove('missed-r1');
      final left = await inbox().all();
      expect(left.map((n) => n.id), ['missed-r2']);
    });

    test('removing something that is not there is harmless', () async {
      await inbox().remove('nope');
      expect(await inbox().all(), isEmpty);
    });
  });

  group('reading', () {
    test('unread are counted and can be marked read', () async {
      await inbox().recordCallChanges([ok('甲')], callId: 'c1');
      await inbox().recordMissedCall(
        callId: 'r1',
        scheduledAt: DateTime(2026, 11, 26, 18, 30),
      );
      expect(await inbox().unreadCount(), 2);
      await inbox().markAllRead();
      expect(await inbox().unreadCount(), 0);
      expect(await inbox().all(), hasLength(2), reason: '标记已读不删除');
    });

    test('users are kept apart', () async {
      await inbox(user: 'a').recordCallChanges([ok('甲')], callId: 'c1');
      expect(await inbox(user: 'b').all(), isEmpty);
    });

    test('no user means nothing is stored', () async {
      await inbox(user: '').recordCallChanges([ok('甲')], callId: 'c1');
      expect(kv.data, isEmpty);
    });

    test('corrupted storage reads as empty', () async {
      kv.data['lina_inbox_v1_u1'] = '{not json';
      expect(await inbox().all(), isEmpty);
    });

    test('bad entries are skipped and good ones kept', () async {
      kv.data['lina_inbox_v1_u1'] =
          '[{"id":"a","kind":"plan_changed","text":"好","at":"2026-11-26T10:00:00Z"},{"id":""},5]';
      expect((await inbox().all()).single.id, 'a');
    });

    test('only the latest are kept', () async {
      final small = ChatInbox(
        store: kv,
        userId: 'u1',
        maxKeep: 2,
        now: () => now,
      );
      for (var i = 0; i < 4; i++) {
        await small.recordCallChanges([ok('第$i')], callId: 'c$i');
      }
      final all = await small.all();
      expect(all, hasLength(2));
      expect(all.first.lines.single, '第2');
    });
  });

  group('concurrent writes', () {
    test('并发 add 不会互相覆盖', () async {
      final a = inbox();
      final b = inbox();
      await Future.wait([
        for (var i = 0; i < 10; i++)
          (i.isEven ? a : b).add(
            InboxNotice(
              id: 'n$i',
              kind: InboxNotice.planChanged,
              text: 't',
              at: now,
            ),
          ),
      ]);
      expect((await inbox().all()).length, 10);
    });
  });
}
