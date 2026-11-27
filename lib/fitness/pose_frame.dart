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

// One selected trainee per set. Ambiguous association never changes identity.
class TrainerLock {
  PosePerson _last;
  double _lastTime;
  bool lost = false;
  TrainerLock(this._last, this._lastTime);
  List<double> get box => _last.box;
  PosePerson? match(PoseFrame frame) {
    if (lost) return null;
    if (frame.timestamp - _lastTime > 0.25 + 1e-9) {
      lost = true;
      return null;
    }
    final scored = <(PosePerson, double)>[];
    for (final person in frame.people) {
      final a = _last.box, b = person.box;
      final aw = a[2] - a[0],
          ah = a[3] - a[1],
          bw = b[2] - b[0],
          bh = b[3] - b[1];
      final iw = math.max(0.0, math.min(a[2], b[2]) - math.max(a[0], b[0]));
      final ih = math.max(0.0, math.min(a[3], b[3]) - math.max(a[1], b[1]));
      final iou = iw * ih / (aw * ah + bw * bh - iw * ih);
      final dx = (a[0] + a[2] - b[0] - b[2]) / 2,
          dy = (a[1] + a[3] - b[1] - b[3]) / 2;
      if (iou >= 0.2 &&
          bw / aw >= 0.65 &&
          bw / aw <= 1.55 &&
          bh / ah >= 0.65 &&
          bh / ah <= 1.55 &&
          math.sqrt(dx * dx + dy * dy) <= 0.4 * math.sqrt(aw * aw + ah * ah)) {
        scored.add((person, iou));
      }
    }
    scored.sort((a, b) => b.$2.compareTo(a.$2));
    if (scored.isEmpty ||
        (scored.length > 1 && scored.first.$2 - scored[1].$2 < 0.15)) {
      return null;
    }
    _last = scored.first.$1;
    _lastTime = frame.timestamp;
    return _last;
  }

  /// 丢失后重新找回：画面里只有一个人，或者有一个人明显在原来的位置附近，就认他。
  ///
  /// 人离开画面一下（挪手机、坐上器械、手挡镜头）是训练里常有的事，不能因此
  /// 换人或者结束这一组。找回后 [lost] 复位，接着跟踪。
  PosePerson? reacquire(PoseFrame frame) {
    if (frame.people.isEmpty) return null;
    PosePerson? best;
    var bestScore = 0.0;
    final a = _last.box;
    final aw = a[2] - a[0], ah = a[3] - a[1];
    for (final p in frame.people) {
      final b = p.box;
      final bw = b[2] - b[0], bh = b[3] - b[1];
      final iw = math.max(0.0, math.min(a[2], b[2]) - math.max(a[0], b[0]));
      final ih = math.max(0.0, math.min(a[3], b[3]) - math.max(a[1], b[1]));
      final iou = iw * ih / (aw * ah + bw * bh - iw * ih);
      if (iou > bestScore) {
        bestScore = iou;
        best = p;
      }
    }
    final pick = frame.people.length == 1
        ? frame.people.single
        : (bestScore >= 0.3 ? best : null);
    if (pick == null) return null;
    _last = pick;
    _lastTime = frame.timestamp;
    lost = false;
    return pick;
  }
}
