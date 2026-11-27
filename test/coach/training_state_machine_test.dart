import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_test/flutter_test.dart';

TrainingStateMachine at(TrainingState s) => TrainingStateMachine(initial: s);

void main() {
  group('form error gate', () {
    test('only inSet accepts form errors', () {
      for (final s in TrainingState.values) {
        expect(s.acceptsFormErrors, s == TrainingState.inSet, reason: '$s');
      }
    });
  });

  group('transitions', () {
    test('happy path through one set', () {
      final m = TrainingStateMachine();
      for (final s in [
        TrainingState.opening,
        TrainingState.ready,
        TrainingState.countdown,
        TrainingState.inSet,
        TrainingState.setEnd,
        TrainingState.review,
        TrainingState.countdown,
      ]) {
        m.go(s);
      }
      expect(m.state, TrainingState.countdown);
    });

    test('illegal transitions are rejected', () {
      expect(
        () => at(TrainingState.ready).go(TrainingState.inSet),
        throwsA(isA<IllegalTransition>()),
      );
      expect(at(TrainingState.review).tryGo(TrainingState.inSet), isFalse);
      expect(at(TrainingState.setEnd).tryGo(TrainingState.countdown), isFalse);
    });

    test('same state is not a transition', () {
      expect(at(TrainingState.inSet).canGo(TrainingState.inSet), isFalse);
    });
  });

  group('pause and resume', () {
    test('resume returns to the state before pause', () {
      for (final s in [
        TrainingState.ready,
        TrainingState.inSet,
        TrainingState.review,
      ]) {
        final m = at(s);
        expect(m.pause(), isTrue, reason: '$s');
        expect(m.state, TrainingState.paused);
        expect(m.beforePause, s);
        expect(m.resume(), isTrue);
        expect(m.state, s);
        expect(m.beforePause, isNull);
      }
    });

    test('paused cannot jump anywhere except back or closing', () {
      final m = at(TrainingState.inSet)..pause();
      expect(m.canGo(TrainingState.review), isFalse);
      expect(m.canGo(TrainingState.countdown), isFalse);
      expect(m.canGo(TrainingState.closing), isTrue);
    });

    test('cannot pause with no session', () {
      expect(at(TrainingState.noSession).pause(), isFalse);
    });
  });

  group('intents', () {
    test('safety is open in every state that has a session', () {
      for (final s in TrainingState.values) {
        expect(s.allows(UserIntent.safety), s.hasSession, reason: '$s');
      }
    });

    test('review only opens the agreed intents', () {
      const s = TrainingState.review;
      expect(s.allows(UserIntent.startSet), isTrue);
      expect(s.allows(UserIntent.reportWeight), isTrue);
      expect(s.allows(UserIntent.correctCount), isTrue);
      expect(s.allows(UserIntent.swapExercise), isTrue);
      expect(s.allows(UserIntent.finishTraining), isTrue);
      expect(s.allows(UserIntent.endSet), isFalse);
      expect(s.allows(UserIntent.startReview), isFalse);
    });

    test('paused only opens resume, finish and safety', () {
      const s = TrainingState.paused;
      expect(s.allows(UserIntent.resume), isTrue);
      expect(s.allows(UserIntent.finishTraining), isTrue);
      expect(s.allows(UserIntent.safety), isTrue);
      expect(s.allows(UserIntent.startSet), isFalse);
      expect(s.allows(UserIntent.reportWeight), isFalse);
    });

    test('coach stays quiet in review and paused', () {
      expect(TrainingState.review.coachMaySpeakUnprompted, isFalse);
      expect(TrainingState.paused.coachMaySpeakUnprompted, isFalse);
      expect(TrainingState.inSet.coachMaySpeakUnprompted, isTrue);
    });
  });

  test('listeners are notified', () {
    final m = TrainingStateMachine();
    final seen = <String>[];
    m.addListener((f, t) => seen.add('$f>$t'));
    m.go(TrainingState.opening);
    expect(seen, ['TrainingState.noSession>TrainingState.opening']);
  });
}
