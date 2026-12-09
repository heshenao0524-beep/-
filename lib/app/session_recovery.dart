import 'dart:async';

import 'package:flutter/material.dart';

import '../coach/training_journal.dart';
import '../models/exercise.dart';
import '../coach/session_plan.dart';
import '../coach/session_snapshot_store.dart';
import '../coach/session_sync.dart';
import '../pages/session/session_page.dart';
import 'app_session.dart';
import 'modal.dart';
import 'training_activity.dart';

/// Only a journal with the original exercise models can be safely resumed.
Future<void> promptSessionRecovery(BuildContext context) async {
  if (TrainingActivity.inProgress.value) return;
  final AppSession session;
  try {
    session = AppSessionScope.of(context);
  } catch (_) {
    return;
  }
  final owner = session.id;
  if (owner.isEmpty || _prompted.contains(owner)) return;
  bool valid() =>
      context.mounted &&
      AppSession.current?.id == owner &&
      !TrainingActivity.inProgress.value;
  final journal = TrainingJournal.instance;
  try {
    final rows = await journal.list(owner);
    if (!valid()) return;
    final row = rows
        .where(
          (r) =>
              r['end_reason'] == null &&
              (snapshotHasProgress(journalSnapshot(r)) ||
                  committedSets(r).isNotEmpty),
        )
        .firstOrNull;
    if (row == null) {
      final legacy = await SessionSnapshotStore.instance.load(owner);
      if (context.mounted &&
          valid() &&
          recoverableSnapshot(legacy) &&
          snapshotHasProgress(legacy!)) {
        _prompted.add(owner);
        Modal.of(context).msg('旧版训练缺少原始计划，不能可靠续练。未改动旧记录');
      }
      return;
    }
    final plan = [for (final p in row['plan']) PlannedExercise.fromRecord(p)];
    final models = [for (final m in row['models']) Exercise.fromJson(m)];
    final snapshot = journalSnapshot(row);
    if (plan.length != models.length ||
        snapshot.currentActionIndex < 0 ||
        snapshot.currentActionIndex >= plan.length ||
        snapshot.currentSet < 1 ||
        snapshot.currentSet > plan[snapshot.currentActionIndex].sets) {
      throw const FormatException('invalid recovery');
    }
    if (!context.mounted || !valid()) return;
    _prompted.add(owner);
    final resume = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('是否恢复上次训练？'),
        content: Text(
          '${plan[snapshot.currentActionIndex].name} · 第${snapshot.currentSet}组，恢复原场训练。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('放弃'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('恢复'),
          ),
        ],
      ),
    );
    if (!context.mounted || !valid() || resume == null) return;
    if (!resume) {
      await journal.edit(
        owner,
        row['client_session_id'],
        (r) => r.addAll({
          'end_reason': 'abandoned',
          'ended_at': DateTime.now().toUtc().toIso8601String(),
          'snapshot': {...snapshot.toJson(), 'status': 'completed'},
        }),
      );
      unawaited(SessionSync.retryPending());
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SessionPage(
          restored: row,
          videoArchiveId: row['video_archive'],
          exercises: plan,
          exerciseModels: models,
          nickname: session.name,
        ),
      ),
    );
  } catch (_) {
    if (context.mounted && valid()) Modal.of(context).msg('上次训练暂时无法读取，原记录未清除');
  }
}

final _prompted = <String>{};
