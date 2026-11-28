import 'package:flutter_lina/coach/rep_counter_offset.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('counts from zero by default', () {
    final c = RepCounterOffset();
    expect(c.shown, 0);
    c.onSdkReps(3);
    expect(c.shown, 3);
  });

  test('continuing a set starts from the stopped rep', () {
    final c = RepCounterOffset(startFrom: 9);
    expect(c.shown, 9);
    c.onSdkReps(1);
    expect(c.shown, 10);
    c.onSdkReps(3);
    expect(c.shown, 12);
  });

  test('pausing freezes the count', () {
    final c = RepCounterOffset()..onSdkReps(5);
    c.pause();
    expect(c.paused, isTrue);
    expect(c.onSdkReps(6), isFalse);
    expect(c.shown, 5, reason: '暂停期间次数不增长');
  });

  test('resuming does not count the half rep that was in progress', () {
    final c = RepCounterOffset()..onSdkReps(5);
    c.pause();
    // 暂停瞬间正在做的第 6 次，恢复时被识别器因间隔过大而结束并计入。
    c.onSdkReps(6); // 暂停中，忽略
    c.resume();
    expect(c.shown, 5);
    c.onSdkReps(7); // 恢复后真正新做完的一次
    expect(c.shown, 6);
  });

  test('resume without pause changes nothing', () {
    final c = RepCounterOffset()..onSdkReps(4);
    c.resume();
    expect(c.shown, 4);
    c.onSdkReps(5);
    expect(c.shown, 5);
  });

  test('pause and resume twice keeps accumulating', () {
    final c = RepCounterOffset()..onSdkReps(2);
    c.pause();
    c.resume();
    c.onSdkReps(4);
    expect(c.shown, 4);
    c.pause();
    c.resume();
    c.onSdkReps(5);
    expect(c.shown, 5);
  });

  test('onSdkReps reports whether the shown count changed', () {
    final c = RepCounterOffset();
    expect(c.onSdkReps(1), isTrue);
    expect(c.onSdkReps(1), isFalse);
  });

  test('a rebuilt recognizer that counts from zero again realigns', () {
    final c = RepCounterOffset(startFrom: 9)..onSdkReps(2);
    expect(c.shown, 11);
    c.onSdkReps(0);
    expect(c.shown, 9);
  });

  test('reset starts a new set', () {
    final c = RepCounterOffset(startFrom: 9)..onSdkReps(3);
    c.pause();
    c.reset();
    expect(c.paused, isFalse);
    expect(c.shown, 0);
    c.reset(startFrom: 4);
    expect(c.shown, 4);
  });

  group('he says the count is wrong', () {
    test('the shown count becomes his number and keeps counting from it', () {
      final c = RepCounterOffset()..onSdkReps(8);
      expect(c.shown, 8);
      c.correctTo(7);
      expect(c.shown, 7);
      c.onSdkReps(9); // 识别器又数了一次
      expect(c.shown, 8, reason: '从他说的 7 接着数');
    });

    test('it can also go up', () {
      final c = RepCounterOffset()..onSdkReps(5);
      c.correctTo(8);
      expect(c.shown, 8);
      c.onSdkReps(6);
      expect(c.shown, 9);
    });

    test('while paused, the frozen number changes and resume keeps it', () {
      final c = RepCounterOffset()..onSdkReps(5);
      c.pause();
      c.correctTo(4);
      expect(c.shown, 4);
      c.resume();
      expect(c.shown, 4);
      c.onSdkReps(6);
      expect(c.shown, 5);
    });

    test('with a start-from offset it still lands on his number', () {
      final c = RepCounterOffset(startFrom: 6)..onSdkReps(2);
      expect(c.shown, 8);
      c.correctTo(7);
      expect(c.shown, 7);
    });
  });

  group('away and return', () {
    test('away pauses like a manual pause: late sdk reps do not count', () {
      final c = RepCounterOffset()..onSdkReps(3);
      c.pause(); // 离开画面
      c.onSdkReps(4); // 离开前的半次被识别器补记
      expect(c.shown, 3);
      c.resume(); // 回来
      expect(c.shown, 3);
      c.onSdkReps(5);
      expect(c.shown, 4);
    });

    test(
      'pause is idempotent so a manual pause during away keeps the value',
      () {
        final c = RepCounterOffset()..onSdkReps(2);
        c.pause();
        c.onSdkReps(3);
        c.pause();
        expect(c.shown, 2);
      },
    );
  });
}
