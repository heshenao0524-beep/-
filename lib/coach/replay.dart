import 'dart:convert';

import 'perception_event.dart';
import 'training_state.dart';

/// 回放脚本里的一步。[atMs] 是相对开头的毫秒。
sealed class ReplayStep {
  const ReplayStep(this.atMs);
  final int atMs;
}

class PerceptionStep extends ReplayStep {
  const PerceptionStep(super.atMs, this.event);
  final PerceptionEvent event;
}

/// 切换状态（模拟按钮或语音触发的流程跳转）。
class StateStep extends ReplayStep {
  const StateStep(super.atMs, this.state);
  final TrainingState state;
}

/// 用户说话的转写（预录音频的替身）。
class UserSaysStep extends ReplayStep {
  const UserSaysStep(super.atMs, this.text);
  final String text;
}

/// 一组结束。
class EndSetStep extends ReplayStep {
  const EndSetStep(super.atMs);
}

/// 从 JSON 读取回放脚本。格式：
/// ```json
/// [
///   {"t": 0, "state": "guiding"},
///   {"t": 1200, "peak": 1},
///   {"t": 1300, "error": "塌腕", "rep": 2, "side": "right"},
///   {"t": 5000, "says": "我膝盖有点疼"},
///   {"t": 9000, "endSet": true}
/// ]
/// ```
List<ReplayStep> parseReplay(String source) {
  final raw = jsonDecode(source);
  if (raw is! List) throw const FormatException('回放脚本必须是数组');
  final steps = <ReplayStep>[];
  for (final item in raw) {
    if (item is! Map) throw const FormatException('回放步骤必须是对象');
    final t = (item['t'] as num).toInt();
    if (item.containsKey('state')) {
      steps.add(StateStep(t, _state('${item['state']}')));
    } else if (item.containsKey('peak')) {
      steps.add(
        PerceptionStep(
          t,
          RepPhaseEvent(
            t,
            phase: RepPhase.peak,
            repIndex: (item['peak'] as num).toInt(),
            concentricMs: (item['concentricMs'] as num?)?.toInt(),
          ),
        ),
      );
    } else if (item.containsKey('end')) {
      steps.add(
        PerceptionStep(
          t,
          RepPhaseEvent(
            t,
            phase: RepPhase.end,
            repIndex: (item['end'] as num).toInt(),
          ),
        ),
      );
    } else if (item.containsKey('error')) {
      steps.add(
        PerceptionStep(
          t,
          FormErrorEvent(
            t,
            errorType: '${item['error']}',
            repIndex: (item['rep'] as num).toInt(),
            side: item['side'] as String?,
            confidence: (item['confidence'] as num?)?.toDouble() ?? 1.0,
          ),
        ),
      );
    } else if (item.containsKey('person')) {
      steps.add(
        PerceptionStep(t, PersonEvent(t, present: item['person'] == true)),
      );
    } else if (item.containsKey('says')) {
      steps.add(UserSaysStep(t, '${item['says']}'));
    } else if (item['endSet'] == true) {
      steps.add(EndSetStep(t));
    } else {
      throw FormatException('无法识别的回放步骤：$item');
    }
  }
  steps.sort((a, b) => a.atMs.compareTo(b.atMs));
  return steps;
}

TrainingState _state(String name) => TrainingState.values.firstWhere(
  (s) => s.name == name,
  orElse: () => throw FormatException('未知状态：$name'),
);
