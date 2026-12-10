/// Detailed samples update the running task. A change in what the sensor sees
/// also gives the foreground coach a fresh result to consider.
typedef MotionSample = ({String progress, String? result});

class MotionObservation {
  String? _phase, _lastProgress, _lastChange;
  int? _sampledAt;
  double? _left, _right;

  void reset() {
    _phase = _lastProgress = _lastChange = null;
    _left = _right = null;
    _sampledAt = null;
  }

  MotionSample? sample({
    required Map row,
    required String exercise,
    required int set,
    required int completed,
    required int nowMs,
    required String phase,
    required List<String> verdicts,
    bool countAloud = false,
  }) {
    final valid = row['valid'] == true;
    final stage = valid ? phase : '画面不可评估';
    if (_phase == stage &&
        verdicts.isEmpty &&
        nowMs - (_sampledAt ?? 0) < 480) {
      return null;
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
    final change = [
      '$exercise 第$set组，已完成$completed次，$stage',
      if (l != null) '左侧$l',
      if (r != null) '右侧$r',
    ].join('，');
    final progress = [
      change,
      if (left != null) '左侧行程 ${left.toStringAsFixed(2)}',
      if (right != null) '右侧行程 ${right.toStringAsFixed(2)}',
      if (left == null && right == null && read('q') != null)
        '行程 ${read('q')!.toStringAsFixed(2)}',
      if (countAloud) '用户希望逐次报数',
      ...verdicts,
    ].join('。');
    if (progress == _lastProgress && verdicts.isEmpty) return null;
    _lastProgress = progress;
    final newResult = change != _lastChange || verdicts.isNotEmpty;
    _lastChange = change;
    // Warm-up / an unscorable frame cannot establish that the person has moved.
    final hasFinding =
        valid && (stage == '发力' || stage == '回位' || verdicts.isNotEmpty);
    return (
      progress: progress,
      result: newResult && hasFinding ? [change, ...verdicts].join('。') : null,
    );
  }
}
