/// Detailed samples update the running task. A change in what the sensor sees
/// also gives the foreground coach a fresh result to consider.
typedef MotionSample = ({String progress, String? result});

class MotionObservation {
  String? _phase, _lastProgress, _lastChange;
  int? _sampledAt;
  double? _left, _right;
  double? _phaseSince;

  void reset() {
    _phase = _lastProgress = _lastChange = null;
    _left = _right = null;
    _sampledAt = null;
    _phaseSince = null;
  }

  MotionSample? sample({
    required Map row,
    required String exercise,
    required int set,
    required int completed,
    required int nowMs,
    required String phase,
    required List<String> verdicts,
    List<String> context = const [],
    bool countAloud = false,
  }) {
    final valid = row['valid'] == true;
    final stage = valid ? phase : '画面不可评估';
    if (_phase == stage &&
        verdicts.isEmpty &&
        context.isEmpty &&
        nowMs - (_sampledAt ?? 0) < 480) {
      return null;
    }
    final timestamp = row['timestamp_sec'];
    final captured = valid && timestamp is num && timestamp.isFinite
        ? timestamp.toDouble()
        : null;
    if (_phase != stage ||
        _phaseSince == null ||
        captured == null ||
        captured < _phaseSince!) {
      _phaseSince = captured;
    }
    _phase = stage;
    _sampledAt = nowMs;
    double? read(String key) {
      final n = row[key];
      return valid && n is num && n.isFinite ? n.toDouble() : null;
    }

    String? direction(double? current, double? last) {
      if (current == null || last == null) return null;
      // q is a calibrated travel coordinate; ignore its last decimal's jitter.
      if ((current - last).abs() < .02) return '暂时没动';
      return current > last ? '往发力方向移动' : '往回收';
    }

    final left = read('q_left'), right = read('q_right');
    final l = direction(left, _left), r = direction(right, _right);
    _left = left;
    _right = right;
    final geometry = valid ? _geometry(row) : '';
    final change = [
      '$exercise 第$set组，已完成$completed次，$stage',
      if (l != null) '左侧$l',
      if (r != null) '右侧$r',
    ].join('，');
    final progress = [
      change,
      if (captured != null && (stage == '发力' || stage == '回位'))
        '本段$stage已观测${(captured - _phaseSince!).toStringAsFixed(1)}秒',
      if (geometry.isNotEmpty) '当前画面测量（只作动作背景）：$geometry',
      if (left != null) '左侧行程 ${left.toStringAsFixed(2)}',
      if (right != null) '右侧行程 ${right.toStringAsFixed(2)}',
      if (left == null && right == null && read('q') != null)
        '行程 ${read('q')!.toStringAsFixed(2)}',
      if (countAloud) '用户希望逐次报数',
      ...context,
      ...verdicts,
    ].join('。');
    if (progress == _lastProgress && verdicts.isEmpty) return null;
    _lastProgress = progress;
    final signature = '$change|$geometry';
    final newResult = signature != _lastChange || verdicts.isNotEmpty;
    _lastChange = signature;
    // Warm-up / an unscorable frame cannot establish that the person has moved.
    final hasFinding =
        verdicts.isNotEmpty || (valid && (stage == '发力' || stage == '回位'));
    return (
      progress: progress,
      result: newResult && hasFinding ? [change, ...verdicts].join('。') : null,
    );
  }
}

/// Current camera-plane measurements only. Decision thresholds and per-rep
/// aggregate verdicts belong to the SDK. Group identical physical measures.
String _geometry(Map row) {
  final facts = <String>[];
  String? value(Object? n, int digits) =>
      n is num && n.isFinite ? n.toStringAsFixed(digits) : null;
  void sides(String label, Object? left, Object? right, {int digits = 2}) {
    final l = value(left, digits), r = value(right, digits);
    if (l == null && r == null) return;
    facts.add(
      '$label${[if (l != null) '左$l', if (r != null) '右$r'].join('、')}',
    );
  }

  final angle = row['shoulder_tilt_angle_deg'];
  if (row['shoulder_tilt_observed'] == true && angle is num && angle.isFinite) {
    facts.add('双肩相对躯干倾斜约${angle.abs().round()}度');
  }
  final opening = row['opening_angles_deg'];
  if (opening is Map) {
    sides('打开角度（度）', opening['left'], opening['right'], digits: 0);
  }
  sides(
    '肘关节角度（度）',
    row['left_elbow_angle_deg'],
    row['right_elbow_angle_deg'],
    digits: 0,
  );
  final height = row['elbow_height_geometry'];
  if (height is Map) {
    sides(
      '肘相对肩线偏移（像素）',
      height['left']?['offset_px'],
      height['right']?['offset_px'],
      digits: 0,
    );
  }
  final shrug = row['shoulder_shrug'];
  if (shrug is Map && shrug['observed'] == true) {
    sides(
      '肩相对基线上移（像素）',
      shrug['left_elevation_px'],
      shrug['right_elevation_px'],
      digits: 0,
    );
  }
  final metrics = row['motion_metrics'];
  if (metrics is Map) {
    const labels = {
      'arm_straightness': '手臂伸直比例',
      'wrist_rise_over_torso': '腕相对肩高度（躯干长度比）',
      'elbow_rise_over_torso': '肘相对肩高度（躯干长度比）',
      'upper_arm_over_shoulder_width': '画面上臂长度（肩宽比）',
      'shoulder_elevation_over_torso': '肩髋高度差（躯干长度比）',
    };
    for (final entry in metrics.entries) {
      final pair = entry.value;
      if (pair is! Map) continue;
      if (entry.key == 'wrist_gap_over_shoulder_width') {
        final gap = value(pair['left'], 2);
        if (gap != null) facts.add('双腕间距为肩宽的$gap倍');
      } else if (labels[entry.key] case final label?) {
        sides(label, pair['left'], pair['right']);
      }
    }
  }
  return facts.join('，');
}
