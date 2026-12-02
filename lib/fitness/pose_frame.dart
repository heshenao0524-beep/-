import 'dart:math' as math;

class PosePerson {
  final List<double> box, points;
  final double confidence;
  final int detectionIndex;
  const PosePerson(
    this.box,
    this.points,
    this.confidence, {
    this.detectionIndex = -1,
  });
  Map<String, dynamic> toPython(int id) => {
    'track_id': id,
    'confidence': confidence,
    'box': {'x1': box[0], 'y1': box[1], 'x2': box[2], 'y2': box[3]},
    'keypoints': {
      'x': [for (var i = 0; i < 17; i++) points[i * 3]],
      'y': [for (var i = 0; i < 17; i++) points[i * 3 + 1]],
      'visible': [for (var i = 0; i < 17; i++) points[i * 3 + 2]],
    },
  };
}

class PoseFrame {
  final int frameIndex, captureNs, width, height;
  final double timestamp;
  final List<PosePerson> people;
  const PoseFrame(
    this.frameIndex,
    this.captureNs,
    this.timestamp,
    this.width,
    this.height,
    this.people,
  );
  Map<String, dynamic> toMessage(PosePerson? selected) => {
    'frame_index': frameIndex,
    'capture_timestamp_ns': captureNs,
    'timestamp_sec': timestamp,
    'image_shape': [height, width],
    'people': selected == null
        ? <Map<String, dynamic>>[]
        : [selected.toPython(1)],
  };
}

class PoseFrameAdapter {
  int? _origin, _last;
  PoseFrame fromEvent(Map<String, dynamic> event) {
    // 节奏与同步计算使用相机采集时间，避免系统时钟调整及推理延迟的影响。
    final ns = event['captureTimestampNs'];
    final frameNum = event['analysisInputFrameIndex'];
    final width = event['imageWidth'];
    final height = event['imageHeight'];

    if (ns is! int ||
        ns < 0 ||
        frameNum is! int ||
        frameNum < 0 ||
        width is! num ||
        height is! num ||
        width <= 0 ||
        height <= 0) {
      throw const FormatException('缺少采集时间或图像尺寸');
    }

    if (_last != null && ns <= _last!) {
      throw const FormatException('采集时间倒退，请重新开始一组');
    }
    _origin ??= ns;
    _last = ns;
    final people = <PosePerson>[];
    final detections = event['detections'] as List? ?? const [];
    for (var index = 0; index < detections.length; index++) {
      final raw = detections[index];
      if (raw is! Map || raw['classIndex'] != 0) continue;
      final c = raw['confidence'], b = raw['boundingBox'], k = raw['keypoints'];
      if (c is! num ||
          !c.isFinite ||
          c < 0 ||
          c > 1 ||
          b is! Map ||
          k is! List ||
          k.length != 51) {
        continue;
      }
      final coords = [b['left'], b['top'], b['right'], b['bottom']];
      if (coords.any((v) => v is! num || !v.isFinite) ||
          k.any((v) => v is! num || !v.isFinite)) {
        continue;
      }
      final box = coords.map((v) => (v as num).toDouble()).toList();
      final points = k.map((v) => (v as num).toDouble()).toList();
      if (box[2] <= box[0] ||
          box[3] <= box[1] ||
          [
            for (var i = 0; i < 17; i++) points[i * 3 + 2],
          ].any((v) => v < 0 || v > 1)) {
        continue;
      }
      people.add(PosePerson(box, points, c.toDouble(), detectionIndex: index));
    }
    return PoseFrame(
      frameNum,
      ns,
      (ns - _origin!) / 1e9,
      width.toInt(),
      height.toInt(),
      people,
    );
  }
}

/// 跟踪同一组训练者；证据不足时保留最后可信的位置，不接纳遮挡者。
class TrainerLock {
  static const _lossGapSec = .25;
  static const _confirmSec = .33;
  static const _epsilon = 1e-9;

  PosePerson _last;
  double _lastTime;
  bool lost = false;

  bool _checkingReturn = false;
  PosePerson? _returnCandidate;
  double _returnSince = 0;
  double _returnLastSeen = 0;

  TrainerLock(this._last, this._lastTime);

  List<double> get box => _last.box;

  PosePerson? match(PoseFrame frame) {
    if (lost) return null;
    if (frame.timestamp - _lastTime > _lossGapSec + _epsilon) {
      lost = true;
      _checkingReturn = true;
      return null;
    }
    if (_checkingReturn) return _confirmReturn(frame);
    final candidate = _select(frame, recovering: false);
    if (candidate == null) {
      _checkingReturn = true;
      return null;
    }
    return _accept(candidate, frame.timestamp);
  }

