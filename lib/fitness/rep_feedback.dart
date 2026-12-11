import 'dart:async';
import 'dart:collection';

import 'wrist_feedback_gate.dart';

final _punctuation = RegExp(r'[\p{P}\s]', unicode: true);

int correctionLength(String text) =>
    text.replaceAll(_punctuation, '').runes.length;

class RepCorrection {
  const RepCorrection({
    this.summary = '',
    this.details = const [],
    this.wrist,
    this.repId,
    this.wristNormalObserved = false,
    this.wristAlreadyObserved = false,
  });

  /// 这条纠错属于 SDK 的第几次动作（SDK 的编号，从 1 开始）。
  final int? repId;

  final String summary;
  final List<String> details;
  final WristAlert? wrist;

  /// 本次动作周期内腕部模型明确观测到正常中立手腕且未发生塌腕。
  /// 遮挡或不可评估时为 false，绝不把“没看见”当成“改好了”。
  final bool wristNormalObserved;

  /// Both affected sides (or the only affected side) already reached the live coach.
  final bool wristAlreadyObserved;

  String? get wristSpeech => switch ((wrist?.left, wrist?.right)) {
    (true, true) => '双腕保持中立',
    (true, _) => '左腕保持中立',
    (_, true) => '右腕保持中立',
    _ => null,
  };
}

typedef _CompletedRep = ({
  int repId,
  double start,
  double end,
  List<({String short, String detail})> corrections,
});

/// Combines final SDK checks and wrist evidence on the SDK capture timeline.
class RepFeedback {
  RepFeedback(this.onCorrection, {this.onWristSample});

  final void Function(RepCorrection) onCorrection;
  final bool Function(WristFeedbackUpdate)? onWristSample;
  final _wrists =
      Queue<
        ({double time, WristState left, WristState right, bool forwarded})
      >();
  _CompletedRep? _pending;
  Timer? _wait;
  int? _lastRepId;
  double? _wristThrough, _closedThrough;

  /// 当前是否正在等待异步腕部模型补齐本次动作末尾的采样（最长 300ms）。
  bool get isWaiting => _wait != null;

  /// 当前挂起待裁决的 SDK 动作编号。
  int? get pendingRepId => _pending?.repId;

  void observeWrist(double time, WristFeedbackUpdate update) {
    if ((_wristThrough != null && time <= _wristThrough!) ||
        (_closedThrough != null && time <= _closedThrough!)) {
      return;
    }
    _wristThrough = time;
    final forwarded = onWristSample?.call(update) ?? false;
    bool scored(WristState s) =>
        s == WristState.normal || s == WristState.dorsiflexion;
    if (scored(update.left) || scored(update.right)) {
      // The SDK retains at most 4096 processed pose frames for its endpoint windows.
      if (_wrists.length >= 4096) _wrists.removeFirst();
      _wrists.addLast((
        time: time,
        left: update.left,
        right: update.right,
        forwarded: forwarded,
      ));
    }
    final pending = _pending;
    if (pending != null && time >= pending.end) flush();
  }

  void finish(Map event, {bool waitForWrist = false}) {
    if (event['feedback_stage'] != 'final' ||
        !const {
          'complete_reversal_confirmed',
          'complete_settled_return',
        }.contains(event['status'])) {
      return;
    }
    final id = event['rep_id'];
    final start = (event['start'] as Map?)?['timestamp_sec'];
    final end = (event['end'] as Map?)?['timestamp_sec'];
    if (id is! int ||
        (_lastRepId != null && id <= _lastRepId!) ||
        start is! num ||
        end is! num ||
        !start.isFinite ||
        !end.isFinite ||
        end <= start) {
      return;
    }
    flush();
    _lastRepId = id;
    _pending = (
      repId: id,
      start: start.toDouble(),
      end: end.toDouble(),
      corrections: _ruleCorrections(event),
    );
    if (waitForWrist && (_wristThrough ?? -1) < end) {
      // The same-frame matcher also allows up to 300 ms for the async join.
      _wait = Timer(const Duration(milliseconds: 300), flush);
    } else {
      flush();
    }
  }

  void flush() {
    _wait?.cancel();
    _wait = null;
    final rep = _pending;
    if (rep == null) return;
    _pending = null;
    _closedThrough = rep.end;
    var left = false, right = false, leftNormal = false, rightNormal = false;
    var leftForwarded = false, rightForwarded = false;
    while (_wrists.isNotEmpty && _wrists.first.time <= rep.end) {
      final sample = _wrists.removeFirst();
      if (sample.time < rep.start) continue;
      final leftBad = sample.left == WristState.dorsiflexion;
      final rightBad = sample.right == WristState.dorsiflexion;
      left |= leftBad;
      right |= rightBad;
      leftNormal |= sample.left == WristState.normal;
      rightNormal |= sample.right == WristState.normal;
      leftForwarded |= leftBad && sample.forwarded;
      rightForwarded |= rightBad && sample.forwarded;
    }
    final wrist = left || right ? WristAlert(left: left, right: right) : null;
    final wristNormal = !left && !right && leftNormal && rightNormal;
    final wristText = RepCorrection(wrist: wrist).wristSpeech;
    final corrections = [
      if (wristText != null) (short: wristText, detail: wristText),
      ...rep.corrections,
    ];
    final shorts = <String>{};
    final details = <String>{};
    var length = 0;
    for (final entry in corrections) {
      details.add(entry.detail);
      if (shorts.contains(entry.short)) continue;
      final size = correctionLength(entry.short);
      if (size == 0 || length + size > 15) continue;
      shorts.add(entry.short);
      length += size;
    }
    onCorrection(
      RepCorrection(
        summary: shorts.isEmpty && details.isNotEmpty
            ? '请调整动作'
            : shorts.join('，'),
        details: List.unmodifiable(details),
        wrist: wrist,
        repId: rep.repId,
        wristNormalObserved: wristNormal,
        wristAlreadyObserved:
            wrist != null &&
            (!left || leftForwarded) &&
            (!right || rightForwarded),
      ),
    );
  }

  void reset() {
    _wait?.cancel();
    _wait = null;
    _pending = null;
    _lastRepId = null;
    _closedThrough = _wristThrough = null;
    _wrists.clear();
  }
}

List<({String short, String detail})> _ruleCorrections(Map event) {
  final details = event['completed_rep_corrections'] as Map? ?? const {};
  // Explicit order keeps the brief advice stable independently of SDK map order.
  const shortLabels = {
    'bilateral_sync': '双手同步',
    'tempo': '慢回位',
    'shoulder_tilt': '双肩放平',
    'shoulder_shrug': '放松肩膀',
    'open_range': '再打开一点',
    'close_range': '再夹紧一点',
    'elbow_height_open': '调整肘高',
    'elbow_flexion_compensation': '减少弯肘',
    'push_short': '再推到位',
    'elbow_rise': '手肘放低',
    'shrug_ratio': '放松肩膀',
  };
  final corrections = <({String short, String detail})>[];
  for (final id in {...shortLabels.keys, ...details.keys}) {
    final detail = details[id];
    if (detail is! String || detail.isEmpty) continue;
    final short = id == 'tempo' && event['rep_cycle'] == 'open_close_open'
        ? '打开慢一点'
        : shortLabels[id] ?? detail;
    corrections.add((short: short, detail: detail.trim()));
  }
  return corrections;
}
