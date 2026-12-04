import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path_provider/path_provider.dart';

import '../models/v1/session_snapshot.dart';
import '../models/v1/training_report.dart';
import 'session_plan.dart';

typedef RecordJson = Map<String, dynamic>;

String newTrainingId() {
  final random = Random.secure();
  return 'local-${List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
}

/// One private atomic document per account and execution. The serial section is
/// only local I/O: never hold it across a network request or a model turn.
class TrainingJournal {
  TrainingJournal({Future<Directory> Function()? root})
    : _root = root ?? getApplicationSupportDirectory;
  static final instance = TrainingJournal();
  final Future<Directory> Function() _root;
  Future<void> _tail = Future.value();
  Future<T> _serial<T>(Future<T> Function() work) {
    final f = _tail.then((_) => work());
    _tail = f.then<void>((_) {}, onError: (Object _) {});
    return f;
  }

  Future<Directory> _dir(String owner) async {
    if (owner.isEmpty) throw ArgumentError('empty owner');
    return Directory(
      '${(await _root()).path}/lumi-training-v1/${base64Url.encode(utf8.encode(owner))}',
    );
  }

  Future<File> _file(String owner, String id) async {
    if (!RegExp(r'^local-[0-9a-f]{32}$').hasMatch(id)) {
      throw ArgumentError('invalid training id');
    }
    return File('${(await _dir(owner)).path}/$id.json');
  }

  Future<void> edit(
    String owner,
    String id,
    void Function(RecordJson) apply, {
    bool create = false,
  }) => _serial(() async {
    final f = await _file(owner, id);
    final exists = await f.exists();
    if (create == exists) {
      throw StateError(create ? 'duplicate training' : 'missing training');
    }
    final r = create
        ? <String, dynamic>{}
        : jsonDecode(await f.readAsString()) as RecordJson;
    apply(r);
    if (create) await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(r), flush: true);
    await tmp.rename(f.path);
  });
  Future<RecordJson> read(String owner, String id) => _serial(
    () async =>
        jsonDecode(await (await _file(owner, id)).readAsString()) as RecordJson,
  );
  Future<List<RecordJson>> list(String owner) => _serial(() async {
    if (owner.isEmpty) return [];
    final dir = await _dir(owner);
    if (!await dir.exists()) return [];
    final rows = <RecordJson>[];
    await for (final f in dir.list()) {
      if (f is File && f.path.endsWith('.json')) {
        rows.add(jsonDecode(await f.readAsString()) as RecordJson);
      }
    }
    return rows..sort(
      (a, b) =>
          (b['started_at'] as String).compareTo(a['started_at'] as String),
    );
  });
}

List<RecordJson> journalEvents(RecordJson row) =>
    (row['events'] as List).cast<RecordJson>();
List<RecordJson> committedSets(RecordJson row) {
  final events = journalEvents(row);
  return [
    for (final set in events.where((e) => e['type'] == 'set_committed'))
      {
        ...set,
        'disputed': {
          ...(set['disputed'] as List).cast<String>(),
          for (final e in events)
            if (e['type'] == 'error_disputed' &&
                e['action_index'] == set['action_index'] &&
                e['set'] == set['set'] &&
                e['attempt'] == set['attempt'])
              e['error'] as String,
        }.toList(),
      },
  ];
}

SessionSnapshot journalSnapshot(RecordJson row) =>
    SessionSnapshot.fromJson(row['snapshot'] as RecordJson);

/// Same projection for the record page and the coach. Never infer identity
/// from the date, exercise code, or a video archive.
TrainingReport? journalReport(RecordJson r) {
  if (r['end_reason'] == null) return null;
  final sets = committedSets(r);
  if (sets.isEmpty) return null;
  final plan = (r['plan'] as List).cast<RecordJson>();
  final actions = <ReportActionSummary>[];
  for (var i = 0; i < plan.length; i++) {
    final rows = sets
        .where((e) => e['action_index'] == i)
        .map(SetResult.fromRecord)
        .toList();
    if (rows.isEmpty) continue;
    actions.add(
      ReportActionSummary(
        code: plan[i]['code'],
        name: plan[i]['name'],
        sets: rows.length,
        reps: rows.fold(0, (n, s) => n + s.reps),
        errors: rows.fold(0, (n, s) => n + s.repsWithErrors),
      ),
    );
  }
  return TrainingReport(
    id: r['report_id'] ?? r['client_session_id'],
    clientId: r['client_session_id'],
    remoteSessionId: r['remote_session_id'],
    fromJournal: true,
    verified: r['verified'] == true,
    endReason: r['end_reason'],
    setFacts: sets,
    localVideoArchiveId: r['video_archive'],
    date: r['started_at'],
    actions: actions,
    totalSets: sets.length,
    totalReps: actions.fold(0, (n, a) => n + a.reps),
    errorCount: actions.fold(0, (n, a) => n + a.errors),
  );
}
