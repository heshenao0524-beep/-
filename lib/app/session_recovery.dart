import 'dart:async';

import 'package:flutter/material.dart';

import '../api/business/plan_template_api.dart';
import '../api/business/schedule_api.dart';
import '../api/v1/plan_v1_api.dart';
import '../api/v1/session_v1_api.dart';
import '../coach/session_loader.dart';
import '../coach/session_plan.dart';
import '../coach/session_snapshot_store.dart';
import '../coach/session_sync.dart';
import '../models/plan_template.dart';
import '../models/v1/session_snapshot.dart';
import '../models/v1/today_plan.dart';
import '../pages/session/session_page.dart';
import 'app_session.dart';
import 'modal.dart';
import 'training_activity.dart';

/// App 被杀后恢复（工程文档 §4.3 / §8）：登录进主界面时检查本地快照 +
/// `GET /session/recover`，有未完成会话就询问“是否恢复上次训练”。
///
/// 恢复粒度：动作级——从快照的 currentActionIndex 接着做。
/// 缺口：SessionPage 现有构造参数不支持注入起始组号 / 次数，
/// 组内进度（currentSet / currentRep）暂无法恢复到页面，恢复后从该动作
/// 第 1 组重新开始；快照里的组 / 次数字段仍完整上报，供后端对账。
Future<void> promptSessionRecovery(BuildContext context) async {
  if (_prompted || TrainingActivity.inProgress.value) return;
  final AppSession session;
  try {
    session = AppSessionScope.of(context);
  } catch (_) {
    return; // 没有登录会话（预览 / 测试）：不恢复。
  }
  final userId = session.id;
  if (userId.isEmpty) return;

  // 本地快照优先（端侧每次进度变化都落盘）；服务端 recover 兜底（换机 / 清缓存）。
  SessionSnapshot? local;
  try {
    local = await SessionSnapshotStore.instance.load(userId);
  } catch (_) {}
  SessionSnapshot? remote;
  try {
    remote = await SessionV1Api.instance.recover();
  } catch (_) {
    // 后端未就绪 / 断网：只用本地快照判断。
  }
  final snapshot = pickRecoverySnapshot(local: local, remote: remote);
  if (snapshot == null) {
    // 已完成或损坏的残留顺手清掉，避免下次启动再查。
    if (local != null) {
      unawaited(SessionSnapshotStore.instance.clear(userId));
    }
    return;
  }
  // 什么都没做、或隔了很久的残留不问：每次强杀重启都弹一遍很烦，恢复了也没有意义。
  final fromLocal = identical(snapshot, local);
  final savedAt = fromLocal
      ? await SessionSnapshotStore.instance.savedAt(userId)
      : null;
  if (!shouldOfferRecovery(snapshot, savedAt: savedAt, now: DateTime.now())) {
    if (fromLocal) unawaited(SessionSnapshotStore.instance.clear(userId));
    return;
  }
  if (!context.mounted) return;
  _prompted = true;
  final resume = await showDialog<bool>(
    context: context,
    // 点外面不算放弃：必须明确选择，避免误触清掉进度。
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      title: const Text('是否恢复上次训练？'),
      content: Text(
        '上次训练还没做完（第${snapshot.currentActionIndex + 1}个动作）。'
        '恢复后从这个动作接着练。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('放弃'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('恢复'),
        ),
      ],
    ),
  );
  if (!context.mounted) return;
  if (resume != true) {
    // 放弃：清本地快照，不再提示。
    await SessionSnapshotStore.instance.clear(userId);
    return;
  }

  // 拉今天的动作补齐资料，从快照的动作下标接着做。
  final List<SessionEntry> entries;
  try {
    final actions = await recoveryItems();
    final result = await SessionLoader().load([
      for (final action in actions) _toPlanItem(action),
    ]);
    entries = [
      for (final entry in result.entries)
        SessionEntry(
          planned: _withContract(
            entry.planned,
            _actionByCode(actions, entry.planned.code),
          ),
          exercise: entry.exercise,
        ),
    ];
  } catch (_) {
    if (context.mounted) {
      Modal.of(context).msg('恢复失败：今天的计划没加载出来，稍后再试');
    }
    return; // 保留快照，下次启动还能恢复。
  }
  if (!context.mounted) return;
  if (entries.isEmpty || snapshot.currentActionIndex >= entries.length) {
    // 计划变了，快照里的动作对不上：清掉，避免反复提示恢复不了的会话。
    await SessionSnapshotStore.instance.clear(userId);
    if (context.mounted) {
      Modal.of(context).msg('今天的计划有变化，上次的进度对不上了');
    }
    return;
  }
  final index = snapshot.currentActionIndex < 0
      ? 0
      : snapshot.currentActionIndex;
  final resumed = entries.sublist(index);
  final videoArchiveId = fromLocal ? await SessionSnapshotStore.instance.videoArchiveFor(userId, snapshot.sessionId) : null;
  if (!context.mounted) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => SessionPage(
        videoArchiveId: videoArchiveId,
        exercises: [for (final e in resumed) e.planned],
        exerciseModels: [for (final e in resumed) e.exercise],
        nickname: session.name,
      ),
    ),
  );
}

