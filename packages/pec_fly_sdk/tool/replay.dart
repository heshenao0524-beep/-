// Standalone replay driver for the SDK (pure Dart, no Flutter).
// Run from packages/pec_fly_sdk/: dart tool/replay.dart input.jsonl output.jsonl
import 'dart:convert';
import 'dart:io';
import 'package:pec_fly_sdk/pec_fly_sdk.dart';

Future<void> main(List<String> args) async {
  if (args.length != 2) {
    throw ArgumentError('Usage: replay.dart input.jsonl output.jsonl');
  }
  PecFlySession? session;
  final sink = File(args[1]).openWrite();
  try {
    await for (final line in File(args[0])
        .openRead()
        .transform(utf8.decoder)
        .transform(const LineSplitter())) {
      if (line.trim().isEmpty) continue;
      final record = jsonDecode(line) as Map<String, dynamic>;
      Map<String, dynamic>? output;
      switch (record['type']) {
        case 'session':
          session = PecFlySession.createSession(
            Map<String, dynamic>.from(record['config'] as Map),
            view: record['view'] as String,
          );
        case 'frame':
          final result = session!.update(
            Map<String, dynamic>.from(record['input'] as Map),
          );
          result.remove('errors');
          output = {'type': 'frame', 'result': result};
        case 'captureReference':
          output = {
            'type': 'captureReference',
            'result': session!.captureReference(),
          };
        case 'finish':
          output = {
            'type': 'finish',
            'result': session!.finish(record['reason'] as String),
          };
        default:
          continue;
      }
      if (output != null) sink.writeln(jsonEncode(output));
    }
  } finally {
    await sink.close();
  }
}
