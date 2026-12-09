import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/diagnostics/fixture_playout.dart';

void main() {
  test(
    'delayed output counts only queued PCM, not gaps or flushed tails',
    () async {
      var now = 0;
      final sink = FixturePlayout(() => now, outputLagMs: 200)..begin();
      final voice = Uint8List(4800)..[1] = 64;
      sink.write(voice);
      expect(sink.snapshot.queuedMs, 100);
      expect(sink.snapshot.playedMs, 0);
      expect(sink.queuedPeak, 16384);
      now = 250;
      sink.write(voice);
      expect(sink.snapshot.queuedMs, 150);
      await sink.flush();
      expect(sink.snapshot.flushedMs, 150);
      expect(sink.snapshot.playedMs, 50);
      expect(sink.queuedPeak, 0);
      now = 500;
      sink.write(Uint8List(480));
      expect(sink.snapshot.queuedMs, 10);
      expect(sink.queuedPeak, 0);
    },
  );
  test(
    'fixture distinguishes queued, played and discarded PCM from idle time',
    () async {
      var now = 300;
      final sink = FixturePlayout(() => now);
      final packet = Uint8List(160 * 48);
      sink.write(packet); // The set has not started.
      expect(sink.snapshot.submittedMs, 0);
      sink.begin();
      now += 900;
      sink.write(packet);
      now += 40;
      sink.write(packet);
      expect(sink.snapshot, (
        submittedMs: 320,
        queuedMs: 280,
        playedMs: 40,
        flushedMs: 0,
      ));
      await sink.flush();
      expect(sink.snapshot, (
        submittedMs: 320,
        queuedMs: 0,
        playedMs: 40,
        flushedMs: 280,
      ));
      await sink.flush();
      now += 500;
      sink.write(packet);
      now += 200;
      expect(sink.snapshot, (
        submittedMs: 480,
        queuedMs: 0,
        playedMs: 200,
        flushedMs: 280,
      ));
    },
  );
}
