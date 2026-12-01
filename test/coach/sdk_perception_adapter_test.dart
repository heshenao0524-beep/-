import 'package:flutter_lina/coach/perception_event.dart';
import 'package:flutter_lina/coach/sdk_perception_adapter.dart';
import 'package:flutter_lina/voice/realtime/leak_detector.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> frame({
  String phase = 'PUSHING',
  bool valid = true,
  String? reason,
  int completed = 0,
  List<Map<String, dynamic>> events = const [],
}) => {
  'row': {'valid': valid, 'phase': phase, 'reason': ?reason},
  'completed_reps': completed,
  'events': events,
};

SdkPerceptionAdapter newAdapter() =>
    SdkPerceptionAdapter(effortPhase: 'PUSHING', returnPhase: 'RETURNING');

List<RepPhaseEvent> reps(List<PerceptionEvent> e) =>
    e.whereType<RepPhaseEvent>().toList();

void main() {
  test('peak fires when effort phase turns into return phase', () {
    final a = newAdapter();
    final out = <PerceptionEvent>[
      ...a.onFrame(frame(phase: 'PUSHING'), 1000),
      ...a.onFrame(frame(phase: 'PUSHING'), 1500),
      ...a.onFrame(frame(phase: 'RETURNING'), 2000),
    ];
    final peaks = reps(out).where((e) => e.phase == RepPhase.peak).toList();
    expect(peaks, hasLength(1));
    expect(peaks.single.repIndex, 1);
    expect(peaks.single.concentricMs, 1000);
    expect(peaks.single.t, 2000);
  });

  test('peak comes before the SDK confirms the completed rep', () {
    final a = newAdapter();
    a.onFrame(frame(phase: 'PUSHING'), 0);
    final atPeak = a.onFrame(frame(phase: 'RETURNING'), 1000);
    expect(reps(atPeak).map((e) => e.phase), contains(RepPhase.peak));
    final later = a.onFrame(frame(phase: 'RETURNING', completed: 1), 2500);
    // 完成时只补 end，不重复发顶点。
    expect(reps(later).map((e) => e.phase), [RepPhase.end]);
  });

  test('three reps give peaks 1, 2, 3 in order', () {
    final a = newAdapter();
    final peaks = <int>[];
    var t = 0;
    for (var i = 0; i < 3; i++) {
      for (final p in ['PUSHING', 'RETURNING']) {
        t += 800;
        // SDK 在回位做完后确认这一次（completed_reps 加一）。
        final out = a.onFrame(frame(phase: p, completed: i), t);
        for (final e in reps(out)) {
          if (e.phase == RepPhase.peak) peaks.add(e.repIndex);
        }
      }
      t += 300;
      a.onFrame(frame(phase: 'RETURNING', completed: i + 1), t);
    }
    expect(peaks, [1, 2, 3]);
  });

  test('a phase that flips back and forth inside one rep is one peak', () {
    // 真机：屏幕 12 次时教练报到 17。一次动作里相位来回翻、或者 SDK 不认的半次，
    // 都不能多报一个数。上一次没被确认，就不报新的。
    final a = newAdapter();
    final peaks = <int>[];
    var t = 0;
    void flip(String p, int completed) {
      t += 200;
      for (final e in reps(
        a.onFrame(frame(phase: p, completed: completed), t),
      )) {
        if (e.phase == RepPhase.peak) peaks.add(e.repIndex);
      }
    }

    flip('PUSHING', 0);
    flip('RETURNING', 0); // 第 1 次到顶点
    flip('PUSHING', 0); // 抖了一下
    flip('RETURNING', 0);
    flip('PUSHING', 0);
    flip('RETURNING', 0);
    expect(peaks, [1], reason: 'SDK 还没确认第 1 次，后面的翻转不算新的一次');
    flip('RETURNING', 1); // 确认第 1 次
    flip('PUSHING', 1);
    flip('RETURNING', 1);
    expect(peaks, [1, 2]);
  });

  test('a rep the SDK confirms without a clean flip still gets its peak', () {
    // 第 2 次的翻转被压掉了（上一次还没确认），确认的时候补上，不会漏报。
    final a = newAdapter();
    final peaks = <int>[];
    var t = 0;
    void f(String p, int completed) {
      t += 300;
      for (final e in reps(
        a.onFrame(frame(phase: p, completed: completed), t),
      )) {
        if (e.phase == RepPhase.peak) peaks.add(e.repIndex);
      }
    }

    f('PUSHING', 0);
    f('RETURNING', 0); // 第 1 次顶点
    f('PUSHING', 0);
    f('RETURNING', 0); // 第 2 次的翻转来得比第 1 次的确认早：压掉
    f('RETURNING', 2); // SDK 一次确认了两次
    expect(peaks, [1, 2]);
  });

  test('missing phase labels fall back to peak at completion', () {
    final a = newAdapter();
    final out = a.onFrame(frame(phase: 'UNKNOWN', completed: 1), 3000);
    expect(reps(out).map((e) => e.phase), [RepPhase.peak, RepPhase.end]);
    expect(reps(out).first.repIndex, 1);
  });

  test('invalid rows never create reps', () {
    final a = newAdapter();
    a.onFrame(frame(phase: 'PUSHING'), 0);
    final out = a.onFrame(frame(phase: 'RETURNING', valid: false), 500);
    expect(reps(out), isEmpty);
  });

  test('final corrections become Chinese form errors, once per rep', () {
    final a = newAdapter();
    final ev = {
      'feedback_stage': 'final',
      'rep_id': 4,
      'completed_rep_corrections': {'elbow_rise': '手肘再放低一点'},
    };
    final first = a.onFrame(frame(events: [ev]), 100);
    final again = a.onFrame(frame(events: [ev]), 200);
    final errors = first.whereType<FormErrorEvent>().toList();
    expect(errors, hasLength(1));
    expect(errors.single.errorType, '手肘抬高');
    expect(errors.single.repIndex, 4);
    expect(again.whereType<FormErrorEvent>(), isEmpty);
  });

  test('non-final events are ignored', () {
    final a = newAdapter();
    final out = a.onFrame(
      frame(
        events: [
          {
            'feedback_stage': 'in_progress',
            'rep_id': 1,
            'completed_rep_corrections': {'tempo': 'x'},
          },
        ],
      ),
      0,
    );
    expect(out.whereType<FormErrorEvent>(), isEmpty);
  });

  test('error labels never look like system content', () {
    final detector = LeakDetector();
    for (final id in [
      'bilateral_sync',
      'tempo',
      'shoulder_tilt',
      'shoulder_shrug',
      'open_range',
      'close_range',
      'elbow_rise',
      'something_new',
    ]) {
      expect(
        detector.check(SdkPerceptionAdapter.errorLabel(id)),
        isNull,
        reason: id,
      );
    }
    expect(SdkPerceptionAdapter.errorLabel('something_new'), '动作不到位');
  });

  group('person lost', () {
    test('five seconds without a person fires once, then recovery', () {
      final a = newAdapter();
      final out = <PerceptionEvent>[];
      for (var t = 0; t <= 6000; t += 500) {
        out.addAll(a.onFrame(frame(valid: false, reason: 'no_person'), t));
      }
      final lost = out.whereType<PersonEvent>().toList();
      expect(lost, hasLength(1));
      expect(lost.single.present, isFalse);
      expect(lost.single.t, 5000);

      final back = a.onFrame(frame(), 7000).whereType<PersonEvent>().toList();
      expect(back.single.present, isTrue);
    });

    test('short gaps and other invalid reasons do not fire', () {
      final a = newAdapter();
      final out = <PerceptionEvent>[
        ...a.onFrame(frame(valid: false, reason: 'no_person'), 0),
        ...a.onFrame(frame(valid: false, reason: 'no_person'), 3000),
        ...a.onFrame(frame(), 3500),
        ...a.onFrame(
          frame(valid: false, reason: 'insufficient_observation'),
          4000,
        ),
        ...a.onFrame(
          frame(valid: false, reason: 'insufficient_observation'),
          20000,
        ),
      ];
      expect(out.whereType<PersonEvent>(), isEmpty);
    });
  });

  group('actions without phase labels in their config', () {
    // 真机：首页“开始 AI 指导”第一个动作是蝴蝶机夹胸，配置里没有 phase_labels，
    // 教练整段不启用，显示不在线。SDK 自己有默认值，按它来。
    test('pec fly (open-close-open) uses CLOSING / OPENING', () {
      final a = SdkPerceptionAdapter.fromAction({
        'rep_cycle': 'open_close_open',
      });
      expect(a?.effortPhase, 'CLOSING');
      expect(a?.returnPhase, 'OPENING');
    });

    test('push-type cycles use PUSHING / RETURNING', () {
      final a = SdkPerceptionAdapter.fromAction({
        'rep_cycle': 'return_effort_return',
      });
      expect(a?.effortPhase, 'PUSHING');
      expect(a?.returnPhase, 'RETURNING');
    });

    test('explicit labels still win', () {
      final a = SdkPerceptionAdapter.fromAction({
        'rep_cycle': 'open_close_open',
        'features': {
          'phase_labels': ['RAISING', 'LOWERING'],
        },
      });
      expect(a?.effortPhase, 'RAISING');
    });

    test('nothing to go on: still unsupported', () {
      expect(SdkPerceptionAdapter.fromAction({'x': 1}), isNull);
    });
  });

  test('fromAction reads phase labels from nested config', () {
    final a = SdkPerceptionAdapter.fromAction({
      'features': {
        'phase_labels': ['RAISING', 'LOWERING'],
      },
    });
    expect(a?.effortPhase, 'RAISING');
    expect(a?.returnPhase, 'LOWERING');
    expect(SdkPerceptionAdapter.fromAction({'x': 1}), isNull);
  });

  group('continuing a set and pausing', () {
    test('rep numbers continue from where the set was stopped', () {
      final a = newAdapter()..reset(startFrom: 9);
      a.onFrame(frame(phase: 'PUSHING'), 0);
      final out = a.onFrame(frame(phase: 'RETURNING'), 800);
      expect(reps(out).single.repIndex, 10);
    });

    test('completion and errors also carry the offset', () {
      final a = newAdapter()..reset(startFrom: 9);
      final out = a.onFrame(
        frame(
          completed: 1,
          events: [
            {
              'feedback_stage': 'final',
              'rep_id': 1,
              'completed_rep_corrections': {'elbow_rise': 'x'},
            },
          ],
        ),
        500,
      );
      expect(reps(out).map((e) => '${e.phase.name}${e.repIndex}'), [
        'start10',
        'peak10',
        'end10',
      ]);
      expect(out.whereType<FormErrorEvent>().single.repIndex, 10);
    });

    test('after a pause the first frame only realigns, nothing is counted', () {
      final a = newAdapter();
      a.onFrame(frame(phase: 'PUSHING'), 0);
      a.onFrame(frame(phase: 'RETURNING'), 800); // 第 1 次顶点
      a.resync();
      // 暂停期间识别器把没做完的动作结束并计入，completed 变成 2。
      final first = a.onFrame(frame(phase: 'PUSHING', completed: 2), 9000);
      expect(first, isEmpty, reason: '恢复后的第一帧只对齐');
      // 之后新做的一次，从第 3 次算起。
      a.onFrame(frame(phase: 'PUSHING', completed: 2), 9500);
      final peak = a.onFrame(frame(phase: 'RETURNING', completed: 2), 10300);
      expect(reps(peak).single.repIndex, 3);
    });

    test('resync drops a half-finished rep so it cannot produce a peak', () {
      final a = newAdapter();
      a.onFrame(frame(phase: 'PUSHING'), 0);
      a.resync();
      final out = a.onFrame(frame(phase: 'RETURNING'), 500);
      expect(reps(out), isEmpty);
    });

    test('reset clears a pending resync', () {
      final a = newAdapter()..resync();
      a.reset();
      a.onFrame(frame(phase: 'PUSHING'), 0);
      final out = a.onFrame(frame(phase: 'RETURNING'), 800);
      expect(reps(out).single.repIndex, 1);
    });
  });

  test('reset clears counting', () {
    final a = newAdapter();
    a.onFrame(frame(phase: 'PUSHING'), 0);
    a.onFrame(frame(phase: 'RETURNING'), 500);
    a.reset();
    a.onFrame(frame(phase: 'PUSHING'), 1000);
    final out = a.onFrame(frame(phase: 'RETURNING'), 1500);
    expect(reps(out).single.repIndex, 1);
  });

  group('every correction the SDK produces reaches the coach', () {
    Map<String, dynamic> live(
      String code, {
      int repId = 3,
      Object? side,
      String message = '',
      String? eventId,
    }) => {
      'code': code,
      'repId': repId,
      'side': side,
      'message': message,
      'eventId': eventId ?? '$repId:$code:$side:$message',
    };

    Map<String, dynamic> withErrors(List<Map<String, dynamic>> errors) => {
      ...frame(),
      'errors': errors,
    };

    List<FormErrorEvent> formErrors(List<PerceptionEvent> e) =>
        e.whereType<FormErrorEvent>().toList();

    test('a live error is passed on before the rep finishes', () {
      final a = newAdapter();
      final out = a.onFrame(
        withErrors([live('shoulder_shrug', message: '请放松肩膀，避免耸肩')]),
        100,
      );
      final e = formErrors(out).single;
      expect(e.errorType, '耸肩');
      expect(e.repIndex, 3);
    });

    test('规则自带的中文提示和严重程度一起带给教练', () {
      final a = newAdapter();
      final out = a.onFrame(
        withErrors([
          {...live('open_over', message: '打开幅度别过大，两臂与肩成一线即可'), 'severity': 'high'},
        ]),
        100,
      );
      final e = formErrors(out).single;
      expect(e.cue, '打开幅度别过大，两臂与肩成一线即可');
      expect(e.severity, 'high');
    });

    test('英文标识符当提示不进观察（教练可能念出来）', () {
      final a = newAdapter();
      final out = a.onFrame(
        withErrors([live('open_over', message: 'open_over_limit exceeded')]),
        100,
      );
      expect(formErrors(out).single.cue, isNull);
    });

    test('同一次动作左右两边各有一个问题是两条，不合并成一条', () {
      final a = newAdapter();
      final out = a.onFrame(
        withErrors([
          live('shoulder_shrug', side: 'left', message: '左肩别耸'),
          live('shoulder_shrug', side: 'right', message: '右肩别耸'),
        ]),
        100,
      );
      expect(formErrors(out), hasLength(2));
      expect(formErrors(out).map((e) => e.side), containsAll(['left', 'right']));
    });

    test('the same live error repeated every frame is only reported once', () {
      final a = newAdapter();
      final f = withErrors([live('elbow_flexion_compensation', message: 'x')]);
      var n = 0;
      for (var t = 0; t < 10; t++) {
        n += formErrors(a.onFrame(f, t * 33)).length;
      }
      expect(n, 1);
    });

    test(
      'a live error and the end-of-rep summary of the same thing count once',
      () {
        final a = newAdapter();
        final first = a.onFrame(
          withErrors([live('shoulder_tilt', repId: 2, message: 'x')]),
          100,
        );
        final summary = a.onFrame(
          frame(
            events: [
              {
                'feedback_stage': 'final',
                'rep_id': 2,
                'completed_rep_corrections': {'shoulder_tilt': '双肩不平'},
              },
            ],
          ),
          900,
        );
        expect(formErrors(first), hasLength(1));
        expect(formErrors(summary), isEmpty);
      },
    );

    test('the same error on the next rep is reported again', () {
      final a = newAdapter();
      final r1 = a.onFrame(
        withErrors([live('shoulder_shrug', repId: 1, message: 'x')]),
        100,
      );
      final r2 = a.onFrame(
        withErrors([live('shoulder_shrug', repId: 2, message: 'x')]),
        900,
      );
      expect(formErrors(r1).single.repIndex, 1);
      expect(formErrors(r2).single.repIndex, 2);
    });

    test('the pre-start posture prompt is not a form error', () {
      final a = newAdapter();
      final out = a.onFrame(
        withErrors([
          {
            'code': 'setup',
            'message': '请先坐正后再开始',
            'eventId': 'setup',
            'side': null,
            'phase': 'SEEK',
          },
          // 万一以后 SDK 给它带上动作编号，也不能当成动作错误。
          {'code': 'setup', 'repId': 1, 'message': '请先坐正后再开始'},
        ]),
        0,
      );
      expect(formErrors(out), isEmpty);
    });

    test('malformed live errors never crash the frame', () {
      final a = newAdapter();
      expect(
        () => a.onFrame({
          ...frame(),
          'errors': [
            null,
            'x',
            {'code': 5},
            {'code': 'tempo'},
            {'code': 'tempo', 'repId': 'a'},
          ],
        }, 0),
        returnsNormally,
      );
      expect(
        () => a.onFrame({...frame(), 'errors': 'oops'}, 1),
        returnsNormally,
      );
    });

    test('live error rep numbers carry the continue-set offset', () {
      final a = newAdapter()..reset(startFrom: 9);
      final out = a.onFrame(
        withErrors([live('tempo', repId: 1, message: 'x')]),
        0,
      );
      expect(formErrors(out).single.repIndex, 10);
    });

    test('reset forgets what was reported, so a new set reports again', () {
      final a = newAdapter();
      final f = withErrors([live('tempo', repId: 1, message: 'x')]);
      expect(formErrors(a.onFrame(f, 0)), hasLength(1));
      a.reset();
      expect(formErrors(a.onFrame(f, 100)), hasLength(1));
    });

    test('the side comes from the SDK side, or from the rule text', () {
      final a = newAdapter();
      final out = a.onFrame(
        withErrors([
          live('push_short', repId: 1, side: 'left', message: '左手再往上推高一点'),
          live('raise_short', repId: 1, side: null, message: '右手再抬高一点'),
          live('elbow_rise', repId: 1, side: null, message: '手肘别抬太高'),
          live('open_over', repId: 1, side: 'high', message: '左右两侧都过大'),
        ]),
        0,
      );
      final byType = {for (final e in formErrors(out)) e.errorType: e.side};
      expect(byType['没推到位'], 'left');
      expect(byType['没抬到位'], 'right', reason: 'SDK 没给侧时取提示文字里的“右”');
      expect(byType['手肘抬高'], isNull);
      expect(byType['打开过大'], isNull, reason: '提示里左右都有，不分侧；high 不是左右');
    });

    test('the end-of-rep summary also carries the side', () {
      final a = newAdapter();
      final out = a.onFrame(
        frame(
          events: [
            {
              'feedback_stage': 'final',
              'rep_id': 1,
              'completed_rep_corrections': {'raise_short': '右手再抬高一点，抬到与肩同高'},
            },
          ],
        ),
        0,
      );
      expect(formErrors(out).single.side, 'right');
    });

    // 各动作规则文件里出现过的全部规则 id，及其应该说的中文。
    // 来自 assets/fitness/rules/*.rules.json，不是从适配器表里抄的。
    const expected = {
      'return_range': '回位不到位',
      'torso_lateral_motion': '身体左右晃',
      'elbow_trajectory': '手肘轨迹不对',
      'raise_short': '没抬到位',
      'raise_over': '抬得过高',
      'front_raise': '手臂往前举了',
      'open_over': '打开过大',
      'press_short': '没推到位',
      'lower_too_deep': '放得太低',
      'elbow_back': '手肘往后送',
      'bilateral_sync': '双手不同步',
      'tempo': '节奏太快',
      'shoulder_tilt': '双肩不平',
      'shoulder_shrug': '耸肩',
      'shrug_ratio': '耸肩',
      'open_range': '打开幅度不够',
      'close_range': '夹紧不够',
      'elbow_height_open': '手肘高度不对',
      'elbow_flexion_compensation': '手肘弯太多',
      'push_short': '没推到位',
      'elbow_rise': '手肘抬高',
    };

    for (final entry in expected.entries) {
      test('rule ${entry.key} is named in Chinese, not a generic fallback', () {
        expect(SdkPerceptionAdapter.errorLabel(entry.key), entry.value);
      });
    }

    test('no rule label can be mistaken for system content', () {
      final detector = LeakDetector();
      for (final id in expected.keys) {
        expect(
          detector.check(SdkPerceptionAdapter.errorLabel(id)),
          isNull,
          reason: id,
        );
      }
    });
  });

  group('wrist (dorsiflexion) errors', () {
    test('a right wrist alert becomes a right-side form error', () {
      final a = newAdapter();
      final e = a.wristError(500, repId: 2, right: true)!;
      expect(e.errorType, '塌腕');
      expect(e.side, 'right');
      expect(e.repIndex, 2);
    });

    test('both wrists means no side, none means nothing', () {
      final a = newAdapter();
      expect(a.wristError(0, repId: 1, left: true, right: true)!.side, isNull);
      expect(a.wristError(0, repId: 2, left: false, right: false), isNull);
      expect(a.wristError(0, repId: 3), isNull);
    });

    test('the same rep is reported once, the next rep again', () {
      final a = newAdapter();
      expect(a.wristError(0, repId: 1, left: true), isNotNull);
      expect(a.wristError(10, repId: 1, left: true), isNull);
      expect(a.wristError(20, repId: 2, left: true), isNotNull);
    });

    test('rep numbers carry the continue-set offset', () {
      final a = newAdapter()..reset(startFrom: 9);
      expect(a.wristError(0, repId: 1, left: true)!.repIndex, 10);
    });
  });

  group('he corrects the count', () {
    // 真实的 SDK：顶点在相位翻转时到，completed_reps 稍后才确认这一次。
    late SdkPerceptionAdapter a;
    var t = 0;
    var completed = 0;

    setUp(() {
      a = newAdapter();
      t = 0;
      completed = 0;
    });

    /// 做到顶点（还没被 SDK 确认）。返回这一次的顶点编号。
    int peak() {
      var index = -1;
      for (final p in ['PUSHING', 'RETURNING']) {
        t += 800;
        final out = a.onFrame(frame(phase: p, completed: completed), t);
        for (final e in reps(out)) {
          if (e.phase == RepPhase.peak) index = e.repIndex;
        }
      }
      return index;
    }

    /// SDK 确认这一次做完了。返回屏幕会显示的次数（也就是 completed_reps）。
    int confirm() {
      t += 400;
      completed++;
      a.onFrame(frame(phase: 'RETURNING', completed: completed), t);
      return completed;
    }

    test('after a rep is confirmed, the next peak is his number plus one', () {
      expect(peak(), 1);
      confirm();
      expect(peak(), 2);
      confirm();
      expect(peak(), 3);
      confirm();
      a.correctCountTo(2); // 他说只做了 2 次，屏幕改成 2
      expect(peak(), 3, reason: '下一次就是他的第 3 次');
    });

    test('with a rep in flight, the coach and the screen still agree', () {
      // 屏幕数 completed_reps。教练数顶点。改的那一刻第 4 次已经到顶点、还没确认。
      for (var i = 0; i < 3; i++) {
        peak();
        confirm();
      }
      expect(peak(), 4, reason: '第 4 次到顶点，还没确认');
      a.correctCountTo(2); // 屏幕：2
      var screen = 2;
      // 第 4 次确认：屏幕数到 3，教练的下一次顶点要是第 4 次。
      screen += 1;
      confirm();
      expect(screen, 3);
      expect(peak(), screen + 1, reason: '屏幕 3 之后，下一次是第 4 次');
      confirm();
      screen += 1;
      expect(peak(), screen + 1);
    });

    test('raising the count works the same way', () {
      peak();
      confirm();
      a.correctCountTo(7);
      expect(peak(), 8);
    });

    test('late errors for reps from before the correction are ignored', () {
      for (var i = 0; i < 5; i++) {
        peak();
        confirm();
      }
      a.correctCountTo(3);
      // 第 5 次的纠错迟到了（腕部模型要等一会儿）：不能记到新编号的第 3 次上。
      expect(a.wristError(t, repId: 5, left: true), isNull);
      // 改之后做的第 6 次不受影响。
      expect(a.wristError(t, repId: 6, left: true)?.repIndex, 4);
    });

    test('reset forgets the correction', () {
      peak();
      confirm();
      a.correctCountTo(1);
      a.reset();
      expect(a.wristError(t, repId: 1, left: true)?.repIndex, 1);
    });
  });

  group('SDK rep_id is not the number of reps done', () {
    // SDK（typed_evaluator.dart _emit）：rep_id 每发一次非预览事件就加一，
    // left_censored 也加；completed_reps 只在 complete_* 时加。
    // 第一次动作是半截的（left_censored）之后，rep_id 永远比 completed_reps 大一。
    Map<String, dynamic> sdkEvent(
      int repId,
      int completed,
      String status, {
      Map<String, String>? corrections,
    }) => {
      'feedback_stage': 'final',
      'rep_id': repId,
      'completed_reps': completed,
      'status': status,
      'completed_rep_corrections': ?corrections,
    };

    late SdkPerceptionAdapter a;
    var t = 0;

    setUp(() {
      a = newAdapter();
      t = 0;
      // 开头一次半截动作：SDK 发 left_censored，不计数。
      a.onFrame(
        frame(phase: 'RETURNING', events: [sdkEvent(1, 0, 'left_censored')]),
        t,
      );
    });

    List<PerceptionEvent> step(
      String phase, {
      int completed = 0,
      List<Map<String, dynamic>> events = const [],
      List<Map<String, dynamic>> errors = const [],
      int dt = 500,
    }) {
      t += dt;
      return a.onFrame({
        ...frame(phase: phase, completed: completed, events: events),
        'errors': errors,
      }, t);
    }

    test('a final error lands on the rep that was counted, not the next', () {
      step('PUSHING');
      final atPeak = step('RETURNING');
      final peak = reps(atPeak).singleWhere((e) => e.phase == RepPhase.peak);
      final out = step(
        'RETURNING',
        completed: 1,
        events: [
          sdkEvent(
            2,
            1,
            'complete_reversal_confirmed',
            corrections: {'elbow_rise': '手肘再放低一点'},
          ),
        ],
      );
      final err = out.whereType<FormErrorEvent>().single;
      expect(peak.repIndex, 1);
      expect(err.repIndex, peak.repIndex, reason: '错误和顶点要在同一套编号里');
    });

    test('a live error for the rep in progress uses the same numbers', () {
      step('PUSHING');
      // 进行中的这一次 SDK 叫 rep 2（rep 1 是被删掉的半截），屏幕上是第 1 次。
      final out = step(
        'PUSHING',
        errors: [
          {'code': 'shoulder_shrug', 'repId': 2, 'side': null, 'message': 'x'},
        ],
      );
      expect(out.whereType<FormErrorEvent>().single.repIndex, 1);
    });

    test('a live error is not repeated when the final summary arrives', () {
      step('PUSHING');
      final live = step(
        'PUSHING',
        errors: [
          {'code': 'elbow_rise', 'repId': 2, 'side': null, 'message': 'x'},
        ],
      );
      step('RETURNING');
      final fin = step(
        'RETURNING',
        completed: 1,
        events: [
          sdkEvent(
            2,
            1,
            'complete_reversal_confirmed',
            corrections: {'elbow_rise': '手肘再放低一点'},
          ),
        ],
      );
      expect(live.whereType<FormErrorEvent>(), hasLength(1));
      expect(fin.whereType<FormErrorEvent>(), isEmpty);
    });

    test('the censored rep itself never produces an error', () {
      final out = step(
        'RETURNING',
        errors: [
          {'code': 'return_range', 'repId': 1, 'side': null, 'message': 'x'},
        ],
      );
      expect(out.whereType<FormErrorEvent>(), isEmpty);
    });

    test('a wrist alert carries the SDK rep_id and lands on the same rep', () {
      step('PUSHING');
      step('RETURNING');
      step(
        'RETURNING',
        completed: 1,
        events: [sdkEvent(2, 1, 'complete_reversal_confirmed')],
      );
      expect(a.wristError(t, repId: 2, left: true)?.repIndex, 1);
    });

    test('numbers stay aligned for later reps and after a correction', () {
      for (var i = 1; i <= 3; i++) {
        step('PUSHING', completed: i - 1);
        step('RETURNING', completed: i - 1);
        final out = step(
          'RETURNING',
          completed: i,
          events: [
            sdkEvent(
              i + 1,
              i,
              'complete_reversal_confirmed',
              corrections: {'tempo': 'x'},
            ),
          ],
        );
        expect(out.whereType<FormErrorEvent>().single.repIndex, i);
      }
      a.correctCountTo(2);
      // 迟到的第 3 次（SDK rep_id 4）属于改之前，不能记到新编号上。
      expect(a.wristError(t, repId: 4, left: true), isNull);
    });
  });

  group('the confirmed attempt supplies the time', () {
    test(
      'a rejected first attempt keeps the peak, the counted one the time',
      () {
        final a = newAdapter();
        final out = <PerceptionEvent>[];
        void f(String p, int at, {int completed = 0}) =>
            out.addAll(a.onFrame(frame(phase: p, completed: completed), at));
        f('PUSHING', 0);
        f('RETURNING', 800); // 被 SDK 拒绝的尝试：发力 0.8 秒
        f('PUSHING', 1000);
        f('RETURNING', 3500); // 后来被认下的这一次：发力 2.5 秒
        f('RETURNING', 3900, completed: 1);
        final peaks = reps(out).where((e) => e.phase == RepPhase.peak).toList();
        final ends = reps(out).where((e) => e.phase == RepPhase.end).toList();
        expect(peaks.map((e) => e.repIndex), [1], reason: '一次只报一个顶点');
        expect(peaks.single.concentricMs, 800);
        expect(ends.single.repIndex, 1);
        expect(ends.single.concentricMs, 2500);
      },
    );

    test('a clean rep carries the same time on both events', () {
      final a = newAdapter();
      final out = <PerceptionEvent>[
        ...a.onFrame(frame(phase: 'PUSHING'), 0),
        ...a.onFrame(frame(phase: 'RETURNING'), 1200),
        ...a.onFrame(frame(phase: 'RETURNING', completed: 1), 1600),
      ];
      final r = reps(out);
      expect(r.firstWhere((e) => e.phase == RepPhase.peak).concentricMs, 1200);
      expect(r.firstWhere((e) => e.phase == RepPhase.end).concentricMs, 1200);
    });

    test('a time is used once, the next end without a flip has none', () {
      final a = newAdapter();
      a.onFrame(frame(phase: 'PUSHING'), 0);
      a.onFrame(frame(phase: 'RETURNING'), 1000);
      a.onFrame(frame(phase: 'RETURNING', completed: 1), 1200);
      // 第 2 次：相位标签缺失，只有计数。
      final out = a.onFrame(frame(phase: 'UNKNOWN', completed: 2), 5000);
      final end = reps(out).singleWhere((e) => e.phase == RepPhase.end);
      expect(end.repIndex, 2);
      expect(end.concentricMs, isNull);
    });
  });

  group('a rep number is never given twice', () {
    test('a peak announced before a pause is not announced again', () {
      final a = newAdapter();
      final out = <PerceptionEvent>[];
      out.addAll(a.onFrame(frame(phase: 'PUSHING'), 0));
      out.addAll(a.onFrame(frame(phase: 'RETURNING'), 1000)); // 第 1 次顶点
      a.resync(); // 暂停：这一次还没被 SDK 确认
      out.addAll(a.onFrame(frame(phase: 'PUSHING'), 5000)); // 恢复，对齐
      out.addAll(a.onFrame(frame(phase: 'PUSHING'), 5200));
      out.addAll(a.onFrame(frame(phase: 'RETURNING'), 6200));
      // SDK 后来确认了这一次。
      out.addAll(a.onFrame(frame(phase: 'RETURNING', completed: 1), 6600));
      final peaks = reps(out).where((e) => e.phase == RepPhase.peak);
      expect(peaks.map((e) => e.repIndex), [1]);
      expect(
        reps(out).where((e) => e.phase == RepPhase.end).map((e) => e.repIndex),
        [1],
      );
    });

    test('a confirmation that arrives late does not announce it again', () {
      final a = newAdapter();
      final out = <PerceptionEvent>[];
      out.addAll(a.onFrame(frame(phase: 'PUSHING'), 0));
      out.addAll(a.onFrame(frame(phase: 'RETURNING'), 1000));
      a.resync();
      out.addAll(a.onFrame(frame(phase: 'RETURNING'), 3000)); // 只对齐，基线 0
      out.addAll(a.onFrame(frame(phase: 'RETURNING', completed: 1), 3300));
      final peaks = reps(out).where((e) => e.phase == RepPhase.peak);
      expect(peaks.map((e) => e.repIndex), [1]);
    });
  });

  group('resync clears timing state', () {
    test('half-finished rep before pause does not leak concentric time', () {
      final a = newAdapter();
      a.onFrame(frame(phase: 'PUSHING'), 0);
      a.onFrame(frame(phase: 'RETURNING'), 1000); // 翻转记下 1000ms，SDK 还没确认
      a.resync();
      a.onFrame(frame(phase: 'RETURNING'), 60000); // 恢复后的第一帧只对齐
      a.onFrame(frame(phase: 'PUSHING'), 61000);
      // 恢复后 SDK 确认了一次（没有新的翻转）：不能带上暂停前的 1000ms。
      final out = a.onFrame(frame(phase: 'PUSHING', completed: 1), 61500);
      final end = reps(out).firstWhere((e) => e.phase == RepPhase.end);
      expect(end.concentricMs, isNull);
    });

    test('invalid timer before pause does not trigger person lost', () {
      final a = newAdapter();
      a.onFrame(frame(valid: false, reason: 'no_person'), 0);
      a.resync();
      a.onFrame(frame(), 100000); // 对齐帧
      final out = a.onFrame(frame(valid: false, reason: 'no_person'), 100100);
      expect(out.whereType<PersonEvent>(), isEmpty);
    });
  });
}
