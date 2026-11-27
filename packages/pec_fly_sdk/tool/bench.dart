// Measure per-frame compute latency (p50/p95/p99) and process memory for the SDK over a replay fixture.
// Pure Dart; reports Dart VM RSS (ProcessInfo). This is an x64 desktop AOT/JIT measurement and does NOT
// predict Android arm64 AOT on a phone — label it as such in any report.
//
// Run:  dart run tool/bench.dart <input.jsonl> [warmup_repeats]
//   or: dart compile exe tool/bench.dart -o bench.exe && bench.exe <input.jsonl>
import 'dart:convert';
import 'dart:io';
import 'package:pec_fly_sdk/pec_fly_sdk.dart';

void main(List<String> args) {
  if (args.isEmpty) {
    throw ArgumentError('Usage: bench.dart <input.jsonl> [repeats]');
  }
  final repeats = args.length > 1 ? int.parse(args[1]) : 50;
  final lines = File(args[0]).readAsLinesSync().where((l) => l.trim().isNotEmpty).toList();

  // Parse once; replay the frame stream many times to gather a latency distribution.
  final records = lines.map((l) => jsonDecode(l) as Map<String, dynamic>).toList();
  final sessionRec = records.firstWhere((r) => r['type'] == 'session');
  final frames = records
      .where((r) => r['type'] == 'frame')
      .map((r) => Map<String, dynamic>.from(r['input'] as Map))
      .toList();

  final microsPerFrame = <int>[];
  final rssBefore = ProcessInfo.currentRss;
  var peakRss = rssBefore;
  final sw = Stopwatch();
  for (var rep = 0; rep < repeats; rep++) {
    final session = PecFlySession.createSession(
      Map<String, dynamic>.from(sessionRec['config'] as Map),
      view: sessionRec['view'] as String? ?? 'front',
    );
    for (final frame in frames) {
      sw.reset();
      sw.start();
      session.update(frame);
      sw.stop();
      microsPerFrame.add(sw.elapsedMicroseconds);
    }
    session.finish('right_censored');
    final rss = ProcessInfo.currentRss;
    if (rss > peakRss) peakRss = rss;
  }

  microsPerFrame.sort();
  double pct(double p) =>
      microsPerFrame[(microsPerFrame.length * p).clamp(0, microsPerFrame.length - 1).toInt()] / 1000.0;
  final report = {
    'input': args[0],
    'frames_per_replay': frames.length,
    'replays': repeats,
    'frames_timed': microsPerFrame.length,
    'latency_ms': {
      'p50': pct(0.50),
      'p95': pct(0.95),
      'p99': pct(0.99),
      'max': microsPerFrame.last / 1000.0,
    },
    'process_rss_mb': {
      'before': (rssBefore / (1024 * 1024)),
      'peak_after_replays': (peakRss / (1024 * 1024)),
      'delta': ((peakRss - rssBefore) / (1024 * 1024)),
    },
    'note': 'Desktop Dart measurement (not Android arm64 AOT). Latency is per update() call; RSS is '
        'whole-process working set including the Dart runtime, not the SDK object graph alone.',
  };
  stdout.writeln(const JsonEncoder.withIndent('  ').convert(report));
}
