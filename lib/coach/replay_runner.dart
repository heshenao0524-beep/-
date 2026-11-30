import 'orchestrator.dart';
import 'replay.dart';
import 'training_state.dart';
import 'training_state_machine.dart';

/// 回放结果：用于验收断言。
class ReplayReport {
  int observationsSent = 0;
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
