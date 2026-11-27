import 'growth_profile.dart';
import 'memory_models.dart';
import 'memory_store.dart';

/// 记忆的容量与时效。数字都可以配置，不要散落在别处。
class MemoryLimits {
  const MemoryLimits({
    this.maxPreferences = 8,
    this.maxBodyStatus = 6,
    this.maxSummaries = 20,
    this.maxHistory = 300,
    this.bodyStatusTtl = const Duration(days: 30),
    this.promptSummaries = 20,
    this.promptPreferences = 8,
    this.promptBodyStatus = 6,
    this.maxNoteLength = 60,
  });

  final int maxPreferences;
  final int maxBodyStatus;
  final int maxSummaries;
  final int maxHistory;

  /// 身体近况超过这么久不再带给教练（伤病会好，旧信息会误导）。
  /// 现在全部都给，带上“多久以前”，由教练判断还算不算数；这个值只用于存储清理。
  final Duration bodyStatusTtl;

  final int promptSummaries;
  final int promptPreferences;
  final int promptBodyStatus;

  /// 一条记忆最长字数，防止把一整段话存进来。
  final int maxNoteLength;
}

/// 压缩后交给教练提示词和开场观察的记忆快照。
class MemorySnapshot {
  const MemorySnapshot({
    this.preferences = const [],
    this.bodyStatus = const [],
    this.recentSummaries = const [],
    this.lastTimeNote,
    this.firstTimeUser = true,
    this.enabled = true,
    this.growth = const [],
    this.thisExerciseGrowth,
  });

  /// 每个动作的成长档案（全部动作，最近练过的在前）。
  final List<String> growth;

  /// 当前这个动作的成长档案；没练过为 null。
  final String? thisExerciseGrowth;

  /// 记忆是否开启。关闭时其余字段都是空，教练当作没有记忆。
  final bool enabled;

  /// 偏好原文，如“组中少说点”。
  final List<String> preferences;

  /// 身体近况，带多久以前，如“膝盖不舒服（3 天前）”。
  final List<String> bodyStatus;

  /// 最近几次的摘要，旧的在前。
  final List<String> recentSummaries;

  /// 这个动作上次的情况；没有记录为 null。
  final String? lastTimeNote;

  /// 是否第一次使用（从没有任何训练记录）。
  final bool firstTimeUser;

  /// 开场观察用：身体近况一句话。
  String? get bodyStatusNote =>
      bodyStatus.isEmpty ? null : bodyStatus.join('；');
}

enum MemoryKind { preference, bodyStatus }

/// 记忆页里的一条。
class MemoryEntry {
  const MemoryEntry(this.kind, this.text, this.at, this.source);

  final MemoryKind kind;
  final String text;
  final DateTime at;
  final MemorySource? source;
}

