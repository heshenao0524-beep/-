import 'dart:async';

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

/// 底层调用手动放行，用来制造乱序完成。
class GatedWakelock implements WakelockBackend {
  final log = <String>[];
  final gates = <Completer<void>>[];

  Future<void> _call(String name) {
    log.add(name);
    final c = Completer<void>();
    gates.add(c);
    return c.future;
  }

  @override
  Future<void> enable() => _call('on');

  @override
  Future<void> disable() => _call('off');
}

void main() {
  test('rapid on then off ends off, calls never overlap', () async {
    final w = GatedWakelock();
    final a = ScreenAwake(backend: w);
    final f1 = a.update(TrainingState.guiding);
    final f2 = a.update(TrainingState.completed);
    await Future<void>.delayed(Duration.zero);
    expect(w.log, ['on'], reason: '上一个调用没完成前不发下一个');
    w.gates[0].complete();
    await Future<void>.delayed(Duration.zero);
    expect(w.log, ['on', 'off']);
    w.gates[1].complete();
    await Future.wait([f1, f2]);
    expect(a.isOn, isFalse);
  });

  test(
    'stays on through a whole session, including forced pause and rest',
    () async {
      final w = FakeWakelock();
      final a = ScreenAwake(backend: w);
      for (final s in [
        TrainingState.prepareDemo,
        TrainingState.guiding,
        TrainingState.forcedPause,
        TrainingState.resting,
      ]) {
        await a.update(s);
      }
      expect(w.log, ['on']);
      expect(a.isOn, isTrue);
    },
  );

  test('releases when training is completed', () async {
    final w = FakeWakelock();
    final a = ScreenAwake(backend: w);
    await a.update(TrainingState.guiding);
    await a.update(TrainingState.completed);
    expect(w.log, ['on', 'off']);
    expect(a.isOn, isFalse);
  });

  test('a failure does not throw and is retried on the next update', () async {
    final w = FakeWakelock()..failEnable = true;
    final a = ScreenAwake(backend: w);
    await a.update(TrainingState.guiding);
    expect(a.isOn, isFalse);
    w.failEnable = false;
    await a.update(TrainingState.guiding);
    expect(a.isOn, isTrue);
  });

  test('release is a no-op when already off', () async {
    final w = FakeWakelock();
    await ScreenAwake(backend: w).release();
    expect(w.log, isEmpty);
  });
}
