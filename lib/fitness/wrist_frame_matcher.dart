import 'pose_frame.dart';

typedef _FrameKey = (int, int, int);
typedef _PoseEntry = ({PoseFrame frame, PosePerson person, Duration received});

/// A native sample associated only with the locked person from its exact pose frame.
class WristFrameMatch {
  final PoseFrame frame;
  final PosePerson person;
  final List<double>? left, right;
  final String? reason;
  final double? processingMs;

  const WristFrameMatch({
    required this.frame,
    required this.person,
    required this.left,
    required this.right,
    this.reason,
    this.processingMs,
  });
}

/// Bounded, session-scoped join. Sensor timestamps are keys, not application clocks.
class WristFrameMatcher {
  static const _maxWait = Duration(milliseconds: 300);
  static const _modelId = 'p1p2_bn_frozen_seed123_75_fp32';
  final Duration Function() _now;
  final int capacity;
  final _poses = <_FrameKey, _PoseEntry>{};
  final _wrists = <_FrameKey, _WristEntry>{};
  int? _sessionToken;
  (int, int)? _lastPose, _lastWrist, _lastMatched, _invalidThrough;

  WristFrameMatcher({Duration Function()? now, this.capacity = 8})
    : assert(capacity > 0),
      _now = now ?? _monotonicClock();

  static Duration Function() _monotonicClock() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  /// Use a new token after stopping, switching cameras, or starting another set.
  /// Null disables association immediately, including already pending results.
  void reset(int? sessionToken) {
    _sessionToken = sessionToken;
    _poses.clear();
    _wrists.clear();
    _lastPose = _lastWrist = _lastMatched = _invalidThrough = null;
  }

  /// The caller passes the selected person, or null if identity is uncertain.
  WristFrameMatch? addPose(PoseFrame frame, PosePerson? selected) {
    final now = _now();
    _prune(now);
    if (_sessionToken == null ||
        frame.captureNs < 0 ||
        frame.frameIndex < 0 ||
        !_after(frame.captureNs, frame.frameIndex, _lastPose)) {
      return null;
    }
    _lastPose = (frame.captureNs, frame.frameIndex);
    if (selected == null ||
        selected.detectionIndex < 0 ||
        !frame.people.any((person) => identical(selected, person))) {
      // An ambiguous/currently unselected frame must invalidate older pending evidence.
      _invalidThrough = _lastPose;
      _poses.clear();
      _wrists.clear();
      return null;
    }
    final key = (frame.captureNs, frame.frameIndex, selected.detectionIndex);
    _poses[key] = (frame: frame, person: selected, received: now);
    _trim(_poses);
    return _take(key);
  }

  WristFrameMatch? addWrist(Map<String, dynamic> event) {
    final now = _now();
    _prune(now);
    if (_sessionToken == null ||
        event['type'] != 'wristInference' ||
        event['sessionToken'] is! int ||
        event['sessionToken'] != _sessionToken ||
        event['modelId'] != _modelId) {
      return null;
    }
    final ns = event['captureTimestampNs'];
    final index = event['analysisInputFrameIndex'];
    final detection = event['detectionIndex'];
    final reason = event['reason'];
    final processing = event['processingMs'];
    if (ns is! int ||
        ns < 0 ||
        index is! int ||
        index < 0 ||
        detection is! int ||
        detection < 0 ||
        (reason != null && reason is! String) ||
        (processing != null &&
            (processing is! num || !processing.isFinite || processing < 0)) ||
        (_lastWrist != (ns, index) && !_after(ns, index, _lastWrist)) ||
        !_after(ns, index, _invalidThrough) ||
        !_after(ns, index, _lastMatched)) {
      return null;
    }
    final left = _scores(event['left']), right = _scores(event['right']);
    if ((event['left'] != null && left == null) ||
        (event['right'] != null && right == null)) {
      return null;
    }
    final key = (ns, index, detection);
    if (_wrists.containsKey(key)) return null;
    _lastWrist = (ns, index);
    _wrists[key] = _WristEntry(
      left,
      right,
      reason as String?,
      (processing as num?)?.toDouble(),
      now,
    );
    _trim(_wrists);
    return _take(key);
  }

  static bool _after(int ns, int index, (int, int)? previous) =>
      previous == null || (ns > previous.$1 && index > previous.$2);

  static List<double>? _scores(dynamic raw) {
    if (raw is! List ||
        raw.length != 3 ||
        raw.any((v) => v is! num || !v.isFinite || v < 0 || v > 1)) {
      return null;
    }
    final scores = raw.map((v) => (v as num).toDouble()).toList();
    if ((scores.reduce((a, b) => a + b) - 1).abs() > .01) return null;
    return List<double>.unmodifiable(scores);
  }

  void _prune(Duration now) {
    _poses.removeWhere((_, value) => now - value.received > _maxWait);
    _wrists.removeWhere((_, value) => now - value.received > _maxWait);
  }

  void _trim<T>(Map<_FrameKey, T> entries) {
    while (entries.length > capacity) {
      entries.remove(entries.keys.first);
    }
  }

  WristFrameMatch? _take(_FrameKey key) {
    final pose = _poses[key], wrist = _wrists[key];
    if (pose == null ||
        wrist == null ||
        !_after(key.$1, key.$2, _lastMatched)) {
      return null;
    }
    _lastMatched = (key.$1, key.$2);
    _poses.removeWhere((key, _) => !_after(key.$1, key.$2, _lastMatched));
    _wrists.removeWhere((key, _) => !_after(key.$1, key.$2, _lastMatched));
    return WristFrameMatch(
      frame: pose.frame,
      person: pose.person,
      left: wrist.left,
      right: wrist.right,
      reason: wrist.reason,
      processingMs: wrist.processingMs,
    );
  }
}

class _WristEntry {
  final List<double>? left, right;
  final String? reason;
  final double? processingMs;
  final Duration received;
  const _WristEntry(
    this.left,
    this.right,
    this.reason,
    this.processingMs,
    this.received,
  );
}
