import 'dart:async';
// flutter_test pins fake_async; keep its fake timers without another direct dependency.
// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_lina/voice/training_speech.dart';

class FakeEngine implements TrainingSpeechEngine {
  final spoken = <String>[];
  Completer<void>? initialization;
  Completer<void>? speaking;
  bool fail = false;
  int stops = 0;
  final stopping = <Completer<void>>[];
  @override
  Future<void> initialize() async {
    await initialization?.future;
  }

  @override
  Future<void> speak(String text) async {
    if (fail) throw StateError('no TTS voice');
    spoken.add(text);
    await speaking?.future;
  }

  @override
  Future<void> stop() async {
    stops++;
    if (stopping.isNotEmpty) await stopping.removeAt(0).future;
  }
}

void main() {
  test('busy offers are dropped without replay after the engine finishes', () {
    fakeAsync((time) {
      final engine = FakeEngine()..speaking = Completer<void>();
      final speech = TrainingSpeech(
        engine: engine,
        now: () => time.elapsed,
        cooldown: const Duration(milliseconds: 100),
      );
      speech.offer('左腕保持中立', stillRelevant: () => true);
      time.flushMicrotasks();
      expect(engine.spoken, ['左腕保持中立']);
      time.elapse(const Duration(milliseconds: 100));
      speech.offer('右手手腕保持中立', stillRelevant: () => true);
      engine.speaking!.complete();
      engine.speaking = null;
      time.flushMicrotasks();
      expect(engine.spoken, ['左腕保持中立']);
      speech.offer('双手手腕保持中立', stillRelevant: () => true);
      time.flushMicrotasks();
      expect(engine.spoken, ['左腕保持中立', '双手手腕保持中立']);
      speech.dispose();
      time.flushMicrotasks();
    });
  });

  test(
    'offers even just before the five-second cooldown ends are never replayed',
    () {
      fakeAsync((time) {
        final engine = FakeEngine();
        final speech = TrainingSpeech(engine: engine, now: () => time.elapsed);
        speech.offer('左手手腕保持中立', stillRelevant: () => true);
        time.flushMicrotasks();
        speech.offer('右手手腕保持中立', stillRelevant: () => true);
        time.elapse(const Duration(milliseconds: 4500));
        speech.offer('右手手腕保持中立', stillRelevant: () => true);
        time.elapse(const Duration(milliseconds: 500));
        time.flushMicrotasks();
        expect(engine.spoken, ['左手手腕保持中立']);
        speech.offer('双手手腕保持中立', stillRelevant: () => true);
        time.flushMicrotasks();
        expect(engine.spoken.last, '双手手腕保持中立');
        speech.dispose();
        time.flushMicrotasks();
      });
    },
  );

  test(
    'rechecks relevance after initialization before starting the cooldown',
    () {
      fakeAsync((time) {
        final engine = FakeEngine()..initialization = Completer<void>();
        final speech = TrainingSpeech(engine: engine, now: () => time.elapsed);
        var relevant = true;
        speech.offer('左手手腕保持中立', stillRelevant: () => relevant);
        time.flushMicrotasks();
        relevant = false;
        engine.initialization!.complete();
        time.flushMicrotasks();
        expect(engine.spoken, isEmpty);
        speech.offer('右手手腕保持中立', stillRelevant: () => true);
        time.flushMicrotasks();
        expect(engine.spoken, ['右手手腕保持中立']);
        speech.dispose();
        time.flushMicrotasks();
      });
    },
  );

  test(
    'cancel invalidates late initialization and dispose rejects future offers',
    () {
      fakeAsync((time) {
        final engine = FakeEngine()..initialization = Completer<void>();
        final speech = TrainingSpeech(engine: engine, now: () => time.elapsed);
        speech.offer('左手手腕保持中立', stillRelevant: () => true);
        time.flushMicrotasks();
        speech.cancel();
        engine.initialization!.complete();
        time.flushMicrotasks();
        expect(engine.spoken, isEmpty);
        speech.offer('右手手腕保持中立', stillRelevant: () => true);
        time.flushMicrotasks();
        expect(engine.spoken, ['右手手腕保持中立']);
        speech.offer('左手手腕保持中立', stillRelevant: () => true);
        speech.dispose();
        speech.offer('双手手腕保持中立', stillRelevant: () => true);
        time.elapse(const Duration(seconds: 10));
        time.flushMicrotasks();
        expect(engine.spoken, ['右手手腕保持中立']);
        expect(engine.stops, greaterThanOrEqualTo(2));
      });
    },
  );

  test(
    'TTS errors and timeouts stop safely without unhandled async errors',
    () {
      fakeAsync((time) {
        final engine = FakeEngine()..speaking = Completer<void>();
        final speech = TrainingSpeech(
          engine: engine,
          now: () => time.elapsed,
          operationTimeout: const Duration(milliseconds: 500),
          cooldown: Duration.zero,
        );
        speech.offer('左手手腕保持中立', stillRelevant: () => true);
        time.flushMicrotasks();
        time.elapse(const Duration(milliseconds: 501));
        time.flushMicrotasks();
        expect(engine.stops, 1);
        engine.speaking = null;
        engine.fail = true;
        speech.offer('右手手腕保持中立', stillRelevant: () => true);
        time.flushMicrotasks();
        expect(engine.stops, 2);
        engine.fail = false;
        speech.offer('双手手腕保持中立', stillRelevant: () => true);
        time.flushMicrotasks();
        expect(engine.spoken.last, '双手手腕保持中立');
        speech.dispose();
        time.flushMicrotasks();
      });
    },
  );
  test('new offers wait for every stop already requested by cancellation', () {
    fakeAsync((time) {
      final firstStop = Completer<void>();
      final secondStop = Completer<void>();
      final engine = FakeEngine()..stopping.addAll([firstStop, secondStop]);
      final speech = TrainingSpeech(engine: engine, now: () => time.elapsed);
      speech.cancel();
      speech.cancel();
      secondStop.complete();
      time.flushMicrotasks();
      speech.offer('左手手腕保持中立', stillRelevant: () => true);
      time.flushMicrotasks();
      expect(engine.spoken, isEmpty);
      firstStop.complete();
      time.flushMicrotasks();
      expect(engine.spoken, ['左手手腕保持中立']);
      speech.dispose();
      time.flushMicrotasks();
    });
  });
}
