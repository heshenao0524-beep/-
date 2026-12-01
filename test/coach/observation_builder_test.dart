import 'package:flutter_lina/coach/observation_builder.dart';
import 'package:flutter_lina/coach/set_stats.dart';
import 'package:flutter_lina/voice/realtime/leak_detector.dart';
import 'package:flutter_test/flutter_test.dart';

/// 按第 1、2、3… 次记上用时（毫秒）。
SetStats withTimes(SetStats s, List<int> ms) {
  for (var i = 0; i < ms.length; i++) {
    s.addConcentric(i + 1, ms[i]);
  }
  return s;
}

void main() {
  const builder = ObservationBuilder();

  test('peak observation with an error matches the plan example', () {
    final stats = withTimes(
      SetStats()
        ..addError('塌腕', 4, side: 'right')
        ..addError('塌腕', 6)
        ..addError('塌腕', 7),
      [1800, 1800, 1800, 2200, 2200, 2200],
    );
    final text = builder.peak(
      setIndex: 2,
      repIndex: 7,
      targetReps: 12,
      stats: stats,
      recentUtterances: ['六，手腕立住'],
      currentError: '塌腕',
      currentErrorSide: 'right',
    );
    expect(text, contains('[观察] 第2组 第7/12次 到顶点'));
    expect(text, contains('塌腕，右手'));
    expect(text, contains('本组塌腕第3次，第4、6、7次'));
    expect(text, contains('用力阶段的用时：最先记到的3次平均1.8秒，最近记到的3次平均2.2秒'));
    expect(text, isNot(contains('慢')), reason: '只给数字，不下结论');
    expect(text, isNot(contains('吃力')));
    expect(text, contains('“六，手腕立住”'));
    expect(text, contains('还剩5次'));
    expect(text, endsWith('这一下说不说由你定。没有新的问题就不说，别重复刚说过的提醒；不说就什么都不输出'));
  });

  test('a clean rep is just the facts of that rep', () {
    final text = builder.peak(
      setIndex: 1,
      repIndex: 3,
      targetReps: 12,
      stats: SetStats(),
      recentUtterances: const [],
    );
    expect(text, isNot(contains('本次')));
    expect(text, isNot(contains('用时')));
    expect(text, isNot(contains('你最近说过')));
    expect(text, isNot(contains('[需要回应]')), reason: '说不说由她定，没有命令');
  });

  test('pending error from the previous rep is carried over', () {
    final text = builder.peak(
      setIndex: 1,
      repIndex: 5,
      targetReps: 12,
      stats: SetStats(),
      recentUtterances: const [],
      pendingError: '没回到位',
    );
    expect(text, contains('上一次：没回到位'));
  });

  test('disputed error is marked', () {
    final stats = SetStats()
      ..addError('塌腕', 4)
      ..dispute('塌腕');
    final text = builder.peak(
      setIndex: 1,
      repIndex: 5,
      targetReps: 12,
      stats: stats,
      recentUtterances: const [],
      currentError: '塌腕',
    );
    expect(text, contains('他认为没有这个问题'));
  });

  group('set end carries facts, not a verdict', () {
    SetStats stats() => withTimes(
      SetStats()
        ..addError('塌腕', 6)
        ..addError('塌腕', 4),
      [1200, 1300, 1200, 1600, 1800, 2100],
    );

    String build({bool clean = false, int? target = 12}) => builder.setEnd(
      setIndex: 2,
      reps: 12,
      stats: stats(),
      targetReps: target,
      weightKg: 20,
      clean: clean,
    );

    test('it lists what happened and where', () {
      final text = build();
      expect(text, contains('第2组结束，完成12次，重量20公斤'));
      expect(text, contains('目标12次'));
      expect(text, contains('塌腕2次，第4、6次'), reason: '按第几次排好，不按到达先后');
      expect(
        text,
        contains('每次用力阶段的用时，单位秒：第1次1.2、第2次1.3、第3次1.2、第4次1.6、第5次1.8、第6次2.1'),
      );
    });

    test('a disputed error says so', () {
      final s = SetStats()
        ..addError('塌腕', 4)
        ..dispute('塌腕');
      final text = builder.setEnd(setIndex: 1, reps: 10, stats: s);
      expect(text, contains('塌腕1次，第4次，他认为没有这个问题'));
    });

    test('where the page goes next is a fact, not praise or an order', () {
      final review = build();
      expect(review, contains('接下来：进入组间休息'));
      final stay = build(clean: true);
      expect(stay, contains('接下来：留在训练画面休息'));
      // 休息多久页面自己定（计划里的时间、教练调长的时间），观察里不写一个可能不对的数。
      expect(review, isNot(contains('90')));
      expect(stay, isNot(contains('90')));
      for (final text in [review, stay]) {
        for (final verdict in ['做得很好', '不用看复盘', '具体夸他', '让他去看手机']) {
          expect(text, isNot(contains(verdict)), reason: verdict);
        }
        expect(text, contains('[需要回应] 一句收尾'));
        expect(text, contains('按这一组实际的情况说'));
      }
    });

    test('without timing data there is no pace line', () {
      final text = builder.setEnd(setIndex: 1, reps: 12, stats: SetStats());
      expect(text, isNot(contains('用时')));
    });
  });

  group('ready check', () {
    test('first exercise of the day gives the full context', () {
      final text = builder.readyCheck(
        exerciseName: '蝴蝶机夹胸',
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 3,
        nickname: '小雨',
        partOfDay: '晚上',
        todayBodyPart: '胸',
        lastTimeNote: '最后一组塌腕明显，重量17.5公斤',
        bodyStatusNote: '最近膝盖不舒服',
        firstTimeUser: true,
      );
      expect(text, contains('当天第一个动作：蝴蝶机夹胸'));
      expect(text, contains('现在是晚上'));
      expect(text, contains('他叫小雨'));
      expect(text, contains('今天练胸'));
      expect(text, contains('上次的情况：最后一组塌腕明显'));
      expect(text, contains('他最近说过：最近膝盖不舒服'));
      expect(text, contains('第一次使用'));
      expect(text, contains('3组，每组12次'));
      // 只给事实，怎么开口由她定；要她做的是问“准备好了吗”。
      expect(text, contains('[需要回应]'));
      expect(text, contains('准备好了吗'));
      expect(text, isNot(contains('打招呼')));
    });

    test('later exercises only ask for a short intro', () {
      final text = builder.readyCheck(
        exerciseName: '坐姿推胸',
        firstExerciseOfDay: false,
        targetReps: 12,
        totalSets: 3,
        nickname: '小雨',
        partOfDay: '晚上',
        todayBodyPart: '胸',
      );
      expect(text, contains('换到下一个动作：坐姿推胸'));
      expect(text, isNot(contains('小雨')));
      expect(text, isNot(contains('现在是')));
      expect(text, contains('准备好了吗'));
    });

    test('a later exercise still gets its own last-time note', () {
      final text = builder.readyCheck(
        exerciseName: '坐姿推胸',
        firstExerciseOfDay: false,
        targetReps: 12,
        totalSets: 3,
        lastTimeNote: '昨天做了3组',
      );
      expect(text, contains('这个动作上次的情况：昨天做了3组'));
    });

    test('missing facts are left out, never invented', () {
      final text = builder.readyCheck(
        exerciseName: '蝴蝶机夹胸',
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 3,
      );
      expect(text, isNot(contains('他叫')));
      expect(text, isNot(contains('上次')));
      expect(text, isNot(contains('他最近说过')));
      expect(text, isNot(contains('第一次使用')));
    });

    test('ready check carries no system words', () {
      final detector = LeakDetector();
      final text = builder.readyCheck(
        exerciseName: '蝴蝶机夹胸',
        firstExerciseOfDay: true,
        targetReps: 12,
        totalSets: 3,
        nickname: '小雨',
      );
      final body = text.replaceAll('[观察]', '').replaceAll('[需要回应]', '');
      expect(detector.check(body), isNull);
    });
  });

  test(
    'observations contain no English identifiers the coach could read out',
    () {
      final detector = LeakDetector();
      final stats = withTimes(SetStats()..addError('塌腕', 4), [
        1800,
        1800,
        1800,
        2520,
        2520,
        2520,
      ]);
      final text = builder.peak(
        setIndex: 2,
        repIndex: 7,
        targetReps: 12,
        stats: stats,
        recentUtterances: ['七'],
        currentError: '塌腕',
      );
      // 去掉合法的标记后，正文不能再命中状态名、标识符、JSON 等。
      final body = text.replaceAll('[观察]', '').replaceAll('[需要回应]', '');
      expect(detector.check(body), isNull);
    },
  );

  group('his history is there for her to use', () {
    const growth = '蝴蝶机夹胸：塌腕：4 组出现过，已经改好了';
    test('the set wrap-up carries it', () {
      final t = ObservationBuilder().setEnd(
        setIndex: 1,
        reps: 12,
        stats: SetStats(),
        growth: growth,
      );
      expect(t, contains(growth));
    });

    test('a rep with a problem carries it, so she can compare', () {
      final t = ObservationBuilder().peak(
        setIndex: 1,
        repIndex: 5,
        targetReps: 12,
        stats: SetStats(),
        recentUtterances: const [],
        currentError: '塌腕',
        growth: growth,
      );
      expect(t, contains(growth));
    });

    test('a clean rep mid-set does not repeat it every time', () {
      final t = ObservationBuilder().peak(
        setIndex: 1,
        repIndex: 5,
        targetReps: 12,
        stats: SetStats(),
        recentUtterances: const [],
        growth: growth,
      );
      expect(t, isNot(contains(growth)));
    });
  });

  test('farewell states the facts and asks for a short goodbye', () {
    final t = builder.farewell(exercises: 3, sets: 8, reps: 90, early: true);
    expect(t, contains('3个动作'));
    expect(t, contains('8组'));
    expect(t, contains('90次'));
    expect(t, contains('提前结束'));
    expect(t, contains('[需要回应]'));
    expect(
      builder.farewell(exercises: 1, sets: 1, reps: 1, early: false),
      isNot(contains('提前')),
    );
  });
}