/// 每次启动只问一次（MainShell 可能因换账号重建）。
bool _prompted = false;

/// 今天要练的动作：契约接口拿得到就用它；拿不到（接口没上线 / 断网）时，
/// 用本周排期里今天还没练的动作，同一计划内按 orderNo 排序。
Future<List<PlannedAction>> recoveryItems({
  PlanV1Api? planApi,
  ScheduleApi? scheduleApi,
  PlanTemplateApi? templateApi,
  DateTime? now,
}) async {
  try {
    return (await (planApi ?? PlanV1Api.instance).getTodayPlan()).actions;
  } catch (_) {
    // 契约接口没上线 / 断网：下面改用排期。
  }
  final day = now ?? DateTime.now();
  final today = DateTime(day.year, day.month, day.day);
  final schedules = await (scheduleApi ?? ScheduleApi.instance).listMine(
    beginDate: today,
    endDate: today,
  );
  final result = <PlannedAction>[];
  for (final schedule in schedules) {
    final date = schedule.scheduledDate;
    if (date.year != today.year ||
        date.month != today.month ||
        date.day != today.day) {
      continue;
    }
    if (schedule.status == 'done' || schedule.status == 'skipped') continue;
    final id = schedule.planTemplateId;
    if (id == null) continue;
    final plan = await (templateApi ?? PlanTemplateApi.instance).getTemplate(
      id,
    );
    final items = [...plan.items]
      ..sort((a, b) => (a.orderNo ?? 1 << 30).compareTo(b.orderNo ?? 1 << 30));
    result.addAll([
      for (final item in items)
        PlannedAction(
          code: item.exerciseCode ?? '',
          name: item.exerciseName ?? '',
          sets: item.targetSets ?? 0,
          reps: item.targetReps ?? 0,
        ),
    ]);
  }
  return result;
}

/// 契约动作 → 训练加载器需要的计划项（与首页入口同一套映射）。
PlanTemplateItem _toPlanItem(PlannedAction action) {
  return PlanTemplateItem(
    exerciseCode: action.code.isEmpty ? null : action.code,
    exerciseName: action.name.isEmpty ? null : action.name,
    targetSets: action.sets > 0 ? action.sets : null,
    targetReps: action.reps > 0 ? action.reps : null,
    targetType: 'reps',
    recordMode: 'ai_coaching',
  );
}

PlannedAction? _actionByCode(List<PlannedAction> actions, String code) {
  for (final action in actions) {
    if (action.code == code) return action;
  }
  return null;
}

/// 用契约里的组间休息 / 动作要点补齐加载结果（加载器不认识这些字段）。
PlannedExercise _withContract(PlannedExercise planned, PlannedAction? action) {
  if (action == null) return planned;
  return PlannedExercise(
    name: planned.name,
    code: planned.code,
    sets: planned.sets,
    reps: planned.reps,
    restSeconds: action.restSeconds > 0
        ? action.restSeconds
        : planned.restSeconds,
    keyPoints: planned.keyPoints.isNotEmpty
        ? planned.keyPoints
        : [for (final point in action.keyPoints) (title: point, detail: '')],
  );
}
