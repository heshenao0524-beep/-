import 'dart:convert';

import 'package:flutter_lina/coach/perception_event.dart';
import 'package:flutter_lina/coach/training_state.dart';
import 'package:flutter_lina/coach/orchestrator.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';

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

/// 回放结果：用于验收断言。
class ReplayReport {
  int droppedFormErrors = 0;
  final List<String> userSaid = [];
  final List<TrainingState> states = [];
}

/// 把回放脚本灌进编排器。
///
/// 默认不等真实时间（测试用）。[sleep] 传入真实等待可做实时回放。
class ReplayRunner {
  ReplayRunner({
    required this.orchestrator,
    required this.machine,
    this.onUserSays,
    this.sleep,
  });

  final Orchestrator orchestrator;
  final TrainingStateMachine machine;

  /// 用户说话的处理（例如安全词识别、意图识别）。M4 接入。
  final void Function(String text)? onUserSays;
  final Future<void> Function(Duration)? sleep;

  Future<ReplayReport> run(List<ReplayStep> steps) async {
    final report = ReplayReport();
    var last = 0;
    for (final step in steps) {
      final gap = step.atMs - last;
      final wait = sleep;
      if (wait != null && gap > 0) await wait(Duration(milliseconds: gap));
      last = step.atMs;
      switch (step) {
        case PerceptionStep():
          orchestrator.onPerception(step.event);
        case StateStep():
          if (machine.tryGo(step.state)) {
            report.states.add(step.state);
            if (step.state == TrainingState.guiding) {
              // 进入新一组时重置本组统计，保留目标次数。
              orchestrator.startSet(targetReps: orchestrator.targetReps);
            }
          }
        case UserSaysStep():
          report.userSaid.add(step.text);
          onUserSays?.call(step.text);
        case EndSetStep():
          orchestrator.endSet();
      }
    }
    report.droppedFormErrors = orchestrator.droppedFormErrors;
    return report;
  }
}
