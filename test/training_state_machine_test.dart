import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';

void main() {
  group('转移表：合法转移', () {
    // 遍历转移表，逐条验证 go/tryGo 均放行且落到目标状态。
    for (final entry in allowedTransitions.entries) {
      for (final to in entry.value) {
        test('${entry.key.name} -> ${to.name}', () {
          final m = TrainingStateMachine(initial: entry.key);
          expect(m.canGo(to), isTrue);
          expect(m.tryGo(to), isTrue);
          expect(m.state, to);

          final m2 = TrainingStateMachine(initial: entry.key);
          m2.go(to);
          expect(m2.state, to);
        });
      }
    }
  });

  group('转移表：表外转移一律拒绝', () {
    for (final from in TrainingState.values) {
      for (final to in TrainingState.values) {
        final legal = allowedTransitions[from]?.contains(to) ?? false;
        if (legal) continue;
        test('${from.name} -> ${to.name} 拒绝', () {
          final m = TrainingStateMachine(initial: from);
          expect(m.canGo(to), isFalse);
          expect(m.tryGo(to), isFalse);
          expect(m.state, from, reason: '拒绝后状态不得变化');
          expect(() => m.go(to), throwsA(isA<IllegalTransition>()));
          expect(m.state, from, reason: '抛异常后状态不得变化');
        });
      }
    }
  });

  group('自转移拒绝', () {
    for (final s in TrainingState.values) {
      test('${s.name} -> ${s.name} 拒绝', () {
        final m = TrainingStateMachine(initial: s);
        expect(m.canGo(s), isFalse);
        expect(m.tryGo(s), isFalse);
        expect(() => m.go(s), throwsA(isA<IllegalTransition>()));
      });
    }
  });

  group('pause / resume 工具映射', () {
    test('guiding 时 pause -> forcedPause', () {
      final m = TrainingStateMachine(initial: TrainingState.guiding);
      expect(m.pause(), isTrue);
      expect(m.state, TrainingState.forcedPause);
    });

    test('forcedPause 时 resume -> guiding', () {
      final m = TrainingStateMachine(initial: TrainingState.forcedPause);
      expect(m.resume(), isTrue);
      expect(m.state, TrainingState.guiding);
    });

    test('pause/resume 往返', () {
      final m = TrainingStateMachine(initial: TrainingState.guiding);
      expect(m.pause(), isTrue);
      expect(m.resume(), isTrue);
      expect(m.state, TrainingState.guiding);
    });

    test('非 guiding 状态 pause 全部失败', () {
      for (final s in TrainingState.values) {
        if (s == TrainingState.guiding) continue;
        final m = TrainingStateMachine(initial: s);
        expect(m.pause(), isFalse, reason: '${s.name} 不应允许 pause');
        expect(m.state, s);
      }
    });

    test('非 forcedPause 状态 resume 全部失败', () {
      for (final s in TrainingState.values) {
        if (s == TrainingState.forcedPause) continue;
        final m = TrainingStateMachine(initial: s);
        expect(m.resume(), isFalse, reason: '${s.name} 不应允许 resume');
        expect(m.state, s);
      }
    });
  });

  group('监听器', () {
    test('合法转移通知 from/to', () {
      final m = TrainingStateMachine();
      final seen = <String>[];
      void cb(TrainingState from, TrainingState to) =>
          seen.add('${from.name}->${to.name}');
      m.addListener(cb);
      m.go(TrainingState.prepareCameraGuide);
      m.go(TrainingState.prepareReadyCheck);
      expect(seen, [
        'prepareDemo->prepareCameraGuide',
        'prepareCameraGuide->prepareReadyCheck',
      ]);
      m.removeListener(cb);
      m.go(TrainingState.prepareCountdown);
      expect(seen.length, 2, reason: '移除后不再收到通知');
    });

    test('非法转移不通知', () {
      final m = TrainingStateMachine();
      var count = 0;
      m.addListener((_, _) => count++);
      expect(m.tryGo(TrainingState.guiding), isFalse);
      expect(count, 0);
    });
  });

  group('语义规则', () {
    test('仅 guiding 接受动作错误 / 允许检测', () {
      for (final s in TrainingState.values) {
        expect(s.acceptsFormErrors, s == TrainingState.guiding);
        expect(s.detectionAllowed, s == TrainingState.guiding);
      }
    });

    test('resting/forcedPause/completed 教练不主动开口', () {
      for (final s in TrainingState.values) {
        final silent =
            s == TrainingState.resting ||
            s == TrainingState.forcedPause ||
            s == TrainingState.completed;
        expect(s.coachMaySpeakUnprompted, !silent);
        expect(s.hasSession, s != TrainingState.completed);
      }
    });
  });

  test('completed 是终态：任何转移都被拒绝', () {
    final m = TrainingStateMachine(initial: TrainingState.completed);
    for (final to in TrainingState.values) {
      expect(m.tryGo(to), isFalse);
    }
    expect(m.state, TrainingState.completed);
  });
}