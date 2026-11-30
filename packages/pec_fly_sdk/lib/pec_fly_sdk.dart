
/// Pure-Dart causal evaluation SDK for the pec-fly (蝴蝶机夹胸) exercise.
///
/// Public surface is intentionally minimal: create a configured [PecFlySession], feed it frames with
/// [PecFlySession.update], and summarize with [PecFlySession.finish]. See `doc/API.md` and
/// `doc/PROTOCOL.md` for the lifecycle and the input/output data protocol.
library;

export 'src/session/pec_fly_session.dart' show PecFlySession;

// 错误分级与错误-关节映射：供 lib 层消费错误事件的 severity 字段、
// 以及复盘回放按错误类型高亮关节（支持外部覆盖映射）。
export 'src/evaluator/error_severity.dart'
    show ErrorSeverity, severityForErrorCode, errorJointMap, jointsForError;
