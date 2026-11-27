import '../evaluator/config.dart';
import 'typed_session.dart';

/// A configured pec-fly or seated chest-press session for one locked trainee over one set.
///
/// Lifecycle: [createSession] → repeated [update] → [finish], or [reset] to start a new set
/// without rebuilding. The configuration is snapshotted at creation and never changes during the
/// session, so a set uses one frozen threshold set. Sessions are independent; no global state is
/// shared between them.
///
/// This is a pure-Dart, synchronous, per-frame interface. The isolate, camera, pose inference,
/// asset loading, and UI are the mobile adapter's responsibility, not the SDK's.
class PecFlySession {
  static const sdkVersion = PecFlyConfig.sdkVersion;
  final TypedFitnessSession _inner;

  PecFlySession._(this._inner);

  /// Create a configured session. [config] holds the parsed `action`, `profile` and `rules` maps
  /// (as loaded from assets by the mobile adapter). [view] is the confirmed camera view, e.g.
  /// `'front'`; an unconfirmed view yields UNKNOWN rule results rather than errors.
  ///
  /// Throws [ArgumentError] on an unsupported action, mismatched calibration/rules, an unsupported
  /// open_range metric, or invalid rule settings. Configuration errors are reported, never silently
  /// coerced to "cannot evaluate".
  static PecFlySession createSession(
    Map<String, dynamic> config, {
    String view = 'unknown',
  }) {
    return PecFlySession._(TypedFitnessSession.create(config, view: view));
  }

  /// Check the same configuration and numerical constraints used by [createSession].
  static void validateConfig(Map<String, dynamic> config) {
    PecFlyConfig.fromSession(config);
  }

  /// Evaluate one captured frame. [frame] is the per-frame message:
  /// `{frame_index, timestamp_sec, image_shape:[h,w], people:[...]}` with COCO-17 keypoints.
  ///
  /// Returns the structured per-frame result (current phase/progress, rule states, freshly produced
  /// events with stable ids, normalization and reference status). Protocol errors (non-finite or
  /// non-increasing timestamps) throw; ordinary insufficient observation is an in-band state.
  Map<String, dynamic> update(Map<String, dynamic> frame) => _inner.update(frame);

  /// Freeze an observable opening pose as the fixed reference for this set, if not already captured.
  Map<String, dynamic> captureReference() => _inner.captureReference();

  /// Finalize an unfinished attempt. [reason] (e.g. `'right_censored'`, `'observation_gap'`,
  /// `'target_lost'`) is recorded; a stream boundary is never treated as a confirmed endpoint.
  Map<String, dynamic> finish(String reason) => _inner.finish(reason);

  /// Restart the set: discard all in-progress state and rebuild from the same frozen configuration.
  /// Use on person switch, action switch, or an explicit restart. Thresholds do not change.
  void reset() => _inner.reset();

  /// TEST-ONLY. Evaluate the opening-angle rule at an oracle endpoint at [timestampSec] over the
  /// history accumulated by [update], bypassing segmentation. Not part of the production contract.
  Map<String, dynamic> debugOpeningAngleAt(
          double timestampSec, String status, double coverage) =>
      _inner.debugOpeningAngleAt(timestampSec, status, coverage);

  /// TEST-ONLY. Assemble a snapshot from a synthetic row/events/last repetition, to test the
  /// error/success assembly in isolation. Not part of the production contract.
  Map<String, dynamic> debugSnapshot(
    Map<String, dynamic> row,
    List<Map<String, dynamic>> events, {
    Map<String, dynamic>? lastRep,
  }) =>
      _inner.debugSnapshot(row, events, lastRep: lastRep);
}
