import 'perception_event.dart';

/// 把 SDK 的逐帧结果转成 [PerceptionEvent]。
///
/// 顶点：用力相切到回位相的那一帧。直接读每帧的 `row['phase']`，
/// 比等 SDK 确认回位后才发的事件更早（SDK 有确认延迟）。
/// 做不到顶点时（相位标签缺失）退化为 `completed_reps` 增加时才报，即动作结束报数。
class SdkPerceptionAdapter {
  SdkPerceptionAdapter({
    required this.effortPhase,
    required this.returnPhase,
    this.personLostAfterMs = 5000,
  });

  /// 从动作配置里取相位标签。
  ///
  /// 配置里没写时，按 SDK 自己的默认值来（`packages/pec_fly_sdk` 的 config.dart）：
  /// 推类动作（rep_cycle 为 close_open_close 之外的“发力-回位”）是 PUSHING/RETURNING，
  /// 夹胸这类“打开-合拢-打开”是 CLOSING/OPENING。
  ///
  /// 真机问题：蝴蝶机夹胸是最早的动作，配置里没有 phase_labels，之前直接返回空，
  /// 教练整段不启用，首页“开始 AI 指导”显示教练不在线。
  static SdkPerceptionAdapter? fromAction(Map<String, dynamic> action) {
    final labels = _find(action, 'phase_labels');
    if (labels is List && labels.length == 2) {
      return SdkPerceptionAdapter(
        effortPhase: '${labels[0]}',
        returnPhase: '${labels[1]}',
      );
    }
    final cycle = '${_find(action, 'rep_cycle') ?? ''}';
    if (cycle == 'open_close_open') {
      return SdkPerceptionAdapter(
        effortPhase: 'CLOSING',
        returnPhase: 'OPENING',
      );
    }
    if (cycle.isNotEmpty) {
      return SdkPerceptionAdapter(
        effortPhase: 'PUSHING',
        returnPhase: 'RETURNING',
      );
    }
    return null;
  }

  final String effortPhase;
  final String returnPhase;
  final int personLostAfterMs;

  int _completed = 0;
  int _peaks = 0;

  /// 续做时已经做完的次数。识别器每次重建都从 0 数起，对外的次数要加上它。
  int _offset = 0;

  /// 暂停期间识别器收不到帧，恢复后下一帧只对齐基线，不产生顶点和动作结束。
  bool _resync = false;
  String? _lastPhase;
  int? _effortStartMs;
  int? _invalidSinceMs;
  bool _personLostSent = false;
  final _reported = <String>{};

  /// 暂停后恢复：丢弃暂停前未完成的那一次，下一帧重新对齐。
  void resync() {
    _resync = true;
    _lastPhase = null;
    _effortStartMs = null;
  }

  /// 他说数错了：对外的次数改成 [n]，之后接着往上。
  ///
  /// 以“SDK 已确认完成的次数”为基准，和训练页屏幕上的计数同一个口径
  /// （屏幕按 completed_reps 数）。用顶点数当基准的话，改的那一刻有一次动作做到一半，
  /// 屏幕和教练就会差一次。
  void correctCountTo(int n) {
    _offset = n - _completed;
    // 改之前的几次动作，迟到的纠错不能再记到新的编号上。
    _ignoreRepsUpTo = _completed;
  }

  /// 小于等于它的 SDK 次数编号是改次数之前的，不再处理。
  int _ignoreRepsUpTo = 0;

  void reset({int startFrom = 0}) {
    _offset = startFrom;
    _ignoreRepsUpTo = 0;
    _resync = false;
    _completed = 0;
    _peaks = 0;
    _lastPhase = null;
    _effortStartMs = null;
    _invalidSinceMs = null;
    _personLostSent = false;
    _reported.clear();
  }

