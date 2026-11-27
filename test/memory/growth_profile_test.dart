import 'package:flutter_lina/memory/growth_profile.dart';
import 'package:flutter_lina/memory/memory_models.dart';
import 'package:flutter_test/flutter_test.dart';

final now = DateTime(2026, 11, 27, 19);

SetHistory set(
  int daysAgo, {
  String code = 'pec',
  String name = '蝴蝶机夹胸',
  int reps = 12,
  int target = 12,
  double? kg,
  Map<String, int> errors = const {},
  List<String> disputed = const [],
  bool early = false,
  String? legacyMain,
}) => SetHistory(
  date: now.subtract(Duration(days: daysAgo)),
  exerciseCode: code,
  exerciseName: name,
  setIndex: 1,
  reps: reps,
  targetReps: target,
  weightKg: kg,
  errors: errors,
  disputed: disputed,
  stoppedEarly: early,
  mainError: legacyMain,
);

void main() {
  test('a problem he fixed is said to be fixed, with when', () {
    final d = GrowthProfile.describe([
      set(10, errors: {'塌腕': 4}),
      set(10, errors: {'塌腕': 2}),
      set(3),
      set(3),
      set(0),
    ], now);
    expect(d, contains('塌腕：2 组出现过'));
    expect(d, contains('已经改好了'));
    expect(d, contains('之后 3 组都没再出现'));
  });

  test('a problem still happening is said to be still there', () {
    final d = GrowthProfile.describe([
      set(3),
      set(0, errors: {'耸肩': 1}),
    ], now);
    expect(d, contains('耸肩'));
    expect(d, contains('最近这组还有'));
    expect(d, isNot(contains('改好了')));
  });

  test('getting better but not yet fixed', () {
    final d = GrowthProfile.describe([
      set(2, errors: {'节奏太快': 3}),
      set(0),
    ], now);
    expect(d, contains('在好转'));
  });

  test('fixed for a while, then back: says so', () {
    final d = GrowthProfile.describe([
      set(9, errors: {'塌腕': 1}),
      set(8),
      set(7),
      set(6),
      set(0, errors: {'塌腕': 1}),
    ], now);
    expect(d, contains('之前改好过一阵又出现了'));
  });

  test('progress in load and reps is kept', () {
    final d = GrowthProfile.describe([
      set(14, kg: 15, reps: 8),
      set(14, kg: 15, reps: 9),
      set(0, kg: 17.5),
      set(0, kg: 17.5),
    ], now);
    expect(d, contains('重量从15公斤加到17.5公斤'));
    expect(d, contains('都做满了'));
    expect(d, contains('比以前做得满'));
  });

  test('every problem is kept, not only the most frequent', () {
    final d = GrowthProfile.describe([
      set(0, errors: {'塌腕': 5, '耸肩': 1, '节奏太快': 1}),
    ], now);
    expect(d, contains('塌腕'));
    expect(d, contains('耸肩'));
    expect(d, contains('节奏太快'));
  });

  test('what he disputed is remembered', () {
    final d = GrowthProfile.describe([
      set(0, errors: {'塌腕': 1}, disputed: ['塌腕']),
    ], now);
    expect(d, contains('他说过没有这些问题：塌腕'));
  });

  test('sets done cleanly are counted, as something to praise', () {
    final d = GrowthProfile.describe([
      set(1, errors: {'耸肩': 1}),
      set(0),
      set(0),
    ], now);
    expect(d, contains('2 组全程没问题'));
  });

  test('old records with only the main error still count', () {
    final d = GrowthProfile.describe([set(0, legacyMain: '塌腕')], now);
    expect(d, contains('塌腕'));
  });

  test('all exercises are described, most recent first, none dropped', () {
    final all = GrowthProfile.describeAll([
      set(30, code: 'a', name: '侧平举'),
      set(5, code: 'b', name: '坐姿推胸'),
      set(0, code: 'c', name: '蝴蝶机夹胸'),
    ], now);
    expect(all, hasLength(3));
    expect(all[0], startsWith('蝴蝶机夹胸'));
    expect(all[2], startsWith('侧平举'));
  });

  test('history round-trips every problem and disputes', () {
    final h = set(0, errors: {'塌腕': 2, '耸肩': 1}, disputed: ['耸肩']);
    final back = SetHistory.fromJson(h.toJson())!;
    expect(back.errors, {'塌腕': 2, '耸肩': 1});
    expect(back.disputed, ['耸肩']);
  });
}
