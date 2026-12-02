import 'dart:async';

import '../api/v1/session_v1_api.dart';
import '../app/app_session.dart';
import '../models/v1/session_snapshot.dart';
import '../utils/lina_log.dart';
import 'session_plan.dart';
import 'session_snapshot_store.dart';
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

/// 一次训练会话的快照同步（工程文档 §4.3）：
/// - 开始：POST /session/start 拿 session_id；后端未就绪时本地生成 id 兜底。
/// - 进度变化（动作/组/次数/连续错误/重量/状态）：写本地 SessionSnapshotStore，
///   并 POST /session/snapshot。上报失败静默放弃本次，下次变化再报，不阻塞训练。
/// - 关键事件（错误/计次/组结束/强制暂停）：POST /session/event，失败不阻塞。
/// - completed：POST /session/end 并清本地快照。
///
/// 由 SessionFlow 创建并持有；CoachSession / CoachRuntime 通过
/// [SessionSync.forMachine] 找到同一个实例补充次数、错误、重量。
/// 未登录（userId 为空）时只维持内存快照，不落盘、不发请求。
class SessionSync {
  SessionSync({
    this.videoArchiveId,
    SessionV1Api? api,
    SessionSnapshotStore? store,
    String Function()? userId,
  }) : _apiOverride = api,
       _storeOverride = store,
       _userId = userId ?? _currentUserId;

  static String _currentUserId() => AppSession.current?.id ?? '';

  final String? videoArchiveId;
  final SessionV1Api? _apiOverride;
  final SessionSnapshotStore? _storeOverride;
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

  SessionSnapshotStore get _store =>
      _storeOverride ?? SessionSnapshotStore.instance;

  /// 进行中的会话按状态机实例登记：页面、流程、教练共用同一个状态机，
  /// 教练侧据此找到本会话的同步器，不需要页面改代码传引用。
  static final Map<TrainingStateMachine, SessionSync> _active = {};

  static SessionSync? forMachine(TrainingStateMachine machine) =>
      _active[machine];

  SessionSnapshot _snapshot = const SessionSnapshot();
  List<String> _codes = const [];
  bool _ended = false;
  bool _detached = false;

  SessionSnapshot get snapshot => _snapshot;

  /// 会话开始：登记到状态机，先落一份本地兜底快照，再向后端要 session_id。
  Future<void> begin({
    required TrainingStateMachine machine,
    required List<PlannedExercise> exercises,
  }) async {
    _active[machine] = this;
    _codes = [for (final e in exercises) e.code];
    // 后端未就绪 / 断网时的兜底 id：会话照样本地可记录、杀进程后可恢复。
    // 后端 start 成功后换成服务端 session_id。
    _snapshot = SessionSnapshot(
      sessionId: 'local-${DateTime.now().millisecondsSinceEpoch}',
      status: sessionStatusName(machine.state),
    );
    _persist();
    final api = _api;
    if (api == null || _userId().isEmpty) return;
    try {
      final data = await api.start(data: {'actions': _codes});
      final id = data['session_id']?.toString() ?? '';
      if (id.isEmpty || _ended || _detached) return;
      _snapshot = _copy(sessionId: id);
      _persist();
      _markDirty();
    } catch (e) {
      // 后端未就绪：保留本地兜底 id，快照照常本地记录，训练不受影响。
      linaLog('session', '会话 start 失败，使用本地会话 id：$e');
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
    if (_ended || _detached) return;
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
    _persist();
    _markDirty();
  }

  /// 关键事件异步上报（错误 / 计次 / 组结束 / 强制暂停）。失败静默，不阻塞训练。
  void reportEvent(String type, [Map<String, Object?> detail = const {}]) {
    if (_ended || _detached || _userId().isEmpty) return;
    final api = _api;
    if (api == null) return;
    final event = <String, Object?>{
      'session_id': _snapshot.sessionId,
      'type': type,
      'at': DateTime.now().toIso8601String(),
      'action_index': _snapshot.currentActionIndex,
      'set': _snapshot.currentSet,
      ...detail,
    };
    unawaited(() async {
      try {
        await api.sendEvent(event);
      } catch (_) {
        // 事件丢了就丢了，不影响训练，也不重试。
      }
    }());
  }

  /// 训练结束：POST /session/end + 清本地快照。只执行一次。
  Future<void> complete() async {
    if (_ended) return;
    updateProgress(state: TrainingState.completed);
    _ended = true;
    final api = _api;
    if (api != null && _userId().isNotEmpty) {
      try {
        await api.end(data: {
          'session_id': _snapshot.sessionId,
          'status': sessionStatusName(TrainingState.completed),
        });
      } catch (e) {
        linaLog('session', '会话 end 上报失败（本地快照仍会清理）：$e');
      }
    }
    try {
      await _store.clear(_userId());
    } catch (_) {}
  }

  /// 会话对象销毁（页面退出）：解除登记。未 completed 的快照保留在本地，
  /// 供下次启动恢复。
  void detach(TrainingStateMachine machine) {
    if (_active[machine] == this) _active.remove(machine);
    _detached = true;
  }

  // ── 内部：本地落盘 + 单飞上报 ────────────────────────────

  void _persist() {
    final userId = _userId();
    if (userId.isEmpty) return;
    try {
      unawaited(_store.save(userId, _snapshot, videoArchiveId: videoArchiveId).catchError((Object _) {}));
    } catch (_) {}
  }

  bool _dirty = false;
  Future<void>? _upload;

  void _markDirty() {
    _dirty = true;
    _upload ??= _flush().whenComplete(() => _upload = null);
  }

  /// 单飞上报：在途时新的变化只置脏，完成后补发最新一份；
  /// 失败静默退出，下次进度变化再报（简单重试策略，不阻塞训练）。
  Future<void> _flush() async {
    while (_dirty && !_detached && !_ended) {
      _dirty = false;
      final api = _api;
      if (api == null || _userId().isEmpty) return;
      try {
        await api.saveSnapshot(_snapshot);
      } catch (_) {
        return;
      }
    }
  }

  /// 测试用：等待在途上报结束。
  Future<void> waitUploads() async {
    while (_upload != null) {
      await _upload;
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