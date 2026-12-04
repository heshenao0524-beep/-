import 'dart:async';

import '../api/v1/session_v1_api.dart';
import '../app/app_session.dart';
import '../models/v1/session_snapshot.dart';
import '../utils/lina_log.dart';
import 'session_plan.dart';
import 'training_journal.dart';
import 'training_delivery.dart';
import 'package:flutter/foundation.dart';
import 'action_coverage.dart';
import 'training_state.dart';
import 'training_state_machine.dart';

/// 快照 status 字段：8 状态名的小写形式（工程文档 §4.3，如 guiding）。
String sessionStatusName(TrainingState state) => state.name.toLowerCase();

/// 这份快照是否值得恢复：有会话 id，且没有走到 completed。
bool recoverableSnapshot(SessionSnapshot? snapshot) =>
    snapshot != null &&
    snapshot.sessionId.isNotEmpty &&
    snapshot.status != sessionStatusName(TrainingState.completed);

/// 快照里有没有做过的东西：不在第一个动作，或不在第一组，或已经数了次数。
/// 什么都没做就被杀掉的训练，恢复了也只是回到起点，不值得每次启动都问一遍。
bool snapshotHasProgress(SessionSnapshot snapshot) =>
    snapshot.currentActionIndex > 0 ||
    snapshot.currentSet > 1 ||
    snapshot.currentRep > 0;

/// 本地快照超过这么久就不再问：隔天打开 App 看到「是否恢复上次训练」没有意义。
const recoveryMaxAge = Duration(hours: 12);

/// 要不要弹「是否恢复上次训练」。[savedAt] 只有本地快照才有，缺失就不按时间判断。
bool shouldOfferRecovery(
  SessionSnapshot snapshot, {
  DateTime? savedAt,
  required DateTime now,
}) {
  if (!snapshotHasProgress(snapshot)) return false;
  if (savedAt != null && now.difference(savedAt) > recoveryMaxAge) return false;
  return true;
}

/// 恢复时本地优先：端侧每次进度变化都落盘，比服务端快照更新；
/// 本地没有（换机、清缓存）才用服务端 recover 的结果。
SessionSnapshot? pickRecoverySnapshot({
  SessionSnapshot? local,
  SessionSnapshot? remote,
}) {
  if (recoverableSnapshot(local)) return local;
  if (recoverableSnapshot(remote)) return remote;
  return null;
}

/// Stable client identity and ordered local commits; the network is a separate consumer.
class SessionSync {
  SessionSync({
    this.videoArchiveId,
    SessionV1Api? api,
    TrainingJournal? journal,
    this.restored,
    this.models = const [],
    String Function()? userId,
  }) : _apiOverride = api,
       journal = journal ?? TrainingJournal.instance,
       _userId = userId ?? _currentUserId;

  static String _currentUserId() => AppSession.current?.id ?? '';

  final String? videoArchiveId;
  final SessionV1Api? _apiOverride;
  final TrainingJournal journal;
  final RecordJson? restored;
  final List<RecordJson> models;
  final String Function() _userId;

  /// 懒取默认接口：测试环境没有 dotenv / 后端配置时取不到就跳过网络，
  /// 不能让训练起不来。
  SessionV1Api? get _api {
    if (_apiOverride != null) return _apiOverride;
    try {
      return SessionV1Api.instance;
    } catch (_) {
      return null;
    }
  }

  /// 进行中的会话按状态机实例登记：页面、流程、教练共用同一个状态机，
  /// 教练侧据此找到本会话的同步器，不需要页面改代码传引用。
  static final Map<TrainingStateMachine, SessionSync> _active = {};

  static SessionSync? forMachine(TrainingStateMachine machine) =>
      _active[machine];

  // Read live coach state on demand rather than putting raw pose streams in memory.
  static final _coaches =
      <
        TrainingStateMachine,
        ({String owner, Map<String, Object?> Function() read})
      >{};
  static void Function() observeCoach(
    TrainingStateMachine machine,
    String owner,
    Map<String, Object?> Function() read,
  ) {
    if (owner.isEmpty) return () {};
    final entry = (owner: owner, read: read);
    _coaches[machine] = entry;
    return () {
      if (_coaches[machine] == entry) _coaches.remove(machine);
    };
  }

  String _owner = '';
  List<String> _names = const [];
  static Map<String, Object?>? currentProgress(String owner) {
    if (owner.isEmpty) return null;
    for (final entry in _active.entries.toList().reversed) {
      final sync = entry.value;
      if (sync._owner != owner || sync._ended || sync._detached) continue;
      final s = sync.snapshot;
      final i = s.currentActionIndex;
      final coach = _coaches[entry.key];
      return {
        'stage': s.status,
        if (i >= 0 && i < sync._names.length) 'action': sync._names[i],
        if (s.currentSet > 0) 'set': s.currentSet,
        'reps': s.currentRep,
        'consecutive_errors': s.consecutiveErrors,
        'exercise_weights_kg': s.actualWeights,
        if (coach != null && coach.owner == owner) ...coach.read(),
      };
    }
    for (final entry in _coaches.entries.toList().reversed) {
      if (!_active.containsKey(entry.key) &&
          entry.value.owner == owner &&
          entry.key.state.hasSession) {
        return entry.value.read(); // Standalone exercise counter: no plan sync.
      }
    }
    return null;
  }

