
/// Pure-Dart causal evaluation SDK for the pec-fly (蝴蝶机夹胸) exercise.
///
/// Public surface is intentionally minimal: create a configured [PecFlySession], feed it frames with
/// [PecFlySession.update], and summarize with [PecFlySession.finish]. See `doc/API.md` and
/// `doc/PROTOCOL.md` for the lifecycle and the input/output data protocol.
library;

export 'src/session/pec_fly_session.dart' show PecFlySession;
