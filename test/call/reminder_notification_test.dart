import 'package:flutter_lina/call/reminder_notification.dart';
import 'package:flutter_lina/call/reminder_planner.dart';
import 'package:flutter_test/flutter_test.dart';

PlannedReminder reminder(String id, DateTime train) => PlannedReminder(
  id: id,
  fireAt: train.subtract(const Duration(minutes: 30)),
  trainingAt: train,
  scheduleId: 1,
);

void main() {
  group('notification id', () {
    test('is stable: the same reminder always maps to the same number', () {
      expect(
        ReminderNotification.notificationId('remind-1'),
        ReminderNotification.notificationId('remind-1'),
      );
    });

    test('different reminders get different numbers', () {
      final ids = {
        for (var i = 0; i < 500; i++)
          ReminderNotification.notificationId('remind-$i'),
      };
      expect(ids, hasLength(500), reason: '500 个提醒不应该撞号');
    });

    test('always fits a positive 31-bit integer, as the system requires', () {
      for (final s in ['remind-1', 'remind-99999', '', '一二三', 'x' * 500]) {
        final n = ReminderNotification.notificationId(s);
        expect(n, greaterThanOrEqualTo(0), reason: s);
        expect(n, lessThanOrEqualTo(0x7FFFFFFF), reason: s);
      }
    });

    test(
      'matches values computed independently, so the algorithm cannot drift',
      () {
        // 值由独立实现（Python）按 FNV-1a 32 位算出。改了算法，已经排进系统的提醒
        // 就取消不掉了，所以把它钉死。
        expect(ReminderNotification.notificationId('remind-1'), 165881626);
        expect(ReminderNotification.notificationId('a'), 1678518572);
        expect(ReminderNotification.notificationId('remind-99999'), 1662388846);
      },
    );
  });

  group('content', () {
    final r = reminder('remind-1', DateTime(2026, 11, 26, 19, 0));

    test('says which training, in plain words', () {
      expect(ReminderNotification.title(), 'Lumi 来电');
      expect(ReminderNotification.body(r), '19:00 的训练快开始了，接听让 Lumi 提醒你');
    });

    test('the payload round trips', () {
      final back = ReminderNotification.parsePayload(
        ReminderNotification.payload(r),
      )!;
      expect(back.id, 'remind-1');
      expect(back.trainingAt.isAtSameMomentAs(r.trainingAt), isTrue);
      expect(back.fireAt.isAtSameMomentAs(r.fireAt), isTrue);
    });

    test('a payload that is not ours is ignored', () {
      for (final bad in [
        null,
        '',
        'hello',
        '{}',
        '[]',
        '{"t":"other","id":"x"}',
        '{"t":"reminder_call"}',
      ]) {
        expect(ReminderNotification.parsePayload(bad), isNull, reason: '$bad');
      }
    });

    test('the channel is a fixed, named call channel', () {
      // 换成铃声后换了渠道 id（渠道的铃声建好后系统不让改），旧渠道会被删掉。
      expect(ReminderNotification.channelId, 'lina_reminder_call_v2');
      expect(ReminderNotification.oldChannelIds, ['lina_reminder_call']);
      expect(ReminderNotification.channelName, isNotEmpty);
    });
  });

  group('tapping a notification', () {
    final train = DateTime(2026, 11, 26, 19, 0);
    final tapped = TappedReminder(
      id: 'remind-1',
      trainingAt: train,
      fireAt: train.subtract(const Duration(minutes: 30)),
    );

    test('right when it rings: answer', () {
      expect(
        decideTap(tapped, now: DateTime(2026, 11, 26, 18, 31)),
        TapDecision.answer,
      );
    });

    test('after the training started but only a little: still answer', () {
      expect(
        decideTap(tapped, now: DateTime(2026, 11, 26, 19, 4)),
        TapDecision.answer,
      );
    });

    test(
      'long after the training time: it is a missed call, not a late ring',
      () {
        expect(
          decideTap(tapped, now: DateTime(2026, 11, 26, 19, 6)),
          TapDecision.missed,
        );
        expect(
          decideTap(tapped, now: DateTime(2026, 11, 27, 9)),
          TapDecision.missed,
        );
      },
    );

    test('the tolerance is configurable', () {
      expect(
        decideTap(
          tapped,
          now: DateTime(2026, 11, 26, 19, 20),
          lateTolerance: const Duration(minutes: 30),
        ),
        TapDecision.answer,
      );
    });
  });
}