  SessionSnapshot _snapshot = const SessionSnapshot();
  SessionSnapshot get snapshot => _snapshot;
  List<String> _codes = const [];
  bool _ended = false, _detached = false;
  int attempt = 1;
  late String startedAt;
  final saveState = ValueNotifier<String>('保存中');
  final List<Future<void> Function()> _writes = [];
  Future<void>? _saving, _sending;
  bool _again = false, _snapshotDirty = true;

  Future<void> begin({
    required TrainingStateMachine machine,
    required List<PlannedExercise> exercises,
  }) async {
    _owner = _userId();
    _active[machine] = this;
    _names = [for (final e in exercises) e.name];
    _codes = [for (final e in exercises) e.code];
    final old = restored;
    startedAt = old?['started_at'] ?? DateTime.now().toUtc().toIso8601String();
    _snapshot = old == null
        ? SessionSnapshot(
            sessionId: newTrainingId(),
            currentSet: 1,
            status: sessionStatusName(machine.state),
          )
        : journalSnapshot(old);
    attempt = old?['attempt'] ?? 1;
    if (_owner.isEmpty) {
      saveState.value = '未登录，未保存';
      return;
    }
    if (old == null) {
      final initial = {
        'client_session_id': snapshot.sessionId,
        'started_at': startedAt,
        'plan': [for (final e in exercises) e.toRecord()],
        'models': models,
        'video_archive': videoArchiveId,
        'events': [],
        'ack': 0,
        'attempt': 1,
        'snapshot': snapshot.toJson(),
      };
      _write(
        () => journal.edit(
          _owner,
          snapshot.sessionId,
          (r) => r.addAll(initial),
          create: true,
        ),
      );
    } else {
      _kick();
    }
    await waitUploads();
  }

  void _write(Future<void> Function() operation) {
    if (_owner.isEmpty) return;
    _writes.add(operation);
    _saving ??= _flushLocal().whenComplete(() => _saving = null);
  }

  Future<void> _flushLocal() async {
    while (_writes.isNotEmpty) {
      try {
        await _writes.first();
      } catch (_) {
        saveState.value = '本机保存失败';
        return;
      }
      _writes.removeAt(0);
    }
    saveState.value = '已存本机，待同步';
    _kick();
  }

  void retryLocal() {
    if (_writes.isNotEmpty) {
      _saving ??= _flushLocal().whenComplete(() => _saving = null);
    }
  }

  void _kick() {
    if (_owner.isEmpty || _userId() != _owner || _api == null) return;
    _again = true;
    _sending ??= _send().whenComplete(() => _sending = null);
  }

  Future<void> _send() async {
    try {
      while (_again && _owner == _userId()) {
        _again = false;
        await TrainingDelivery(
          journal,
          _api!,
          _userId,
        ).drain(_owner, snapshot.sessionId);
        final r = await journal.read(_owner, snapshot.sessionId);
        if (r['verified'] == true) saveState.value = '已同步';
        final sid = r['remote_session_id'];
        if (_snapshotDirty &&
            sid != null &&
            !_ended &&
            !_detached &&
            _owner == _userId()) {
          _snapshotDirty = false;
          try {
            await _api!.saveSnapshot(_copy(sessionId: sid));
          } catch (_) {
            _snapshotDirty = true;
          }
        }
      }
    } catch (_) {
      linaLog('session', '记录补传暂不可用');
    }
  }

  static Future<void> retryPending() async {
    final owner = _currentUserId();
    if (owner.isEmpty) return;
    for (final s in _active.values.where((s) => s._owner == owner)) {
      s.retryLocal();
    }
    try {
      final j = TrainingJournal.instance;
      final d = TrainingDelivery(j, SessionV1Api.instance, _currentUserId);
      for (final r in await j.list(owner)) {
        if (_currentUserId() != owner) return;
        if (r['verified'] != true) await d.drain(owner, r['client_session_id']);
      }
    } catch (_) {
      linaLog('session', '暂时无法检查待同步记录');
    }
  }