  /// 处理一帧结果。[nowMs] 为单调时钟毫秒。
  List<PerceptionEvent> onFrame(Map<String, dynamic> result, int nowMs) {
    final out = <PerceptionEvent>[];
    final row = result['row'];
    if (row is! Map) return out;

    if (_resync) {
      // 恢复后的第一帧：只记下识别器当前次数作为基线。
      _resync = false;
      final c = result['completed_reps'];
      if (c is int) _completed = c;
      _peaks = _completed;
      _lastPhase = row['valid'] == true ? '${row['phase']}' : null;
      return out;
    }

    _trackPerson(row, nowMs, out);

    final phase = row['valid'] == true ? '${row['phase']}' : null;
    if (phase != null) {
      if (phase == effortPhase && _lastPhase != effortPhase) {
        _effortStartMs = nowMs;
        out.add(
          RepPhaseEvent(
            nowMs,
            phase: RepPhase.start,
            repIndex: _offset + _peaks + 1,
          ),
        );
      }
      // 用力相 -> 回位相：这一次动作的顶点。
      // 每一次动作最多报一个顶点，编号跟着 SDK 确认的次数走：真机上动作中途的抖动、
      // SDK 不认的半次，也会让相位来回翻，按翻转次数数会越数越多（屏幕 12 次时
      // 教练已经报到 17）。上一次还没被 SDK 确认，就不再报新的顶点。
      if (_lastPhase == effortPhase &&
          phase == returnPhase &&
          _peaks <= _completed) {
        _peaks = _completed + 1;
        final started = _effortStartMs;
        out.add(
          RepPhaseEvent(
            nowMs,
            phase: RepPhase.peak,
            repIndex: _offset + _peaks,
            concentricMs: started == null ? null : nowMs - started,
          ),
        );
      }
      _lastPhase = phase;
    }

    // SDK 确认完成一次动作：补一个 end。顶点没收到（相位缺失）时先补顶点。
    final completed = result['completed_reps'];
    if (completed is int && completed > _completed) {
      for (var rep = _completed + 1; rep <= completed; rep++) {
        if (_peaks < rep) {
          _peaks = rep;
          out.add(
            RepPhaseEvent(nowMs, phase: RepPhase.peak, repIndex: _offset + rep),
          );
        }
        out.add(
          RepPhaseEvent(nowMs, phase: RepPhase.end, repIndex: _offset + rep),
        );
      }
      _completed = completed;
    }

    _collectErrors(result, nowMs, out);
    _collectLiveErrors(result, nowMs, out);
    return out;
  }

  void _trackPerson(Map row, int nowMs, List<PerceptionEvent> out) {
    final valid = row['valid'] == true;
    if (valid) {
      _invalidSinceMs = null;
      if (_personLostSent) {
        _personLostSent = false;
        out.add(PersonEvent(nowMs, present: true));
      }
      return;
    }
    _invalidSinceMs ??= nowMs;
    final noPerson = row['reason'] == 'no_person';
    if (noPerson &&
        !_personLostSent &&
        nowMs - _invalidSinceMs! >= personLostAfterMs) {
      _personLostSent = true;
      out.add(PersonEvent(nowMs, present: false));
    }
  }

  /// 只取已经发生的规则失败。同一次动作、同一类错误只发一次。
  void _collectErrors(Map<String, dynamic> result, int nowMs, List out) {
    final events = result['events'];
    if (events is! List) return;
    for (final e in events) {
      if (e is! Map || e['feedback_stage'] != 'final') continue;
      final repId = e['rep_id'];
      final corrections = e['completed_rep_corrections'];
      if (repId is! int || corrections is! Map) continue;
      if (repId <= _ignoreRepsUpTo) continue;
      for (final id in corrections.keys) {
        final key = '$repId:${errorLabel('$id')}';
        if (!_reported.add(key)) continue;
        out.add(
          FormErrorEvent(
            nowMs,
            errorType: errorLabel('$id'),
            repIndex: _offset + repId,
            side: _sideFromMessage('${corrections[id]}'),
          ),
        );
      }
    }
  }

