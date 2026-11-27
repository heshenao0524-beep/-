import 'memory_models.dart';
import 'memory_service.dart';

/// 把本地和服务端两份记忆合成一份。纯函数，不碰存储和网络，便于测试。
///
/// 规则：
/// - 偏好、身体近况：取并集。相同或互相包含的算同一条，保留较新的那条。
///   用户删除过的（墓碑）如果删除时间晚于条目时间，就不再保留，避免被另一端“复活”。
/// - 摘要、每组历史：取并集去重，按时间排序，超过上限丢最旧的。
/// - 开关：以最后一次改动（enabledAt）较新的一方为准；都没改过时保持开启。
/// - 首次引导：任一方已完成就算完成。
/// - 墓碑：并集。太旧的（超过 [tombstoneKeep]）丢掉，避免无限增长。
UserMemory mergeMemory(
  UserMemory local,
  UserMemory remote, {
  MemoryLimits limits = const MemoryLimits(),
  DateTime? now,
  Duration tombstoneKeep = const Duration(days: 90),
}) {
  final at = now ?? DateTime.now();

  // 清除时间：取较晚的一个。早于它的摘要和历史都视为已清除。
  final cl = local.clearedAt, cr = remote.clearedAt;
  final clearedAt = cl == null
      ? cr
      : (cr == null ? cl : (cr.isAfter(cl) ? cr : cl));

  // 墓碑：并集，去掉过旧的。
  final tombs = _mergeTombstones([
    ...local.tombstones,
    ...remote.tombstones,
  ], at.subtract(tombstoneKeep));

  List<MemoryNote> notes(
    List<MemoryNote> a,
    List<MemoryNote> b,
    String kind,
    int max,
  ) {
    final merged = <MemoryNote>[];
    for (final n in [...a, ...b]) {
      final idx = merged.indexWhere((m) => _similar(m.text, n.text));
      if (idx < 0) {
        merged.add(n);
      } else if (n.at.isAfter(merged[idx].at)) {
        merged[idx] = n; // 同一条，保留较新的
      }
    }
    final alive = [
      for (final n in merged)
        if (!_deleted(tombs, kind, n)) n,
    ]..sort((x, y) => x.at.compareTo(y.at));
    return alive.length <= max ? alive : alive.sublist(alive.length - max);
  }

  final summaries = _unionBy<SessionSummary>(
    [
      for (final s in [...local.summaries, ...remote.summaries])
        if (clearedAt == null || s.at.isAfter(clearedAt)) s,
    ],
    (s) => '${s.source.name}|${s.at.toUtc().toIso8601String()}|${s.text}',
    (a, b) => a.at.compareTo(b.at),
    limits.maxSummaries,
  );
  final history = _unionBy<SetHistory>(
    [
      for (final h in [...local.history, ...remote.history])
        if (clearedAt == null || h.date.isAfter(clearedAt)) h,
    ],
    (h) =>
        '${h.exerciseCode}|${h.date.toUtc().toIso8601String()}|${h.setIndex}|${h.reps}',
    (a, b) => a.date.compareTo(b.date),
    limits.maxHistory,
  );

  // 开关：较新的一方为准。
  final bool enabled;
  final DateTime? enabledAt;
  final la = local.enabledAt, ra = remote.enabledAt;
  if (la == null && ra == null) {
    enabled = local.enabled && remote.enabled;
    enabledAt = null;
  } else if (ra == null || (la != null && !ra.isAfter(la))) {
    enabled = local.enabled;
    enabledAt = la;
  } else {
    enabled = remote.enabled;
    enabledAt = ra;
  }

  return UserMemory(
    preferences: notes(
      local.preferences,
      remote.preferences,
      'preference',
      limits.maxPreferences,
    ),
    bodyStatus: notes(
      local.bodyStatus,
      remote.bodyStatus,
      'body',
      limits.maxBodyStatus,
    ),
    summaries: summaries,
    history: history,
    firstTimeDone: local.firstTimeDone || remote.firstTimeDone,
    enabled: enabled,
    enabledAt: enabledAt,
    tombstones: tombs,
    clearedAt: clearedAt,
  );
}

bool _similar(String a, String b) => a == b || a.contains(b) || b.contains(a);

/// 条目被删除过：有一条同类、内容相近的墓碑，且删除时间不早于条目时间。
/// 删除之后用户又重新说了一遍（条目更新）就不算被删。
bool _deleted(List<Tombstone> tombs, String kind, MemoryNote n) {
  for (final t in tombs) {
    if (t.kind == kind &&
        _similar(t.text, n.text) &&
        !t.deletedAt.isBefore(n.at)) {
      return true;
    }
  }
  return false;
}

List<Tombstone> _mergeTombstones(List<Tombstone> all, DateTime oldest) {
  final byKey = <String, Tombstone>{};
  for (final t in all) {
    if (t.deletedAt.isBefore(oldest)) continue;
    final k = '${t.kind}|${t.text}';
    final cur = byKey[k];
    if (cur == null || t.deletedAt.isAfter(cur.deletedAt)) byKey[k] = t;
  }
  return byKey.values.toList()
    ..sort((a, b) => a.deletedAt.compareTo(b.deletedAt));
}

List<T> _unionBy<T>(
  List<T> items,
  String Function(T) key,
  int Function(T, T) order,
  int max,
) {
  final seen = <String>{};
  final out = <T>[];
  for (final i in items) {
    if (seen.add(key(i))) out.add(i);
  }
  out.sort(order);
  return out.length <= max ? out : out.sublist(out.length - max);
}
