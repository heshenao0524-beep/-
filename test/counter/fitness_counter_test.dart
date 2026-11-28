import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_lina/fitness/fitness_action.dart';
import 'package:flutter_lina/fitness/fitness_worker.dart';

Map<String, dynamic> config() => {
  'action': jsonDecode(
    File('assets/fitness/actions/pec_fly_handle.json').readAsStringSync(),
  ),
  'profile': jsonDecode(
    File(
      'assets/fitness/profiles/pec_fly/front_session_scale.json',
    ).readAsStringSync(),
  ),
  'rules': jsonDecode(
    File('assets/fitness/rules/pec_fly_handle.rules.json').readAsStringSync(),
  ),
};

Map<String, dynamic> frame(int index, double gap, {bool visible = true}) {
  final x = List<double>.filled(17, 640);
  final y = List<double>.filled(17, 250);
  x[5] = 720;
  x[6] = 560;
  y[5] = y[6] = 300;
  x[7] = 800;
  x[8] = 480;
  y[7] = y[8] = 350;
  x[9] = 640 + gap * 80;
  x[10] = 640 - gap * 80;
  y[9] = y[10] = 360;
  x[11] = 680;
  x[12] = 600;
  y[11] = y[12] = 500;
  return {
    'frame_index': index,
    'timestamp_sec': index / 30,
    'image_shape': [720, 1280],
    'people': [
      {
        'track_id': 1,
        'confidence': .99,
        'box': {'x1': 250, 'y1': 200, 'x2': 1030, 'y2': 700},
        'keypoints': {
          'x': x,
          'y': y,
          'visible': List<double>.filled(17, visible ? .99 : .1),
        },
      },
    ],
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'worker exit rejects all pending commands rather than hanging',
    () async {
      final worker = await FitnessWorker.start(
        config(),
        entryPoint: _exitOnCommand,
      );
      addTearDown(worker.dispose);
      final exits = [
        worker.command('frame', frame(0, 4)),
        worker.command('finish', {'reason': 'user_stop'}),
      ];
      await Future.wait([
        for (final reply in exits)
          expectLater(
            reply.timeout(const Duration(seconds: 2)),
            throwsA(isA<StateError>()),
          ),
      ]);
    },
  );

  test('frame command times out when the worker never replies', () async {
    final worker = await FitnessWorker.start(
      config(),
      entryPoint: _silentAfterInit,
    );
    addTearDown(worker.dispose);
    await expectLater(
      worker.command(
        'frame',
        frame(0, 4),
        timeout: const Duration(milliseconds: 100),
      ),
      throwsA(isA<TimeoutException>()),
    );
    // 超时只让这一个请求失败，worker 本身没有被关掉。
    await expectLater(
      worker.command(
        'frame',
        frame(1, 4),
        timeout: const Duration(milliseconds: 100),
      ),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('frame commands default to the short timeout', () {
    expect(FitnessWorker.timeoutFor('frame'), FitnessWorker.frameTimeout);
    expect(FitnessWorker.timeoutFor('initialize'), FitnessWorker.longTimeout);
    expect(FitnessWorker.timeoutFor('finish'), FitnessWorker.longTimeout);
  });

  test(
    'worker crash before handshake fails startup with the remote error',
    () async {
      await expectLater(
        FitnessWorker.start(
          config(),
          entryPoint: _crashAtStartup,
        ).timeout(const Duration(seconds: 2)),
        throwsA(
          isA<RemoteError>().having(
            (error) => error.toString(),
            'message',
            contains('startup failure'),
          ),
        ),
      );
    },
  );
  test(
    'all bundled actions initialize update and finish in the existing worker',
    () async {
      for (final id in [
        'pec_fly_handle',
        'seated_chest_press',
        'flat_chest_press',
        'incline_chest_press',
        'dumbbell_lateral_raise',
        'seated_shoulder_press',
        'rear_delt_fly',
      ]) {
        final action = await FitnessAction.load(id, assetOnly: true);
        final worker = await FitnessWorker.start(action.toMessage());
        try {
          final result = await worker.command('frame', frame(0, 4));
          expect(result['completed_reps'], 0);
          expect(result['active_rules'], isA<Map>());
          final end = await worker.command('finish', {
            'reason': 'right_censored',
          });
          expect(end['completed_reps'], 0);
        } finally {
          worker.dispose();
        }
      }
    },
  );

  // 旧角度计数器已被 SDK 替代，回归覆盖页面实际调用的 worker 链路。
  test(
    'SDK worker counts a full open-close-open cycle, not a partial movement',
    () async {
      final worker = await FitnessWorker.start(config());
      addTearDown(worker.dispose);
      Map<String, dynamic>? result;
      for (var i = 0; i < 126; i++) {
        final t = i / 30;
        final gap = t < 1.2
            ? 4.0
            : t < 2.2
            ? 4 - 3 * (t - 1.2)
            : t < 3.2
            ? 1 + 3 * (t - 2.2)
            : 4.0;
        result = await worker.command('frame', frame(i, gap));
        if (t < 2.2) expect(result['completed_reps'], 0);
      }
      expect(result!['completed_reps'], 1);
      final summary = await worker.command('finish', {'reason': 'user_stop'});
      expect(summary, isNotEmpty);
    },
  );

  test('SDK worker does not count unobservable movement', () async {
    final worker = await FitnessWorker.start(config());
    addTearDown(worker.dispose);
    for (var i = 0; i < 126; i++) {
      final result = await worker.command(
        'frame',
        frame(i, i.isEven ? 1 : 4, visible: false),
      );
      expect(result['completed_reps'], 0);
      expect(result['row']['valid'], isFalse);
    }
  });
}

void _exitOnCommand(SendPort output) {
  final input = ReceivePort();
  output.send(input.sendPort);
  input.listen((raw) {
    final request = raw as Map;
    if (request['type'] != 'initialize') Isolate.exit();
    output.send({
      'id': request['id'],
      'data': {'ready': true},
    });
  });
}

void _silentAfterInit(SendPort output) {
  final input = ReceivePort();
  output.send(input.sendPort);
  input.listen((raw) {
    final request = raw as Map;
    if (request['type'] != 'initialize') return;
    output.send({
      'id': request['id'],
      'data': {'ready': true},
    });
  });
}

void _crashAtStartup(SendPort _) => throw StateError('startup failure');