  /// SDK 每帧给出的组中实时提示（`errors`）。动作没做完时就能发现的问题，
  /// 比如肩部倾斜、耸肩、肘代偿，不用等这一次动作结束。
  ///
  /// 和动作结束的汇总共用同一份“已报过”的记录。同一个错误 SDK 会连续多帧重复给出，
  /// 同一次动作同一类错误只发一次。
  void _collectLiveErrors(Map<String, dynamic> result, int nowMs, List out) {
    final errors = result['errors'];
    if (errors is! List) return;
    for (final e in errors) {
      if (e is! Map) continue;
      final code = '${e['code'] ?? ''}';
      // 开始前的坐姿提示不是动作错误，不进纠错。
      if (code.isEmpty || code == 'setup') continue;
      final repId = e['repId'];
      if (repId is! int || repId <= _ignoreRepsUpTo) continue;
      final label = errorLabel(code);
      // 和动作结束的汇总去重：同一次动作同一个说法不重复发。
      if (!_reported.add('$repId:$label')) continue;
      out.add(
        FormErrorEvent(
          nowMs,
          errorType: label,
          repIndex: _offset + repId,
          side: _sideOf(e['side'], '${e['message'] ?? ''}'),
        ),
      );
    }
  }

  /// `side` 可能是 left/right，也可能是 high/low（肘高偏高偏低，不是左右）或空。
  static String? _sideOf(Object? side, String message) {
    if (side == 'left' || side == 'right') return '$side';
    return _sideFromMessage(message);
  }

  /// 从规则自带的中文提示里取左右。SDK 的提示用解剖学上的左右。
  static String? _sideFromMessage(String m) {
    final l = m.contains('左');
    final r = m.contains('右');
    if (l == r) return null; // 都没有或都有（双侧）
    return l ? 'left' : 'right';
  }

  /// 塌腕来自腕部模型，不走 SDK 规则；动作结束时由页面传入。
  ///
  /// [repId] 是 SDK 的动作编号，这里换算成对外的次数。
  /// 左右都塌时不分侧。同一次动作只发一次；两只手都没塌返回空。
  FormErrorEvent? wristError(
    int nowMs, {
    required int repId,
    bool? left,
    bool? right,
  }) {
    if (left != true && right != true) return null;
    if (repId <= _ignoreRepsUpTo) return null;
    if (!_reported.add('$repId:塌腕')) return null;
    final side = (left == true && right == true)
        ? null
        : (left == true ? 'left' : 'right');
    return FormErrorEvent(
      nowMs,
      errorType: '塌腕',
      repIndex: _offset + repId,
      side: side,
    );
  }

  /// SDK 规则 id 转成中文描述。观察里不能出现英文标识符，
  /// 否则教练可能念出来，也会命中泄露检测。未登记的规则用通用说法。
  static String errorLabel(String id) => _labels[id] ?? '动作不到位';

  static const _labels = {
    // 以下是各动作规则文件里实际出现的全部规则 id。
    'return_range': '回位不到位',
    'torso_lateral_motion': '身体左右晃',
    'elbow_trajectory': '手肘轨迹不对',
    'raise_short': '没抬到位',
    'raise_over': '抬得过高',
    'front_raise': '手臂往前举了',
    'open_over': '打开过大',
    'press_short': '没推到位',
    'lower_too_deep': '放得太低',
    'elbow_back': '手肘往后送',
    'bilateral_sync': '双手不同步',
    'tempo': '节奏太快',
    'shoulder_tilt': '双肩不平',
    'shoulder_shrug': '耸肩',
    'shrug_ratio': '耸肩',
    'open_range': '打开幅度不够',
    'close_range': '夹紧不够',
    'elbow_height_open': '手肘高度不对',
    'elbow_flexion_compensation': '手肘弯太多',
    'push_short': '没推到位',
    'elbow_rise': '手肘抬高',
  };

  static Object? _find(Object? o, String key) {
    if (o is Map) {
      if (o.containsKey(key)) return o[key];
      for (final v in o.values) {
        final r = _find(v, key);
        if (r != null) return r;
      }
    } else if (o is List) {
      for (final v in o) {
        final r = _find(v, key);
        if (r != null) return r;
      }
    }
    return null;
  }
}
