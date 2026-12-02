import 'package:flutter_lina/voice/realtime/live_playout_timing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('early burst, discontinuity or missing timestamps cannot trim playback', () {
    final t = LivePlayoutTiming();
    for (var i = 0; i < 5; i++) { t.observe(100 + i, 160 * i, 160 * i + 160); }
    expect(t.atLiveEdge, false);
    t.observe(920, 800, 960); expect(t.atLiveEdge, true);
    t.observe(1300, 5000, 5160); expect(t.atLiveEdge, false);
    t.observe(1440, null, null); expect(t.atLiveEdge, false);
  });
  test('actual synthetic wire trace: absorb the late packet, not an extra wait on every turn', () {
    final timing = LivePlayoutTiming();
    // Arrival, media start, media end in ms. Same stream; no audio content.
    for (final p in [(1302, 0, 80), (1326, 80, 240), (1330, 240, 400), (1701, 400, 560)]) {
      timing.observe(p.$1, p.$2, p.$3);
    }
    final lead = timing.leadMs;
    expect(lead, 120);
    int starvation(int cushion) {
      var tail = 1757 + cushion, missing = 0;
      for (final t in [1757, 1803, 2174, 2226]) {
        if (tail < t) {
          missing += t - tail;
          tail = t;
        }
        tail += 160;
      }
      return missing;
    }
    expect(starvation(0), 97);
    expect(starvation(lead), 0);
    for (var i = 0; i < 12; i++) {
      timing.observe(1861 + i * 160, 560 + i * 160, 720 + i * 160);
    }
    expect(timing.leadMs, 0);
    timing.observe(5000, 6000, 6160); // discontinuity is not jitter
    expect(timing.leadMs, 0);
  });
}
