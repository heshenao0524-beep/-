import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_lina/voice/realtime/pcm_player_sink.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeEngine implements PcmEngine {
  final log = <String>[];
  Completer<void>? gate;

  @override
  Future<void> setup({required int sampleRate, required int channels}) async {
    log.add('setup:$sampleRate:$channels');
  }

  @override
  Future<void> feed(Uint8List pcm16) async {
    final g = gate;
    if (g != null) await g.future;
    log.add('feed:${pcm16.length}');
  }

  @override
  Future<void> reset() async => log.add('reset');

  @override
  Future<void> release() async => log.add('release');
}

Uint8List bytes(int n) => Uint8List(n);

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 10));

void main() {
  test('first write sets up 24k mono, then feeds in order', () async {
    final engine = FakeEngine();
    final sink = PcmPlayerSink(engine: engine);
    sink.write(bytes(4));
    sink.write(bytes(8));
    await settle();
    expect(engine.log, ['setup:24000:1', 'feed:4', 'feed:8']);
  });

  test('empty writes are ignored', () async {
    final engine = FakeEngine();
    final sink = PcmPlayerSink(engine: engine);
    sink.write(bytes(0));
    await settle();
    expect(engine.log, isEmpty);
  });

  test('flush drops audio that was queued but not yet fed', () async {
    final engine = FakeEngine()..gate = Completer<void>();
    final sink = PcmPlayerSink(engine: engine);
    sink.write(bytes(4)); // 卡在 feed 里
    sink.write(bytes(8)); // 排队中
    await settle();
    await sink.flush();
    engine.gate!.complete();
    await settle();
    expect(engine.log, isNot(contains('feed:8')));
    expect(engine.log, contains('reset'));
  });

  test(
    'audio written after flush plays and re-initialises the engine',
    () async {
      final engine = FakeEngine();
      final sink = PcmPlayerSink(engine: engine);
      sink.write(bytes(4));
      await settle();
      await sink.flush();
      sink.write(bytes(6));
      await settle();
      expect(engine.log, [
        'setup:24000:1',
        'feed:4',
        'reset',
        'setup:24000:1',
        'feed:6',
      ]);
    },
  );

  test('engine failure does not throw and next write retries setup', () async {
    final engine = _FailOnceEngine();
    final sink = PcmPlayerSink(engine: engine);
    sink.write(bytes(4));
    await settle();
    sink.write(bytes(6));
    await settle();
    expect(engine.log.where((e) => e.startsWith('setup')), hasLength(2));
    expect(engine.log, contains('feed:6'));
  });
}

class _FailOnceEngine extends FakeEngine {
  bool failed = false;

  @override
  Future<void> setup({required int sampleRate, required int channels}) async {
    log.add('setup:$sampleRate:$channels');
    if (!failed) {
      failed = true;
      throw StateError('boom');
    }
  }
}
