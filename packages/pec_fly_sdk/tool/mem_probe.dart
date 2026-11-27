// Probe steady-state memory of ONE long continuous session to confirm the per-frame caches are bounded
// (the history deque is maxlen 4096). Feeds a synthetic open/close cycle indefinitely and samples RSS at
// intervals; a flat tail = bounded. Desktop Dart only; not an Android arm64 figure.
//
// Run: dart compile exe tool/mem_probe.dart -o mem_probe.exe && mem_probe.exe <input_session.jsonl> <frames>
import 'dart:convert';
import 'dart:io';
import 'package:pec_fly_sdk/pec_fly_sdk.dart';

void main(List<String> args) {
  final src = args.isNotEmpty ? args[0] : 'MISSING';
  final target = args.length > 1 ? int.parse(args[1]) : 40000;
  final records = File(src)
      .readAsLinesSync()
      .where((l) => l.trim().isNotEmpty)
      .map((l) => jsonDecode(l) as Map<String, dynamic>)
      .toList();
  final sessionRec = records.firstWhere((r) => r['type'] == 'session');
  final frames = records
      .where((r) => r['type'] == 'frame')
      .map((r) => Map<String, dynamic>.from(r['input'] as Map))
      .toList();
  if (frames.isEmpty) throw StateError('no frames in $src');

  final session = PecFlySession.createSession(
    Map<String, dynamic>.from(sessionRec['config'] as Map),
    view: sessionRec['view'] as String? ?? 'front',
  );
  // Replay the fixture frames in a loop with a continuously increasing timestamp so the session treats it
  // as one unbroken set and the history deque fills to its bound.
  final lastT = (frames.last['timestamp_sec'] as num).toDouble();
  final dt = frames.length > 1
      ? ((frames[1]['timestamp_sec'] as num) - (frames[0]['timestamp_sec'] as num)).toDouble()
      : 1 / 30;
  final samples = <Map<String, Object>>[];
  var fi = 0;
  var tOffset = 0.0;
  for (var n = 0; n < target; n++) {
    final base = frames[n % frames.length];
    final frame = Map<String, dynamic>.from(base);
    frame['frame_index'] = fi;
    frame['timestamp_sec'] = tOffset + (base['timestamp_sec'] as num).toDouble();
    if ((n + 1) % frames.length == 0) tOffset += lastT + dt;
    try {
      session.update(frame);
    } on ArgumentError {
      // Non-increasing timestamp at a loop seam: nudge and continue.
      tOffset += lastT + dt;
      frame['timestamp_sec'] = tOffset + (base['timestamp_sec'] as num).toDouble();
      session.update(frame);
    }
    fi++;
    if (n % 5000 == 0 || n == target - 1) {
      samples.add({'frames_processed': n + 1, 'rss_mb': ProcessInfo.currentRss / (1024 * 1024)});
    }
  }
  stdout.writeln(const JsonEncoder.withIndent('  ').convert({
    'source': src,
    'frames_processed': target,
    'rss_samples': samples,
    'bounded_claim': 'history deque maxlen=4096; RSS tail should flatten once filled',
    'note': 'Desktop Dart single-process RSS; not Android arm64.',
  }));
}
