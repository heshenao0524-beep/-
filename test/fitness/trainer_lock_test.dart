import 'package:flutter_lina/fitness/pose_frame.dart';
import 'package:flutter_test/flutter_test.dart';

PosePerson person({
  List<double> box = const [100, 80, 300, 400],
  double torsoX = 200,
  double shoulderWidth = 56,
  double confidence = .95,
}) {
  return PosePerson(box, [
    for (var i = 0; i < 17; i++)
      ...switch (i) {
        5 => [torsoX - shoulderWidth / 2, 155.0, confidence],
        6 => [torsoX + shoulderWidth / 2, 155.0, confidence],
        11 => [torsoX - shoulderWidth * .4, 285.0, confidence],
        12 => [torsoX + shoulderWidth * .4, 285.0, confidence],
        _ => [0.0, 0.0, 0.0],
      },
  ], .99);
}

PoseFrame frame(double time, List<PosePerson> people) =>
    PoseFrame(0, (time * 1e9).round(), time, 640, 480, people);

void main() {
  final trainee = person();

  test('a foreground torso cannot take over the live lock', () {
    final lock = TrainerLock(trainee, 0);
    final passer = person(box: const [80, 60, 340, 450], shoulderWidth: 104);
    expect(lock.match(frame(.08, [passer])), isNull);
    expect(lock.box, trainee.box);
    expect(lock.lost, isFalse, reason: 'the existing loss grace still applies');
    expect(
      lock.match(frame(.16, [trainee])),
      isNull,
      reason: 'one plausible frame must not resume SDK input',
    );
  });

  test('a single passer does not relock; the original needs 330 ms', () {
    final lock = TrainerLock(trainee, 0);
    final passer = person(box: const [320, 80, 520, 400], torsoX: 420);
    expect(lock.match(frame(.26, [passer])), isNull);
    expect(lock.lost, isTrue);
    expect(lock.reacquire(frame(.26, [passer])), isNull);
    expect(lock.reacquire(frame(.46, [passer])), isNull);
    expect(lock.box, trainee.box);

    expect(lock.reacquire(frame(.60, [trainee])), isNull);
    expect(lock.reacquire(frame(.80, [trainee])), isNull);
    expect(lock.lost, isTrue);
    expect(lock.reacquire(frame(.93, [trainee])), same(trainee));
    expect(lock.lost, isFalse);
    expect(lock.match(frame(1.00, [trainee])), same(trainee));
  });

  test('a missing or ambiguous frame resets recovery confirmation', () {
    final lock = TrainerLock(trainee, 0);
    final lookalike = person(torsoX: 205);
    expect(lock.match(frame(.26, [])), isNull);
    expect(lock.reacquire(frame(.35, [trainee])), isNull);
    expect(lock.reacquire(frame(.50, [trainee, lookalike])), isNull);
    expect(lock.reacquire(frame(.65, [trainee])), isNull);
    expect(lock.reacquire(frame(.82, [trainee])), isNull);
    expect(lock.reacquire(frame(.97, [])), isNull);
    expect(lock.reacquire(frame(1.00, [trainee])), isNull);
    expect(lock.reacquire(frame(1.15, [trainee])), isNull);
    expect(lock.reacquire(frame(1.33, [trainee])), same(trainee));
  });

  test('a long detection gap is not proof of a stable return', () {
    final lock = TrainerLock(trainee, 0);
    expect(lock.match(frame(.26, [])), isNull);
    expect(lock.reacquire(frame(.35, [trainee])), isNull);
    expect(lock.reacquire(frame(.45, [trainee])), isNull);
    expect(lock.reacquire(frame(.90, [trainee])), isNull);
    expect(lock.reacquire(frame(1.05, [trainee])), isNull);
    expect(lock.reacquire(frame(1.23, [trainee])), same(trainee));
  });

  test('an abrupt growth in both box dimensions is not a normal match', () {
    final lock = TrainerLock(trainee, 0);
    final passer = person(box: const [73, 35, 327, 445]);
    expect(lock.match(frame(.08, [passer])), isNull);
    expect(lock.box, trainee.box);
  });

  test('recovery must see the torso, not just an overlapping box', () {
    final lock = TrainerLock(trainee, 0);
    final unclear = person(confidence: .1);
    expect(lock.match(frame(.26, [])), isNull);
    for (final time in [.30, .48, .66, .84]) {
      expect(lock.reacquire(frame(time, [unclear])), isNull);
    }
    expect(lock.lost, isTrue);
  });

  test('a separate bystander does not interrupt visible trainer', () {
    final lock = TrainerLock(trainee, 0);
    final passer = person(box: const [320, 0, 620, 470], torsoX: 470);
    expect(lock.match(frame(.08, [passer, trainee])), same(trainee));
    expect(lock.match(frame(.16, [trainee, passer])), same(trainee));
    expect(lock.lost, isFalse);
  });
}
