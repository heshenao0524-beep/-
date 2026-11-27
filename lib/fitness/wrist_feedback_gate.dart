enum WristState { normal, dorsiflexion, unclear, unavailable }

class WristAlert {
  const WristAlert({required this.left, required this.right});
  final bool left;
  final bool right;
  String get message => left && right
      ? '双手手腕保持中立'
      : left
      ? '左手手腕保持中立'
      : '右手手腕保持中立';
}

class WristFeedbackUpdate {
  const WristFeedbackUpdate({
    required this.left,
    required this.right,
    this.alert,
  });
  final WristState left;
  final WristState right;
  final WristAlert? alert;
}

/// Consumes only identity-matched observations, in capture-clock nanoseconds.
/// The caller invalidates after 500 ms without results; only reset rearms a session.
class WristFeedbackGate {
  final _left = _WristEvidence();
  final _right = _WristEvidence();
  int? _lastCaptureNs;

  WristFeedbackUpdate observe({
    required int captureNs,
    required List<double>? left,
    required List<double>? right,
  }) {
    if (_lastCaptureNs != null && captureNs <= _lastCaptureNs!) {
      return _update();
    }
    if (_lastCaptureNs != null && captureNs - _lastCaptureNs! > 300000000) {
      invalidate();
    }
    _lastCaptureNs = captureNs;
    final newLeft = _left.observe(captureNs, left);
    final newRight = _right.observe(captureNs, right);
    return _update(
      alert: newLeft || newRight
          ? WristAlert(left: newLeft, right: newRight)
          : null,
    );
  }

  WristFeedbackUpdate invalidate() {
    _left.invalidate();
    _right.invalidate();
    return _update();
  }

  void reset() {
    _lastCaptureNs = null;
    _left.reset();
    _right.reset();
  }

  WristFeedbackUpdate _update({WristAlert? alert}) =>
      WristFeedbackUpdate(left: _left.state, right: _right.state, alert: alert);
}

class _WristEvidence {
  WristState state = WristState.unavailable;
  bool _episode = false;
  int? _candidateStart;
  int _candidateCount = 0;
  int? _normalStart;

  bool observe(int captureNs, List<double>? scores) {
    if (scores == null ||
        scores.length != 3 ||
        scores.any((v) => !v.isFinite || v < 0 || v > 1)) {
      invalidate();
      return false;
    }
    final bad =
        scores[1] >= 0.75 && scores[1] > scores[0] && scores[1] > scores[2];
    final normal =
        scores[0] >= 0.70 && scores[0] > scores[1] && scores[0] > scores[2];
    if (bad) {
      _normalStart = null;
      _candidateStart ??= captureNs;
      _candidateCount++;
      if (_candidateCount >= 2 && captureNs - _candidateStart! >= 300000000) {
        state = WristState.dorsiflexion;
        if (!_episode) {
          _episode = true;
          return true;
        }
      } else {
        state = WristState.unclear;
      }
    } else {
      _candidateStart = null;
      _candidateCount = 0;
      state = normal ? WristState.normal : WristState.unclear;
      if (normal) {
        _normalStart ??= captureNs;
        if (captureNs - _normalStart! >= 600000000) _episode = false;
      } else {
        _normalStart = null;
      }
    }
    return false;
  }

  void invalidate() {
    state = WristState.unavailable;
    _candidateStart = null;
    _candidateCount = 0;
    _normalStart = null;
  }

  void reset() {
    invalidate();
    _episode = false;
  }
}
