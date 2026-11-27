// Thin mobile-side adapter over the pure-Dart pec_fly_sdk. The algorithm, rule evaluation, session
// orchestration and result assembly live in the SDK; this file only bridges the SDK session to the
// Map-shaped contract the worker, screen, coach and voice layers already consume.
import 'package:pec_fly_sdk/pec_fly_sdk.dart';

class FitnessSession {
  final PecFlySession _session;
  FitnessSession(Map<String, dynamic> config, {String view = 'unknown'})
    : _session = PecFlySession.createSession(config, view: view);

  Map<String, dynamic> update(Map<String, dynamic> frame) =>
      _session.update(frame);

  Map<String, dynamic> captureReference() => _session.captureReference();

  Map<String, dynamic> finish(String reason) => _session.finish(reason);
}
