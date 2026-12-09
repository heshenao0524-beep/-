import 'package:flutter_lina/coach/countdown_cues.dart';
import 'package:flutter_test/flutter_test.dart';

List<int> ms(List<Duration>? cues) => [for (final c in cues!) c.inMilliseconds];

void main() {
  group('countdownCues', () {
    test('numbers follow their position in the spoken text', () {
      // 「3、2、1，开始」8 个字，2100ms：3 在第 0 个字，2 在第 2 个字，1 在第 4 个字，开始在第 6 个字。
      expect(ms(countdownCues('3、2、1，开始', 2100)), [0, 525, 1050, 1575]);
    });

    test('Chinese numerals and spaces work too', () {
      expect(countdownCues('三，二，一，开始', 2000), isNotNull);
      expect(countdownCues('3 、 2 、 1 ， 开始', 2100), isNotNull);
    });

    test('a leading word shifts the numbers later, not earlier', () {
      final plain = ms(countdownCues('3、2、1，开始', 2100));
      final lead = ms(countdownCues('好，3、2、1，开始', 2400));
      expect(lead.first, greaterThan(plain.first));
    });

    test('no go word: finish right after the 1, at most 300ms past the audio', () {
      final c = ms(countdownCues('3、2、1', 1500));
      expect(c.last, lessThanOrEqualTo(1500 + 300));
      expect(c.last, greaterThanOrEqualTo(c[2]));
    });

    test('each number stays up at least 400ms and order never reverses', () {
      final c = ms(countdownCues('321开始', 900));
      for (var i = 1; i < c.length; i++) {
        expect(c[i] - c[i - 1], greaterThanOrEqualTo(400));
      }
    });

    test('not a countdown: no permission to start', () {
      expect(countdownCues('好嘞，准备开始', 2000), isNull);
      expect(countdownCues('2、3、1', 2000), isNull, reason: '顺序不对');
      expect(countdownCues('', 2000), isNull);
      expect(countdownCues('三组，每组二十次，先做一次', 2600), isNull);
      expect(liveCountdownStep('收到，咱们开始。'), isNull);
      expect(liveCountdownStep('好，三，二'), 1);
      expect(liveCountdownStep('好，三，二，一，开始！'), 3);
    });

    test('implausible audio length: null', () {
      expect(countdownCues('3、2、1，开始', 300), isNull);
      expect(countdownCues('3、2、1，开始', 11000), isNull);
      expect(countdownCues('好，跟我来，三、二、一、开始。', 6240), isNotNull);
    });
  });
}