  /// 画面里只有一人也必须与遮挡前的训练者相符，且连续通过确认。
  PosePerson? reacquire(PoseFrame frame) => _confirmReturn(frame);

  PosePerson? _confirmReturn(PoseFrame frame) {
    final candidate = _select(frame, recovering: true);
    if (candidate == null) {
      _returnCandidate = null;
      return null;
    }
    final previous = _returnCandidate;
    if (previous == null ||
        frame.timestamp - _returnLastSeen > _lossGapSec + _epsilon ||
        _plausibleOverlap(previous, candidate, recovering: true) == null) {
      _returnSince = frame.timestamp;
    }
    _returnCandidate = candidate;
    _returnLastSeen = frame.timestamp;
    if (frame.timestamp - _returnSince + _epsilon < _confirmSec) return null;
    return _accept(candidate, frame.timestamp);
  }

  PosePerson _accept(PosePerson candidate, double timestamp) {
    _last = candidate;
    _lastTime = timestamp;
    lost = false;
    _checkingReturn = false;
    _returnCandidate = null;
    return candidate;
  }

  PosePerson? _select(PoseFrame frame, {required bool recovering}) {
    final scored = <(PosePerson, double)>[
      for (final person in frame.people)
        if (_plausibleOverlap(_last, person, recovering: recovering)
            case final score?)
          (person, score),
    ]..sort((a, b) => b.$2.compareTo(a.$2));
    if (scored.isEmpty ||
        (scored.length > 1 && scored.first.$2 - scored[1].$2 < .15)) {
      return null;
    }
    return scored.first.$1;
  }

  static double? _plausibleOverlap(
    PosePerson reference,
    PosePerson candidate, {
    required bool recovering,
  }) {
    final a = reference.box, b = candidate.box;
    final aw = a[2] - a[0], ah = a[3] - a[1];
    final bw = b[2] - b[0], bh = b[3] - b[1];
    final widthRatio = bw / aw, heightRatio = bh / ah;
    if (widthRatio < .65 ||
        widthRatio > 1.55 ||
        heightRatio < .65 ||
        heightRatio > 1.55 ||
        (widthRatio > 1.22 && heightRatio > 1.22) ||
        (widthRatio < .78 && heightRatio < .78)) {
      return null;
    }

    final iw = math.max(0.0, math.min(a[2], b[2]) - math.max(a[0], b[0]));
    final ih = math.max(0.0, math.min(a[3], b[3]) - math.max(a[1], b[1]));
    final iou = iw * ih / (aw * ah + bw * bh - iw * ih);
    final dx = (a[0] + a[2] - b[0] - b[2]) / 2;
    final dy = (a[1] + a[3] - b[1] - b[3]) / 2;
    final diagonal = math.sqrt(aw * aw + ah * ah);
    if (iou < (recovering ? .35 : .2) ||
        math.sqrt(dx * dx + dy * dy) > (recovering ? .22 : .4) * diagonal) {
      return null;
    }

    // 手脚在做动作时变化很大，只对比可信的肩或髋。
    var hasReference = false;
    var hasSharedTorso = false;
    for (final (left, right) in const [(5, 6), (11, 12)]) {
      final before = _torsoPair(reference, left, right);
      if (before == null) continue;
      hasReference = true;
      final now = _torsoPair(candidate, left, right);
      if (now == null) continue;
      hasSharedTorso = true;

      final scale = now.span / before.span;
      final tx = now.x - before.x, ty = now.y - before.y;
      if (scale < (recovering ? .75 : .7) ||
          scale > (recovering ? 1.33 : 1.4) ||
          math.sqrt(tx * tx + ty * ty) > (recovering ? .12 : .18) * diagonal) {
        return null;
      }
    }
    // shortcut: 框与躯干只能验证连续性；同位置、同体型的人仍可能无法区分。
    if (!hasSharedTorso && (recovering || hasReference)) return null;
    return iou;
  }

  static ({double x, double y, double span})? _torsoPair(
    PosePerson person,
    int left,
    int right,
  ) {
    final points = person.points;
    final l = left * 3, r = right * 3;
    if (points.length <= r + 2 || points[l + 2] < .45 || points[r + 2] < .45) {
      return null;
    }
    final dx = points[l] - points[r], dy = points[l + 1] - points[r + 1];
    final span = math.sqrt(dx * dx + dy * dy);
    if (span < 1) return null;
    return (
      x: (points[l] + points[r]) / 2,
      y: (points[l + 1] + points[r + 1]) / 2,
      span: span,
    );
  }
}
