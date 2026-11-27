import 'package:flutter_lina/call/reminder_planner.dart';
import 'package:flutter_lina/call/reminder_settings_store.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('settings json', () {
    test('defaults match the plan: on, 30 minutes, no quiet hours', () {
      const s = ReminderSettings();
      expect(s.enabled, isTrue);
      expect(s.leadTime, const Duration(minutes: 30));
      expect(s.hasQuietHours, isFalse);
    });

    test('round trips', () {
      const s = ReminderSettings(
        enabled: false,
        leadTime: Duration(minutes: 45),
        quietStartMinutes: 22 * 60,
        quietEndMinutes: 7 * 60,
      );
      expect(ReminderSettings.fromJson(s.toJson()), s);
    });

    test('anything unreadable falls back to the defaults', () {
      for (final bad in [null, 5, 'x', <Object?>[], {}]) {
        expect(
          ReminderSettings.fromJson(bad),
          const ReminderSettings(),
          reason: '$bad',
        );
      }
    });

    test('out of range numbers are ignored, not trusted', () {
      final s = ReminderSettings.fromJson({
        'leadMinutes': 99999,
        'quietStart': 5000,
        'quietEnd': -3,
      });
      expect(s.leadTime, const Duration(minutes: 30));
      expect(s.hasQuietHours, isFalse);
    });

    test('a lead time of zero or less is not accepted', () {
      expect(
        ReminderSettings.fromJson({'leadMinutes': 0}).leadTime,
        const Duration(minutes: 30),
      );
      expect(
        ReminderSettings.fromJson({'leadMinutes': -5}).leadTime,
        const Duration(minutes: 30),
      );
    });

    test('quiet hours with only one side are treated as none', () {
      expect(
        ReminderSettings.fromJson({'quietStart': 600}).hasQuietHours,
        isFalse,
      );
      expect(
        ReminderSettings.fromJson({'quietEnd': 600}).hasQuietHours,
        isFalse,
      );
    });

    test('only an explicit false switches reminders off', () {
      expect(ReminderSettings.fromJson({}).enabled, isTrue);
      expect(ReminderSettings.fromJson({'enabled': null}).enabled, isTrue);
      expect(ReminderSettings.fromJson({'enabled': false}).enabled, isFalse);
    });

    test(
      'copyWith changes only what it is told to, and can clear quiet hours',
      () {
        const s = ReminderSettings(
          quietStartMinutes: 600,
          quietEndMinutes: 700,
        );
        expect(s.copyWith(enabled: false).quietStartMinutes, 600);
        expect(s.copyWith(clearQuiet: true).hasQuietHours, isFalse);
        expect(
          s.copyWith(leadTime: const Duration(minutes: 10)).leadTime,
          const Duration(minutes: 10),
        );
      },
    );

    test('the offered lead times include the 30 minute default', () {
      expect(ReminderSettings.leadOptions, contains(30));
    });
  });

  group('store', () {
    late MemoryKeyValueStore kv;
    setUp(() => kv = MemoryKeyValueStore());
    ReminderSettingsStore store([String user = 'u1']) =>
        ReminderSettingsStore(store: kv, userId: user);

    test('nothing saved gives the defaults', () async {
      expect(await store().load(), const ReminderSettings());
    });

    test('a saved choice is remembered', () async {
      const s = ReminderSettings(
        enabled: false,
        leadTime: Duration(minutes: 10),
      );
      await store().save(s);
      expect(await store().load(), s);
    });

    test('users do not share settings', () async {
      await store('a').save(const ReminderSettings(enabled: false));
      expect((await store('b').load()).enabled, isTrue);
    });

    test('no user means nothing is stored', () async {
      await store('').save(const ReminderSettings(enabled: false));
      expect(kv.data, isEmpty);
      expect(await store('').load(), const ReminderSettings());
    });

    test('corrupted storage reads as the defaults', () async {
      kv.data['lina_reminder_v1_u1'] = '{broken';
      expect(await store().load(), const ReminderSettings());
    });

    test('saving announces the new settings', () async {
      final s = store();
      final seen = <ReminderSettings>[];
      s.changes.listen(seen.add);
      const next = ReminderSettings(leadTime: Duration(minutes: 20));
      await s.save(next);
      await Future<void>.delayed(Duration.zero);
      expect(seen, [next]);
      s.dispose();
    });
  });
}