class MemoryService {
  MemoryService({
    required this.store,
    required this.userId,
    this.limits = const MemoryLimits(),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final MemoryStore store;
  final String userId;
  final MemoryLimits limits;
  final DateTime Function() _now;

  UserMemory? _cache;

  Future<UserMemory> _load() async => _cache ??= await store.load(userId);

  /// 丢掉内存缓存，下次读取重新从存储取。后台同步改了存储之后调用。
  void invalidate() => _cache = null;

  Future<void> _save(UserMemory m) async {
    _cache = m;
    await store.save(userId, m);
  }

  // ── 写 ─────────────────────────────────────────────────

  /// 记下偏好。相同或相近的不重复记；超过上限丢最旧的。
  Future<void> addPreference(String text, {MemorySource? source}) async {
    final clean = _clean(text);
    if (clean == null) return;
    final m = await _load();
    if (!m.enabled) return;
    await _save(
      m.copyWith(
        preferences: _addNote(
          m.preferences,
          clean,
          source,
          limits.maxPreferences,
        ),
      ),
    );
  }

  /// 用户说不再需要某条偏好（如“可以多说点了”）。
  Future<void> removePreferenceContaining(String keyword) async {
    final m = await _load();
    final kept = [
      for (final n in m.preferences)
        if (!n.text.contains(keyword)) n,
    ];
    if (kept.length == m.preferences.length) return;
    await _save(m.copyWith(preferences: kept));
  }

  /// 记下身体近况。
  Future<void> addBodyStatus(String text, {MemorySource? source}) async {
    final clean = _clean(text);
    if (clean == null) return;
    final m = await _load();
    if (!m.enabled) return;
    await _save(
      m.copyWith(
        bodyStatus: _addNote(m.bodyStatus, clean, source, limits.maxBodyStatus),
      ),
    );
  }

  Future<void> addSummary(String text, MemorySource source) async {
    final clean = _clean(text);
    if (clean == null) return;
    final m = await _load();
    if (!m.enabled) return;
    final list = [
      ...m.summaries,
      SessionSummary(text: clean, at: _now(), source: source),
    ];
    await _save(m.copyWith(summaries: _tail(list, limits.maxSummaries)));
  }

  /// 记一组的历史。
  Future<void> recordSet(SetHistory h) async {
    final m = await _load();
    if (!m.enabled) return;
    await _save(
      m.copyWith(history: _tail([...m.history, h], limits.maxHistory)),
    );
  }

  Future<void> markFirstTimeDone() async {
    final m = await _load();
    if (m.firstTimeDone) return;
    await _save(m.copyWith(firstTimeDone: true));
  }

  // ── 读 ─────────────────────────────────────────────────

  /// 给教练的快照：只带有用的、够新的、够短的。
  ///
  /// [exerciseCode] 给了就附上这个动作上次的情况。
  Future<MemorySnapshot> snapshot({String? exerciseCode}) async {
    final m = await _load();
    if (!m.enabled) {
      // 关闭记忆：教练当作什么都不记得，也不当作“第一次使用”去做首次引导。
      return const MemorySnapshot(enabled: false, firstTimeUser: false);
    }
    final now = _now();

    final prefs = [
      for (final n in _lastN(m.preferences, limits.promptPreferences)) n.text,
    ];
    // 全部交给教练，带上多久以前，旧的算不算数由她判断。
    final body = [
      for (final n in _lastN(m.bodyStatus, limits.promptBodyStatus))
        '${n.text}（${_ago(now, n.at)}）',
    ];
    final sums = [
      for (final s in _lastN(m.summaries, limits.promptSummaries))
        '${_ago(now, s.at)}：${s.text}',
    ];

    String? last;
    if (exerciseCode != null) {
      last = _lastTime(m.history, exerciseCode, now);
    }
    return MemorySnapshot(
      preferences: prefs,
      bodyStatus: body,
      recentSummaries: sums,
      lastTimeNote: last,
      growth: GrowthProfile.describeAll(m.history, now),
      thisExerciseGrowth: exerciseCode == null
          ? null
          : _growthOf(m.history, exerciseCode, now),
      firstTimeUser:
          !m.firstTimeDone && m.history.isEmpty && m.summaries.isEmpty,
    );
  }

  /// 记忆是否开启。默认开启。
  Future<bool> isEnabled() async => (await _load()).enabled;

  Future<void> setEnabled(bool value) async {
    final m = await _load();
    if (m.enabled == value) return;
    await _save(m.copyWith(enabled: value, enabledAt: _now()));
  }

  /// 记忆页展示用：用户可以看到、也能删掉的条目，新的在前。
  Future<List<MemoryEntry>> entries() async {
    final m = await _load();
    return [
      for (final n in m.preferences.reversed)
        MemoryEntry(MemoryKind.preference, n.text, n.at, n.source),
      for (final n in m.bodyStatus.reversed)
        MemoryEntry(MemoryKind.bodyStatus, n.text, n.at, n.source),
    ]..sort((a, b) => b.at.compareTo(a.at));
  }

  /// 删除一条。按种类、内容和时间匹配，避免误删内容相同的另一条。
  /// 同时留下墓碑，同步到别处时那边也会删掉，不会被“复活”。
  Future<void> removeEntry(MemoryEntry e) async {
    final m = await _load();
    bool match(MemoryNote n) => n.text == e.text && n.at == e.at;
    final tomb = Tombstone(
      kind: e.kind == MemoryKind.preference ? 'preference' : 'body',
      text: e.text,
      deletedAt: _now(),
    );
    switch (e.kind) {
      case MemoryKind.preference:
        await _save(
          m.copyWith(
            preferences: [
              for (final n in m.preferences)
                if (!match(n)) n,
            ],
            tombstones: [...m.tombstones, tomb],
          ),
        );
      case MemoryKind.bodyStatus:
        await _save(
          m.copyWith(
            bodyStatus: [
              for (final n in m.bodyStatus)
                if (!match(n)) n,
            ],
            tombstones: [...m.tombstones, tomb],
          ),
        );
    }
  }

  /// 用合并后的结果替换本地内容（同步用）。不经过开关判断，因为合并结果已经
  /// 包含了开关状态。
  Future<void> replaceAll(UserMemory merged) async => _save(merged);

  /// 当前完整记忆（同步用）。
  Future<UserMemory> raw() => _load();

  /// 清掉全部记忆内容（用户要求，或退出登录）。开关状态保留。
  Future<void> clear() async {
    final m = await _load();
    final now = _now();
    // 清空要能同步到别处：把现有的偏好和近况都记成墓碑，另一端合并时也会清掉。
    final tombs = [
      ...m.tombstones,
      for (final n in m.preferences)
        Tombstone(kind: 'preference', text: n.text, deletedAt: now),
      for (final n in m.bodyStatus)
        Tombstone(kind: 'body', text: n.text, deletedAt: now),
    ];
    await _save(
      UserMemory(
        enabled: m.enabled,
        enabledAt: m.enabledAt,
        tombstones: tombs,
        clearedAt: now,
      ),
    );
  }

  // ── 内部 ───────────────────────────────────────────────

  String? _clean(String text) {
    var t = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (t.isEmpty) return null;
    if (t.runes.length > limits.maxNoteLength) {
      t = String.fromCharCodes(t.runes.take(limits.maxNoteLength));
    }
    return t;
  }

  List<MemoryNote> _addNote(
    List<MemoryNote> list,
    String text,
    MemorySource? source,
    int max,
  ) {
    // 相同或互相包含的算重复：保留新的时间，不再多存一条。
    final kept = [
      for (final n in list)
        if (!_similar(n.text, text)) n,
    ];
    kept.add(MemoryNote(text: text, at: _now(), source: source));
    return _tail(kept, max);
  }

  static bool _similar(String a, String b) =>
      a == b || a.contains(b) || b.contains(a);

  static List<T> _tail<T>(List<T> list, int max) =>
      list.length <= max ? list : list.sublist(list.length - max);

  static List<T> _lastN<T>(Iterable<T> items, int n) {
    final l = items.toList();
    return l.length <= n ? l : l.sublist(l.length - n);
  }

  /// 这个动作上次的情况：取最近一天的该动作记录，写成一句事实。
  String? _growthOf(List<SetHistory> history, String code, DateTime now) {
    final mine = [
      for (final h in history)
        if (h.exerciseCode == code) h,
    ];
    return mine.isEmpty ? null : GrowthProfile.describe(mine, now);
  }

  String? _lastTime(List<SetHistory> history, String code, DateTime now) {
    final mine = [
      for (final h in history)
        if (h.exerciseCode == code) h,
    ];
    if (mine.isEmpty) return null;
    final day = _day(mine.last.date);
    final sets = [
      for (final h in mine)
        if (_day(h.date) == day) h,
    ];
    final parts = <String>[_ago(now, mine.last.date)];
    final kg = sets.map((s) => s.weightKg).whereType<double>().toList();
    if (kg.isNotEmpty) parts.add('重量${_kg(kg.last)}公斤');
    parts.add('做了${sets.length}组，每组${sets.map((s) => s.reps).join('、')}次');
    // 出现次数最多的问题。
    final counts = <String, int>{};
    for (final s in sets) {
      final e = s.mainError;
      if (e != null) counts[e] = (counts[e] ?? 0) + 1;
    }
    if (counts.isNotEmpty) {
      final top = counts.entries.reduce((a, b) => b.value > a.value ? b : a);
      parts.add('${top.key}出现在${top.value}组');
    }
    if (sets.any((s) => s.stoppedEarly)) parts.add('有一组没做完');
    return parts.join('，');
  }

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

  String _ago(DateTime now, DateTime at) {
    final days = _day(now).difference(_day(at)).inDays;
    if (days <= 0) return '今天';
    if (days == 1) return '昨天';
    if (days < 7) return '$days 天前';
    if (days < 30) return '${days ~/ 7} 周前';
    return '${days ~/ 30} 个月前';
  }

  static String _kg(double kg) =>
      kg == kg.roundToDouble() ? '${kg.round()}' : kg.toStringAsFixed(1);
}
