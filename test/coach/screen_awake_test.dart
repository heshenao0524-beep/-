import 'package:flutter_lina/coach/screen_awake.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeWakelock implements WakelockBackend {
  final log = <String>[];
  bool failEnable = false;

  @override
  Future<void> enable() async {
    if (failEnable) throw StateError('no');
    log.add('on');
  }

  @override
  Future<void> disable() async => log.add('off');
}

void main() {
  test(
    'stays on through a whole session, including pause and review',
    () async {
      final w = FakeWakelock();
      final a = ScreenAwake(backend: w);
      for (final s in [
        TrainingState.opening,
        TrainingState.inSet,
        TrainingState.paused,
        TrainingState.review,
      ]) {
        await a.update(s);
      }
      expect(w.log, ['on']);
      expect(a.isOn, isTrue);
    },
  );

  test('releases when there is no session or it is closing', () async {
    final w = FakeWakelock();
    final a = ScreenAwake(backend: w);
    await a.update(TrainingState.inSet);
    await a.update(TrainingState.closing);
    expect(w.log, ['on', 'off']);
    expect(a.isOn, isFalse);
  });

  test('a failure does not throw and is retried on the next update', () async {
    final w = FakeWakelock()..failEnable = true;
    final a = ScreenAwake(backend: w);
    await a.update(TrainingState.inSet);
    expect(a.isOn, isFalse);
    w.failEnable = false;
    await a.update(TrainingState.inSet);
    expect(a.isOn, isTrue);
  });

  test('release is a no-op when already off', () async {
    final w = FakeWakelock();
    await ScreenAwake(backend: w).release();
    expect(w.log, isEmpty);
  });
}
