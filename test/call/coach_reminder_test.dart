import 'package:flutter_lina/call/coach_reminder.dart';
import 'package:flutter_lina/call/reminder_planner.dart';
import 'package:flutter_lina/call/reminder_scheduler.dart';
import 'package:flutter_lina/call/reminder_settings_store.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_test/flutter_test.dart';

class _System implements ReminderBackend {
  bool allowed = true, fail = false;
  final pending = <String, PlannedReminder>{};
  @override
  Future<bool> isPermitted() async => allowed;
  @override
  Future<void> schedule(PlannedReminder r) async {
    if (fail) throw StateError('denied');
    pending[r.id] = r;
  }

  @override
  Future<void> cancel(String id) async {
    pending.remove(id);
  }

  @override
  Future<void> cancelAll() async {
    pending.clear();
  }
}

void main() {
  final now = DateTime(2026, 12, 11, 17, 10, 5);
  late _System os;
  late ReminderSettingsStore store;
  late CoachReminder tool;
  setUp(() {
    os = _System();
    store = ReminderSettingsStore(store: MemoryKeyValueStore(), userId: 'u');
    tool = CoachReminder(store: store, backend: os, now: () => now);
    addTearDown(store.dispose);
  });

  test(
    'an exact callback works without a timed training plan and replaces its earlier alarm',
    () async {
      await tool.schedule({'call_at': '2026-12-11 18:00'});
      final result = await tool.schedule({'after_minutes': 2});
      final at = now.add(const Duration(minutes: 2));
      expect(result['ok'], true);
      expect(os.pending.values.single.fireAt, at);
      final plan = const ReminderPlanner().plan(
        schedules: [],
        settings: await store.load(),
        now: now,
      );
      expect(plan.single.fireAt, at);
      expect(plan.single.isCallback, true);
    },
  );
  test(
    'denied, past, quiet and failed native writes do not claim success or erase the existing time',
    () async {
      expect(
        (await tool.schedule({'call_at': '2026-12-11 13:00'}))['ok'],
        false,
      );
      await tool.schedule({'call_at': '2026-12-11 18:00'});
      os.allowed = false;
      expect((await tool.schedule({'after_minutes': 2}))['ok'], false);
      os.allowed = true;
      await store.save(
        (await store.load()).copyWith(
          quietStartMinutes: 19 * 60,
          quietEndMinutes: 20 * 60,
        ),
      );
      expect(
        (await tool.schedule({'call_at': '2026-12-11 19:10'}))['ok'],
        false,
      );
      os.fail = true;
      expect((await tool.schedule({'after_minutes': 2}))['ok'], false);
      expect((await store.load()).callbackAt, DateTime(2026, 12, 11, 18));
      expect(os.pending.length, 1);
    },
  );
}
