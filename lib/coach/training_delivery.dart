import 'dart:math';

import '../api/v1/session_v1_api.dart';
import '../network/lina_api_client.dart';
import '../utils/lina_log.dart';
import 'training_journal.dart';

/// The persisted cursor advances only on a matching receipt. If a request
/// could already have committed, never replay it against an unknown protocol.
class TrainingDelivery {
  TrainingDelivery(this.journal, this.api, this.currentOwner);
  final TrainingJournal journal;
  final SessionV1Api api;
  final String Function() currentOwner;
  static final _flights = <(TrainingJournal, String, String), Future<void>>{};
  static final _dirty = <(TrainingJournal, String, String)>{};
  Future<void> drain(String owner, String id) {
    if (currentOwner() != owner || owner.isEmpty) return Future.value();
    final key = (journal, owner, id);
    _dirty.add(key);
    return _flights.putIfAbsent(key, () async {
      try {
        while (_dirty.remove(key) && currentOwner() == owner) {
          await _run(owner, id);
        }
      } finally {
        _dirty.remove(key);
        _flights.remove(key);
      }
    });
  }

  Future<void> _run(String owner, String id) async {
    while (owner == currentOwner()) {
      final r = await journal.read(owner, id);
      if (r['verified'] == true ||
          (r['retry_at'] ?? 0) > DateTime.now().millisecondsSinceEpoch) {
        return;
      }
      final remote = r['remote_session_id'] as String?;
      final events = journalEvents(r);
      final ack = r['ack'] as int;
      final report = r['report_id'] as String?;
      if (remote != null && ack == events.length && r['end_reason'] == null) {
        return;
      }
      Future<void> update(RecordJson patch) =>
          journal.edit(owner, id, (d) => d.addAll(patch));
      try {
        // An application restart can leave this marker even without an exception.
        if (r['in_flight'] == true && r['replay_safe'] != true) {
          if (owner != currentOwner()) return;
          if (!await api.supportsRecordReplay()) {
            throw const FormatException('no safe replay contract');
          }
          await update({'replay_safe': true});
        }
        if (report == null) await update({'in_flight': true});
        if (owner != currentOwner()) return;
        RecordJson patch;
        if (remote == null) {
          final data = await api.start(
            data: {
              'client_session_id': id,
              'record_protocol': 1,
              'started_at': r['started_at'],
              'actions': [for (final a in r['plan']) a['code']],
              'plan': r['plan'],
            },
          );
          final sid = data['session_id'];
          if (!_validId(sid) ||
              (data['client_session_id'] != null &&
                  data['client_session_id'] != id)) {
            throw const FormatException('start receipt');
          }
          patch = {
            'remote_session_id': sid,
            'replay_safe':
                data['record_protocol'] == 1 && data['client_session_id'] == id,
          };
        } else if (ack < events.length) {
          await api.sendEvent({
            ...events[ack],
            'session_id': remote,
            'client_session_id': id,
          });
          patch = {'ack': ack + 1};
        } else if (report == null) {
          final end = await api.end(
            data: {
              'session_id': remote,
              'client_session_id': id,
              'status': 'completed',
              'last_seq': ack,
              'end_reason': r['end_reason'],
              'ended_at': r['ended_at'],
            },
          );
          if (!_validId(end['report_id']) ||
              end['session_id'] != remote ||
              end['client_session_id'] != id ||
              end['status'] != 'completed' ||
              end['last_seq'] != ack) {
            throw const FormatException('end receipt');
          }
          patch = {'report_id': end['report_id']};
        } else {
          final receipt = await api.readRecordReport(report);
          final facts = committedSets(r);
          final summary = journalReport(r);
          if (receipt['session_id'] != remote ||
              receipt['client_session_id'] != id ||
              (receipt['report_id'] ?? receipt['id']) != report ||
              receipt['status'] != 'completed' ||
              DateTime.tryParse('${receipt['started_at']}') !=
                  DateTime.parse(r['started_at']) ||
              receipt['end_reason'] != r['end_reason'] ||
              receipt['last_seq'] != ack ||
              receipt['total_sets'] != facts.length ||
              receipt['total_reps'] != (summary?.totalReps ?? 0) ||
              !_matchesSets(receipt['set_facts'], facts)) {
            throw const FormatException('report mismatch');
          }
          patch = {'verified': true};
        }
        await update({
          ...patch,
          'in_flight': false,
          'retry_at': 0,
          'failures': 0,
          'last_failure': null,
        });
      } catch (e) {
        final count = min(10, (r['failures'] as int? ?? 0) + 1);
        final code = e is LiNaRequestException ? e.code : null;
        final reason =
            code?.toString() ??
            (e is FormatException ? 'contract' : 'transport');
        await update({
          'failures': count,
          'retry_at': DateTime.now()
              .add(Duration(seconds: min(3600, 15 * (1 << count))))
              .millisecondsSinceEpoch,
          'last_failure': reason,
        });
        linaLog('session', '训练记录待同步（$reason），已保留待传项');
        return;
      }
    }
  }

  static bool _validId(dynamic s) =>
      s is String && RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(s);
  static bool _matchesSets(dynamic remote, List<RecordJson> local) {
    if (!_contains(remote, local)) return false;
    for (var i = 0; i < local.length; i++) {
      // Extra labels on the server would change what the coach tells the user.
      if (!_contains(local[i]['errors'], remote[i]['errors'])) return false;
    }
    return true;
  }

  static bool _contains(dynamic actual, dynamic expected) {
    if (expected is Map) {
      return actual is Map &&
          expected.keys.every(
            (k) => actual.containsKey(k) && _contains(actual[k], expected[k]),
          );
    }
    if (expected is List) {
      return actual is List &&
          actual.length == expected.length &&
          List.generate(
            expected.length,
            (i) => i,
          ).every((i) => _contains(actual[i], expected[i]));
    }
    return actual == expected;
  }
}
