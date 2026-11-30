// Typed per-frame row and endpoint models for the native-Dart evaluator, replacing the dynamic maps
// the legacy port threaded through history/sample/endpoint dicts. Field names mirror the baseline
// output keys so the serialized result stays byte-compatible; serialization lives in the session.
import '../numeric/scalars.dart';
import 'geometry.dart';
import 'shoulder_shrug.dart';

/// One processed frame retained in the bounded history deque.
class HistoryRow {
  final int frameIndex;
  final double timestampSec;
  final int trackId;

  bool valid;
  String reason;

  /// 本帧主关键点（肩+腕）置信度均值；目标缺失或无有限置信度时为 null（绝不造数）。
  /// 供有效重复计次的 confidence_min 闸门在重复区间上求平均。
  double? meanKeypointConfidence;
  double? dRaw;
  double? dFiltered;
  double? q;
  double? qLeft;
  double? qRight;
  List<({Vec2 offset, double? armLength, double? straightness})>? countingWrists;
  int seen;
  int good;

  List<double>? openingPose; // flat 8 (4 pts × 2) shoulder-relative projected
  List<Vec2>? armReferenceSample; // 6 arm points (current raw pose)
  Map<String, double?>? openingAnglesDeg;
  double? leftElbowAngleDeg;
  double? rightElbowAngleDeg;
  double? elbowFlexionProgress;
  Map<String, ElbowHeightGeometry?>? elbowHeightGeometry;

  /// Per-frame values of the enabled `metric_threshold` rules: rule name -> {left,right} value.
  /// Null entries mean "not reliably observed this frame", never zero.
  Map<String, Map<String, double?>>? metricValues;

  // Shoulder-tilt per-frame fields (filled by the shoulder rule each frame when enabled).
  Map<String, Object?>? shoulderTilt;
  ShrugObservation? shoulderShrug;

  // Whether the opening reference was first captured on THIS frame (referenceBefore==null && now!=null).
  bool openReferenceCaptured = false;

  // Live closing-phase shoulder feedback written by _updateShoulderFeedback AFTER the row was stored
  // in history. The baseline stores a COPY of the row in history before this runs, so these overlay
  // values appear only on the returned (current-frame) row, never on the history/endpoint copies.
  String? liveShoulderResult;
  double? liveShoulderProgress;

  String phase;

  HistoryRow({
    required this.frameIndex,
    required this.timestampSec,
    required this.trackId,
    this.valid = false,
    this.reason = 'target_not_tracked',
    this.dRaw,
    this.dFiltered,
    this.q,
    this.qLeft,
    this.qRight,
    this.seen = 0,
    this.good = 0,
    this.openingPose,
    this.armReferenceSample,
    this.openingAnglesDeg,
    this.leftElbowAngleDeg,
    this.rightElbowAngleDeg,
    this.elbowFlexionProgress,
    this.elbowHeightGeometry,
    this.shoulderTilt,
    this.phase = 'UNKNOWN',
  });
}

/// A candidate opening pose observed this frame (median-of-raw arm), before it is frozen as the set
/// reference. `rawPose` is a 6-point arm array flattened to 12 doubles; `currentPose` is the latest
/// raw arm (also 12). Mirrors the legacy `open_candidate` dict.
class OpenCandidate {
  List<Vec2> rawPose; // 6 arm points [LS,LE,LW,RS,RE,RW]
  final int frameIndex;
  final double timestampSec;
  int samples;
  List<Vec2>? currentPose;
  OpenCandidate({
    required this.rawPose,
    required this.frameIndex,
    required this.timestampSec,
    required this.samples,
    this.currentPose,
  });
}

/// The frozen opening-pose reference for a set. Mirrors the legacy `open_reference` dict.
class OpenReference {
  final List<Vec2> rawPose; // 6 arm points
  final int frameIndex;
  final double timestampSec;
  final int samples;
  final List<Vec2>? currentPose;
  final String view;
  final String source;
  final String scope; // 'initial_target' | 'observed_open_only'
  final String capturePhase;
  OpenReference({
    required this.rawPose,
    required this.frameIndex,
    required this.timestampSec,
    required this.samples,
    this.currentPose,
    required this.view,
    required this.source,
    required this.scope,
    required this.capturePhase,
  });
}

/// A fixed-reference shoulder posture captured at setup, for the hips-missing fallback tilt path.
class ShoulderReference {
  final Vec2 up;
  final Vec2 center;
  final double width;
  final Vec2? nose;
  ShoulderReference(this.up, this.center, this.width, this.nose);
}

/// A completed/previewed repetition event. Carries the endpoints, metrics, and per-rule verdicts the
/// output exposes. Serialized to the baseline event Map shape at the session boundary.
class RepEvent {
  final int repId;
  final int completedReps;
  final double? emittedAtSec;
  final String feedbackStage; // 'in_progress' | 'final'
  final int trackId;
  final String status;
  final Endpoint? startEp;
  final Endpoint? openEp;
  final Endpoint? closeEp;
  final Endpoint? endEp;
  final String repCycle;
  final double observationCoverage;
  final Map<String, Map<String, Object?>> rules;
  final Map<String, Object?> metrics;
  final String mode;
  final bool productionErrorFeedbackEnabled;
  final Map<String, Object?> normalization;
  final String progressScope;
  final OpenReference? openReference;
  RepEvent({
    required this.repId,
    required this.completedReps,
    required this.emittedAtSec,
    required this.feedbackStage,
    required this.trackId,
    required this.status,
    required this.startEp,
    required this.openEp,
    required this.closeEp,
    required this.endEp,
    required this.repCycle,
    required this.observationCoverage,
    required this.rules,
    required this.metrics,
    required this.mode,
    required this.productionErrorFeedbackEnabled,
    required this.normalization,
    required this.progressScope,
    required this.openReference,
  });
}

/// A confirmed/tentative motion endpoint (open/close), aggregated over the ±radius neighborhood.
class Endpoint {
  final int frameIndex;
  final double timestampSec;
  final int seen;
  final int good;
  final bool sampleValid;
  final String kind; // 'open' | 'close'
  double? dFiltered;
  double? q;
  final bool observed;
  final bool confirmedReversal;
  final int windowSamples;
  final List<double>? openingPose;
  final bool openingPoseObserved;
  String? confirmation; // 'settled_return' when a near-return settle confirmed it
  final HistoryRow? sourceRow; // the sample row this endpoint aggregated from (baseline spreads {**sample})
  final Map<String, Object?>? frozenShoulderTilt; // shoulderTilt snapshot at endpoint-creation time

  Endpoint({
    required this.frameIndex,
    required this.timestampSec,
    required this.seen,
    required this.good,
    required this.sampleValid,
    required this.kind,
    required this.dFiltered,
    required this.q,
    required this.observed,
    required this.confirmedReversal,
    required this.windowSamples,
    required this.openingPose,
    required this.openingPoseObserved,
    this.confirmation,
    this.sourceRow,
    this.frozenShoulderTilt,
  });
}
