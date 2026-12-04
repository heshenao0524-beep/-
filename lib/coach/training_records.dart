import '../models/v1/training_report.dart';
import 'local_report_store.dart';
import 'training_journal.dart';

Future<List<TrainingReport>> deviceReports(
  String owner, {
  TrainingJournal? journal,
}) async {
  final rows = await (journal ?? TrainingJournal.instance).list(owner);
  return [
    ...rows.map(journalReport).nonNulls,
    ...await LocalReportStore(null, () => owner).list(),
  ];
}

List<TrainingReport> mergeTrainingReports(
  List<TrainingReport> device,
  List<TrainingReport> remote,
) {
  final ids = {
    for (final r in device.where((r) => r.setFacts.isNotEmpty)) r.id,
  };
  final clients = {for (final r in device) ?r.clientId};
  final remoteIds = {for (final r in remote) r.id};
  return [
    for (final r in device)
      if (r.setFacts.isNotEmpty ||
          !remoteIds.contains(r.id) ||
          remote.any(
            (s) => s.id == r.id && s.actions.isEmpty && r.actions.isNotEmpty,
          ))
        r,
    for (final r in remote)
      if (!ids.contains(r.id) &&
          !clients.contains(r.clientId) &&
          !device.any(
            (s) => s.id == r.id && r.actions.isEmpty && s.actions.isNotEmpty,
          ))
        r,
  ];
}
