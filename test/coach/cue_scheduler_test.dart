import 'package:flutter_lina/coach/action_coverage.dart';
import 'package:flutter_lina/coach/cue_scheduler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  CoachingCue? at(
    CueScheduler s,
    int rep, {
    int target = 12,
    int clean = 0,
    ActionCoverage cov = ActionCoverage.live,
    String? recovered,
    ({double first, double last})? pace,
    List<String> points = const [],
  }) => s.next(
    repIndex: rep,
    targetReps: target,
    consecutiveCorrect: clean,
    coverage: cov,
    recoveredFrom: recovered,
    pace: pace,
    keyPoints: points,
  );

  test('12 次一组：过半在第 6 次、最后三个在第 10 次、最后一次在第 12 次', () {
    final s = CueScheduler();
    final got = {
      for (var i = 1; i <= 12; i++)
        if (at(s, i) case final c?) i: c.kind,
    };
    expect(got[6], 'half');
    expect(got[10], 'last3');
    expect(got[12], 'last');
  });

  test('两条之间至少隔 2 次；最后一次不受限制', () {
    final s = CueScheduler();
    expect(at(s, 10)?.kind, 'last3');
    expect(at(s, 11), isNull, reason: '刚带过');
    expect(at(s, 12)?.kind, 'last', reason: '最后一次永远给机会');
  });

  test('目标次数太少不带过半和最后三个', () {
    final s = CueScheduler();
    for (var i = 1; i <= 4; i++) {
      final c = at(s, i, target: 4);
      expect(c == null || c.kind == 'last', isTrue, reason: '第$i次');
    }
  });

  test('连续做对：有实时检测的动作第 3 次肯定，没有检测的动作不夸', () {
    expect(at(CueScheduler(), 3, clean: 3)?.kind, 'good');
    expect(
      at(CueScheduler(), 3, clean: 3, cov: ActionCoverage.postRep),
      isNull,
    );
    expect(at(CueScheduler(), 3, clean: 3, cov: ActionCoverage.none), isNull);
  });

  test('改过来了优先于肯定', () {
    expect(at(CueScheduler(), 5, clean: 3, recovered: '塌腕')?.kind, 'fixed');
  });

  test('速度比开头慢 40% 以上：提醒可能累了，同一次只提一回', () {
    final s = CueScheduler();
    final c = at(s, 7, pace: (first: 1.0, last: 1.6));
    expect(c?.kind, 'pace');
    expect(c!.text, contains('1.0秒到1.6秒'));
    expect(at(s, 8, pace: (first: 1.0, last: 1.3)), isNull);
  });

  test('动作要领轮着提，没有要领就不带', () {
    final s = CueScheduler();
    final a = at(s, 2, points: ['收紧核心', '肩放松']);
    expect(a?.kind, 'point');
    expect(a!.text, contains('收紧核心'));
    final b = at(s, 5, points: ['收紧核心', '肩放松']);
    expect(b!.text, contains('肩放松'));
    expect(at(CueScheduler(), 2), isNull);
  });

  test('新的一组重新来', () {
    final s = CueScheduler();
    at(s, 6);
    s.reset();
    expect(at(s, 6)?.kind, 'half');
  });
}
