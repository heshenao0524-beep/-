import 'package:flutter_lina/voice/realtime/latency_log.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('p90 uses nearest rank', () {
    final log = LatencyLog();
    for (var i = 1; i <= 10; i++) {
      log.start(i, 'count', t0: 0).t4 = i * 100;
    }
    expect(log.percentile(90), 900);
    expect(log.percentile(50), 500);
  });

  test('no data gives null', () {
    expect(LatencyLog().percentile(90), isNull);
  });

  test('silent rate ignores expired and cancelled', () {
    final log = LatencyLog();
    log.start(1, 'count', t0: 0).t4 = 800;
    log.start(2, 'count', t0: 0); // 没开口
    log.start(3, 'count', t0: 0).expired = true;
    log.start(4, 'count', t0: 0).cancelled = true;
    expect(log.silentRate, closeTo(0.5, 1e-9));
    expect(log.expiredRate, closeTo(0.25, 1e-9));
  });
}