  /// 进度变化入口。null 表示该字段本次不变。
  void updateProgress({
    int? actionIndex,
    int? setIndex,
    int? rep,
    int? consecutiveErrors,
    double? weightKg,
    TrainingState? state,
  }) {
    if (_ended || _detached || _owner != _userId()) return;
    final next = _copy(
      actionIndex: actionIndex,
      setIndex: setIndex,
      rep: rep,
      consecutiveErrors: consecutiveErrors,
      state: state,
    );
    // 重量按动作 code 记：换动作后旧动作的重量保留在表里。
    var weights = next.actualWeights;
    if (weightKg != null && weightKg > 0) {
      final code = _codeAt(next.currentActionIndex);
      if (code != null && weights[code] != weightKg) {
        weights = {...weights, code: weightKg};
      }
    }
    final merged = _copy(weights: weights, base: next);
    if (_sameProgress(_snapshot, merged)) return;
    _snapshot = merged;
    if (state == TrainingState.completed) {
      return; // terminal state and end reason commit together
    }
    final payload = merged.toJson();
    _snapshotDirty = true;
    final currentAttempt = attempt;
    _write(
      () => journal.edit(
        _owner,
        merged.sessionId,
        (r) => r.addAll({'snapshot': payload, 'attempt': currentAttempt}),
      ),
    );
  }

  void reportEvent(String type, [Map<String, Object?> detail = const {}]) {
    if (_ended || _detached || _owner.isEmpty || _owner != _userId()) return;
    final s = snapshot;
    final id = s.sessionId;
    final code = _codeAt(s.currentActionIndex);
    final entry = {
      'at': DateTime.now().toUtc().toIso8601String(),
      'type': type,
      'action_index': s.currentActionIndex,
      'action_code': code,
      'action_name': code == null ? null : _names[s.currentActionIndex],
      'set': s.currentSet,
      'attempt': attempt,
      'coverage': coverageFor(switch (code) {
        '001' || 'pec_fly' => 'pec_fly_handle',
        _ => code,
      }).name,
      ...detail,
    };
    final nextAttempt = type == 'attempt_restarted' ? attempt + 1 : attempt;
    _write(
      () => journal.edit(_owner, id, (r) {
        final events = r['events'] as List;
        final seq = events.length + 1;
        events.add({...entry, 'seq': seq, 'event_id': '$id-$seq'});
        if (type == 'set_committed') {
          r['snapshot'] = {
            ...s.toJson(),
            'status': 'resting',
            'current_rep': detail['reps'],
          };
        }
        if (type == 'attempt_restarted') {
          r['snapshot'] = {
            ...s.toJson(),
            'status': 'preparereadycheck',
            'current_rep': 0,
          };
        }
        r['attempt'] = nextAttempt;
      }),
    );
    attempt = nextAttempt;
  }

  Future<void> complete({String reason = 'completed'}) async {
    if (_ended) return;
    if (_owner != _userId()) return;
    _ended = true;
    if (_owner.isNotEmpty) saveState.value = '保存中';
    _snapshot = _copy(state: TrainingState.completed);
    final end = DateTime.now().toUtc().toIso8601String(),
        payload = snapshot.toJson();
    _write(
      () => journal.edit(
        _owner,
        snapshot.sessionId,
        (r) => r.addAll({
          'ended_at': end,
          'end_reason': reason,
          'snapshot': payload,
        }),
      ),
    );
    await waitUploads();
  }

  void detach(TrainingStateMachine machine) {
    if (_active[machine] == this) _active.remove(machine);
    _detached = true;
  }

  /// Leaving a completed workout waits only for local disk, never for Live or HTTP.
  Future<bool> finishLocalWrites() async {
    await _saving;
    return _writes.isEmpty;
  }

  Future<void> waitUploads() async {
    while (_saving != null || _sending != null) {
      await _saving;
      await _sending;
    }
  }

  String? _codeAt(int index) =>
      (index >= 0 && index < _codes.length) ? _codes[index] : null;

  SessionSnapshot _copy({
    String? sessionId,
    int? actionIndex,
    int? setIndex,
    int? rep,
    int? consecutiveErrors,
    Map<String, double>? weights,
    TrainingState? state,
    SessionSnapshot? base,
  }) {
    final s = base ?? _snapshot;
    return SessionSnapshot(
      sessionId: sessionId ?? s.sessionId,
      currentActionIndex: actionIndex ?? s.currentActionIndex,
      currentSet: setIndex ?? s.currentSet,
      currentRep: rep ?? s.currentRep,
      consecutiveErrors: consecutiveErrors ?? s.consecutiveErrors,
      actualWeights: weights ?? s.actualWeights,
      status: state == null ? s.status : sessionStatusName(state),
    );
  }

  static bool _sameProgress(SessionSnapshot a, SessionSnapshot b) =>
      a.sessionId == b.sessionId &&
      a.currentActionIndex == b.currentActionIndex &&
      a.currentSet == b.currentSet &&
      a.currentRep == b.currentRep &&
      a.consecutiveErrors == b.consecutiveErrors &&
      a.status == b.status &&
      a.actualWeights.length == b.actualWeights.length &&
      a.actualWeights.entries.every((e) => b.actualWeights[e.key] == e.value);
}
