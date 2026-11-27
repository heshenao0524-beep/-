import 'package:fake_async/fake_async.dart';
import 'package:flutter_lina/coach/speech_gate.dart';
import 'package:flutter_test/flutter_test.dart';

SpeechGate gate() => SpeechGate(
  noSpeechTimeout: const Duration(seconds: 3),
  maxSpeech: const Duration(seconds: 8),
);

void main() {
  test('fires when the coach finishes speaking', () {
    fakeAsync((async) {
      final g = gate();
      var fired = 0;
      g.arm(() => fired++);
      g.onSpeechStart();
      async.elapse(const Duration(seconds: 2));
      expect(fired, 0, reason: '还在说，不能停');
      g.onSpeechEnd();
      expect(fired, 1);
    });
  });

  test('does not fire on a speech end that it never saw start', () {
    fakeAsync((async) {
      final g = gate();
      var fired = 0;
      g.arm(() => fired++);
      g.onSpeechEnd(); // 之前一句话（报数）的结尾
      expect(fired, 0);
      g.onSpeechStart();
      g.onSpeechEnd();
      expect(fired, 1);
    });
  });

  test('falls back when the coach never speaks', () {
    fakeAsync((async) {
      final g = gate();
      var fired = 0;
      g.arm(() => fired++);
      async.elapse(const Duration(seconds: 2, milliseconds: 900));
      expect(fired, 0);
      async.elapse(const Duration(milliseconds: 200));
      expect(fired, 1);
    });
  });

  test('once the coach starts, the no-speech timeout no longer applies', () {
    fakeAsync((async) {
      final g = gate();
      var fired = 0;
      g.arm(() => fired++);
      g.onSpeechStart();
      async.elapse(const Duration(seconds: 7));
      expect(fired, 0, reason: '开口后按“说完”等，不按“没开口”超时');
    });
  });

  test('a speech that runs too long is cut off by the cap', () {
    fakeAsync((async) {
      final g = gate();
      var fired = 0;
      g.arm(() => fired++);
      g.onSpeechStart();
      async.elapse(const Duration(seconds: 8));
      expect(fired, 1);
    });
  });

  test('fires only once', () {
    fakeAsync((async) {
      final g = gate();
      var fired = 0;
      g.arm(() => fired++);
      g.onSpeechStart();
      g.onSpeechEnd();
      g.onSpeechEnd();
      async.elapse(const Duration(seconds: 30));
      expect(fired, 1);
      expect(g.armed, isFalse);
    });
  });

  test('cancel drops the action and the timers', () {
    fakeAsync((async) {
      final g = gate();
      var fired = 0;
      g.arm(() => fired++);
      g.cancel();
      async.elapse(const Duration(seconds: 30));
      g.onSpeechStart();
      g.onSpeechEnd();
      expect(fired, 0);
    });
  });

  test('arming again replaces the earlier action and restarts the timer', () {
    fakeAsync((async) {
      final g = gate();
      final log = <String>[];
      g.arm(() => log.add('a'));
      async.elapse(const Duration(seconds: 2));
      g.arm(() => log.add('b'));
      async.elapse(const Duration(seconds: 2));
      expect(log, isEmpty, reason: '重新计时，还没到 3 秒');
      async.elapse(const Duration(seconds: 1));
      expect(log, ['b']);
    });
  });

  test('speech events while not armed do nothing', () {
    fakeAsync((async) {
      final g = gate();
      g.onSpeechStart();
      g.onSpeechEnd();
      expect(g.armed, isFalse);
      expect(g.speaking, isFalse);
    });
  });
}
