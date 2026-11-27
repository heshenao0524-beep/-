import 'dart:async';

import '../utils/lina_log.dart';
import '../voice/realtime/realtime_bridge.dart';
import 'coach_config.dart';
import 'orchestrator.dart';
import 'perception_event.dart';
import 'safety_keywords.dart';
import 'screen_awake.dart';
import 'training_state.dart';
import 'training_state_machine.dart';

/// 训练页与教练之间的唯一入口。页面只做三件事：
/// 把感知事件交给 [onPerception]、把按钮交给 [startSet]/[pause]/[resume]/[endSet]、
/// 在销毁时 [dispose]。
class CoachSession {
  CoachSession({
    required this.bridge,
    required this.machine,
    required this.orchestrator,
    ScreenAwake? screenAwake,
    this.config = const CoachConfig(),
    this.onSafety,
    this.onStateChanged,
  }) : _awake = screenAwake ?? ScreenAwake() {
    _events = bridge.events.listen(_onBridgeEvent);
    machine.addListener((from, to) {
      // 状态变了，之前问过的“要不要结束”就不算数了。
      _finishAskedAtTurn = null;
      _applyListenMode(to);
      unawaited(_awake.update(to));
      onStateChanged?.call(to);
    });
  }

  final RealtimeBridge bridge;
  final TrainingStateMachine machine;
  final Orchestrator orchestrator;
  final CoachConfig config;
  final ScreenAwake _awake;

  /// 用户说疼等安全词时回调，用于记入报告和统一记忆。
  final void Function(String userText)? onSafety;
  final void Function(TrainingState state)? onStateChanged;

  late final StreamSubscription<BridgeEvent> _events;
  bool _safetyActive = false;

  bool get safetyActive => _safetyActive;

  /// 感知事件入口。
  void onPerception(PerceptionEvent e) {
    if (_safetyActive) return; // 说疼之后暂停计数
    final before = orchestrator.droppedFormErrors;
    orchestrator.onPerception(e);
    if (e is FormErrorEvent && orchestrator.droppedFormErrors == before) {
      onErrorRecorded?.call(e.errorType, e.repIndex);
    }
  }

  /// 点“开始实时指导”后：进入 opening，发开场观察，让教练开口。
  ///
  /// [afterOpening] 为 true 时（开场话说完或超时）进入 ready 等用户确认。
  /// 开场说完以教练音频结束为准；兜底用 [openingTimeout]，避免用户一直卡在 opening。
  void begin({
    required String exerciseName,
    required bool firstExerciseOfDay,
    required int targetReps,
    required int totalSets,
    String? nickname,
    String? partOfDay,
    String? todayBodyPart,
    String? lastTimeNote,
    String? bodyStatusNote,
    bool firstTimeUser = false,
    Duration openingTimeout = const Duration(seconds: 20),
  }) {
    if (machine.state == TrainingState.noSession) {
      machine.tryGo(TrainingState.opening);
    }
    if (machine.state != TrainingState.opening) return;
    orchestrator.targetReps = targetReps;
    _openingTimer?.cancel();
    _openingTimer = Timer(openingTimeout, _finishOpening);
    bridge.sendObservation(
      orchestrator.builder.opening(
        exerciseName: exerciseName,
        firstExerciseOfDay: firstExerciseOfDay,
        targetReps: targetReps,
        totalSets: totalSets,
        nickname: nickname,
        partOfDay: partOfDay,
        todayBodyPart: todayBodyPart,
        lastTimeNote: lastTimeNote,
        bodyStatusNote: bodyStatusNote,
        firstTimeUser: firstTimeUser,
      ),
      respond: true,
      priority: ObservationPriority.high,
    );
  }

  Timer? _openingTimer;
  bool _seenWhileOpening = false;

  void _finishOpening() {
    _openingTimer?.cancel();
    _openingTimer = null;
    machine.tryGo(TrainingState.ready);
    if (_seenWhileOpening) {
      _seenWhileOpening = false;
      personSeen();
    }
  }

  /// 按钮或语音：开始一组。
  void startSet({
    required int targetReps,
    double? weightKg,
    bool continuing = false,
  }) {
    _safetyActive = false;
    _reviewUsed = false;
    // 用户可能在开场话没说完时就开始了：直接结束开场，不让他等。
    if (machine.state == TrainingState.opening) _finishOpening();
    if (machine.state == TrainingState.review ||
        machine.state == TrainingState.ready ||
        machine.state == TrainingState.setEnd) {
      machine.tryGo(TrainingState.countdown);
    }
    orchestrator.startSet(
      targetReps: targetReps,
      weightKg: weightKg,
      continuing: continuing,
    );
  }

  /// 倒计时结束，进入组中。
  void beginSetNow() => machine.tryGo(TrainingState.inSet);

  void endSet({bool clean = false, int? reps}) {
    // 暂停着就结束这一组：先回到组中，否则状态机进不了“一组结束”，教练收不到收尾。
    if (machine.state == TrainingState.paused) machine.resume();
    orchestrator.endSet(clean: clean, reps: reps);
  }

  /// 一组结束后进入复盘页（教练收尾播完之后由页面调用）。
  void enterReview() => machine.tryGo(TrainingState.review);

  /// 休息还剩不多：像真人教练一样提醒他准备下一组。教练其余时间在休息里保持安静。
  void restEnding({required int secondsLeft, required String next}) {
    if (machine.state != TrainingState.review) return;
    bridge.sendObservation(
      '[观察] 休息还剩约$secondsLeft秒，接下来是$next\n'
      '[需要回应] 一句话提醒他准备好，口语，不要报倒计时数字，不要说“系统”',
      respond: true,
      priority: ObservationPriority.high,
      maxOutputTokens: 40,
    );
  }

  /// 镜头里看到他了，等他说准备好。
  void personSeen() {
    final s = machine.state;
    // 开场白还在说：不打断它（真机上两条回复撞在一起，后一条把观察念了出来）。
    // 开场说完再说“看到你了”。
    if (s == TrainingState.opening) _seenWhileOpening = true;
    if (s != TrainingState.ready) return;
    bridge.sendObservation(
      '[观察] 镜头里看到他了，位置可以，还没开始\n'
      '[需要回应] 一句话：看到他了，准备好就跟你说（或点开始），你喊开始',
      respond: true,
      priority: ObservationPriority.high,
      maxOutputTokens: 40,
    );
  }

  /// 他离开画面 / 回来了（这一组没结束）。像真人教练一样招呼他，次数不清零。
  void personAway(bool away) {
    if (machine.state != TrainingState.inSet) return;
    bridge.sendObservation(
      away
          ? '[观察] 镜头里看不到他了（第${orchestrator.repCount}次之后），这一组还没结束，计数停着\n'
                '[需要回应] 一句话招呼他回到镜头前，不着急'
          : '[观察] 他回到镜头前了，从第${orchestrator.repCount + 1}次接着数\n'
                '[需要回应] 简短接上，让他接着做',
      respond: true,
      priority: ObservationPriority.high,
      maxOutputTokens: 40,
    );
  }

  /// 这一组刚开始就停了，不算：回到准备状态重新来。
  void redoSet({int reps = 0}) {
    machine.tryGo(TrainingState.setEnd);
    machine.tryGo(TrainingState.review);
    machine.tryGo(TrainingState.ready);
    bridge.sendObservation(
      '[观察] 这一组只做了$reps次就停了，不算一组，页面回到准备状态，不进复盘页\n'
      '[需要回应] 一句话，让他准备好再开始',
      respond: true,
      priority: ObservationPriority.high,
      maxOutputTokens: 50,
    );
  }

  void pause() => machine.pause();
  void resume() => machine.resume();

  /// 用户安全意图：任何有会话的状态都生效，立即打断当前语音。
  void _handleSafety(String text) {
    if (!machine.state.hasSession) return;
    _safetyActive = true;
    bridge.cancelCurrentResponse();
    onSafety?.call(text);
    bridge.sendObservation(
      '[观察] 他刚才说：$text。这可能是疼痛或不适\n'
      '[需要回应] 立刻建议他停下，关心他的情况，不要鼓励坚持',
      respond: true,
      priority: ObservationPriority.safety,
      maxOutputTokens: 80,
    );
  }

  /// 他在训练中说了话。
  ///
  /// 真人教练会先听人说话，报数可以晚一拍。所以他说话这一轮优先级高于报数：
  /// 报数会让位，她先回应他。她自己判断怎么回（简短回答、照做、或者顺手报个数），
  /// 我们只告诉她现在在什么阶段。复盘和暂停时也回应，只是不催他开始。
  void _answerUser(String text) {
    final t = text.trim();
    if (t.isEmpty) return;
    final s = machine.state;
    if (s == TrainingState.noSession || s == TrainingState.closing) return;
    final where = switch (s) {
      TrainingState.inSet => '他正在做这一组（第${orchestrator.repCount}次）',
      TrainingState.review || TrainingState.paused => '他在休息',
      TrainingState.countdown => '马上开始这一组',
      _ => '他在准备，这一组还没开始',
    };
    bridge.sendObservation(
      '[观察] $where，他对你说：“$t”\n'
      '[需要回应] 像真人教练一样先回应他说的话。组中就一两句、简短；他要你做什么（暂停、换器械、'
      '少说点、他数对了）就照做；要靠工具才办得到的（暂停、改次数、加休息、结束），先调用工具，再回他。',
      respond: true,
      priority: ObservationPriority.high,
      maxOutputTokens: s == TrainingState.inSet ? 60 : 120,
    );
  }

  void _onBridgeEvent(BridgeEvent e) {
    switch (e) {
      case UserTranscript():
        if (SafetyKeywords.triggered(e.text)) {
          // 他说疼不算回答“要不要结束”。
          _handleSafety(e.text);
        } else {
          _userTurns++;
          _answerUser(e.text);
        }
      case ToolCallEvent():
        _onToolCall(e.call);
      case CoachAudioEnd():
        // 开场话说完，进入 ready 等用户确认。
        if (machine.state == TrainingState.opening) _finishOpening();
      case CoachTranscript():
        orchestrator.noteCoachUtterance(e.text);
      case LeakDetected():
        // 泄露：桥接层已取消回复。下一条观察里提醒一次。
        bridge.sendObservation(
          '[观察] 刚才你说出了不该说的内容。那些只是背景，不要念出来，只说一个真人教练会说的话',
          respond: false,
        );
      default:
        break;
    }
  }

  /// 页面注册：用户让教练开始一组时由页面启动倒计时。
  void Function()? onStartSetRequested;

  /// 教练判断需要强制复盘。页面在本次动作结束后进入动作暂停页。
  void Function()? onReviewRequested;

  /// 教练建议调长休息。返回实际生效的休息总秒数；没生效返回 null。
  int? Function(int seconds)? onRestExtended;

  /// 他说“再给我半分钟”：在现在的休息上加。返回加完以后的休息总秒数。
  int? Function(int seconds)? onRestExtraRequested;

  /// 教练要结束这一组。页面让训练页停下，之后走正常的“一组结束”流程
  ///（页面决定去哪、教练再收尾）。没挂时退回到只改教练这边的状态。
  void Function()? onEndSetRequested;

  /// 他说数错了，以他说的为准。页面把屏幕上的次数、记录和教练这边的次数一起改掉。
  /// 返回 false 表示页面没能改（这一组已经停了），教练会被告知。
  bool Function(int count)? onRepCountCorrected;

  /// 教练要暂停 / 恢复。页面真的停掉或恢复识别，计数才不会照涨。
  /// 返回 false 表示页面做不了（现在没有在做的一组），教练会被告知。
  bool Function()? onPauseRequested;
  bool Function()? onResumeRequested;

  /// 训练页的识别现在是不是被停着（比如切到后台）。状态机看不到这个。
  bool Function()? isRecognitionPaused;

  /// 他说要结束训练（教练已确认）。
  void Function(bool early)? onFinishRequested;

  /// 教练要求记住偏好或身体状况。页面写入统一记忆（记忆关闭时会被忽略）。
  /// 返回 false 表示没能保存，教练会被告知。
  Future<bool> Function(String kind, String text)? onMemoryRequested;

  /// 一次动作错误被记录（通过闸门后）。页面用它汇总本组错误。
  void Function(String type, int rep)? onErrorRecorded;

  /// 本组已经强制复盘过，每组最多一次。
  bool _reviewUsed = false;

  /// 工具调用：先按状态校验，不合法时把原因告诉教练，由它用自然的话转述。
  void _onToolCall(ToolCall call) {
    final s = machine.state;
    Map<String, Object?> deny(String why) => {'ok': false, 'reason': why};
    Map<String, Object?> result;

    switch (call.name) {
      case 'start_set':
        if (s == TrainingState.paused ||
            (s == TrainingState.inSet &&
                (isRecognitionPaused?.call() ?? false))) {
          // 暂停着（他按了暂停、或识别被系统停了）时说“继续 / 开始”，意思就是接着做。
          result = _resume(deny);
        } else if (!s.allows(UserIntent.startSet)) {
          result = deny('现在不是开始下一组的时候');
        } else {
          onStartSetRequested?.call();
          result = {'ok': true};
        }
      case 'pause_training':
        if (s == TrainingState.paused) {
          result = deny('已经是暂停的');
        } else if (onPauseRequested == null) {
          result = machine.pause() ? {'ok': true} : deny('现在不能暂停');
        } else if (!machine.canGo(TrainingState.paused) ||
            !onPauseRequested!()) {
          result = deny('现在没有在做的一组，没有可暂停的');
        } else {
          result = machine.state == TrainingState.paused
              ? {'ok': true}
              : deny('没能暂停');
        }
      case 'resume_training':
        result = _resume(deny);
      case 'end_set':
        if (s == TrainingState.paused) {
          result = deny('现在暂停着，先继续才能结束这一组');
        } else if (!s.allows(UserIntent.endSet) || s != TrainingState.inSet) {
          result = deny('现在不在做组');
        } else if (onEndSetRequested != null) {
          // 让训练页停下，页面再走“一组结束”：决定去哪、让教练收尾。
          onEndSetRequested!();
          result = {'ok': true, 'reps': orchestrator.repCount};
        } else {
          orchestrator.endSet();
          result = {'ok': true, 'reps': orchestrator.repCount};
        }
      case 'correct_rep_count':
        final n = call.arguments['count'];
        if (!s.allows(UserIntent.correctCount)) {
          result = deny('现在不能改次数');
        } else if (n is! num || n < 0 || n > 200) {
          result = deny('次数不合理');
        } else if (onRepCountCorrected == null) {
          orchestrator.correctCount(n.toInt());
          result = {'ok': true, 'count': n.toInt()};
        } else if (s != TrainingState.inSet && s != TrainingState.paused) {
          // 暂停着也能改：他常常是先喊暂停，再说你数错了。
          result = deny(
            s == TrainingState.setEnd || s == TrainingState.review
                ? '这一组已经结束，次数已经记下了，改不了'
                : '现在没有在做的一组',
          );
        } else if (!onRepCountCorrected!(n.toInt())) {
          // 训练页已经在停止中：次数已经定了。
          result = deny('这一组已经停下，次数已经记下了，改不了');
        } else {
          result = {'ok': true, 'count': n.toInt()};
        }
      case 'dispute_error':
        final err = '${call.arguments['error'] ?? ''}';
        if (!s.allows(UserIntent.disputeError) || err.isEmpty) {
          result = deny('现在不能处理');
        } else {
          orchestrator.stats.dispute(err);
          result = {'ok': true};
        }
      case 'start_review':
        if (s != TrainingState.inSet) {
          result = deny('现在不在做组');
        } else if (_reviewUsed) {
          result = deny('这一组已经停下来复盘过一次了');
        } else {
          _reviewUsed = true;
          onReviewRequested?.call();
          result = {'ok': true};
        }
      case 'set_rest_time':
        final sec = call.arguments['seconds'];
        final extra = call.arguments['extra_seconds'];
        if (extra is num) {
          if (extra < 5 || extra > 300) {
            result = deny('加的时间不合理');
          } else {
            final total = onRestExtraRequested?.call(extra.toInt());
            result = total == null
                ? deny('现在加不了休息时间')
                : {'ok': true, 'total': total};
          }
        } else if (sec is! num || sec < 10 || sec > 600) {
          result = deny('休息时间不合理');
        } else {
          final total = onRestExtended?.call(sec.toInt());
          result = total == null
              ? deny('休息时间没有改：只能调长，不能调短，现在的已经够长了')
              : {'ok': true, 'total': total};
        }
      case 'finish_training':
        if (!s.hasSession) {
          result = deny('现在没有训练');
        } else if (_finishAskedAtTurn == null ||
            _userTurns == _finishAskedAtTurn) {
          // 结束训练不能撤回：先问他，他回答之后再调用一次才执行。
          _finishAskedAtTurn = _userTurns;
          result = deny('还没有得到他的确认。先问他是不是要结束，他明确说结束之后再调用一次');
        } else {
          _finishAskedAtTurn = null;
          onFinishRequested?.call(call.arguments['early'] != false);
          result = {'ok': true};
        }
      case 'save_preference':
      case 'save_body_status':
        final text = '${call.arguments['text'] ?? ''}'.trim();
        if (text.isEmpty) {
          result = deny('没有要记的内容');
        } else if (onMemoryRequested == null) {
          result = deny('现在不能保存');
        } else {
          final kind = call.name == 'save_preference' ? 'preference' : 'body';
          // 异步保存：不阻塞教练继续说话；失败也必须回传结果，否则这次调用会一直悬着。
          unawaited(_saveMemory(call, kind, text));
          return;
        }
      case 'record_weight':
        final kg = call.arguments['kg'];
        if (kg is! num || kg <= 0 || kg > 500) {
          result = deny('重量不合理');
        } else {
          orchestrator.weightKg = kg.toDouble();
          result = {'ok': true};
        }
      default:
        result = deny('不支持这个操作');
    }
    linaLog('coach', '工具 ${call.name} → $result（状态 $s）');
    bridge.sendToolResult(
      call.callId,
      result,
      respond: _toolNeedsReply(call.name, result),
    );
  }

  /// 他说过几次话。结束训练要隔着他的一次回答才算确认过。
  int _userTurns = 0;
  int? _finishAskedAtTurn;

  /// 恢复：页面真的恢复识别，状态机回到暂停前。
  Map<String, Object?> _resume(Map<String, Object?> Function(String) deny) {
    final stalled =
        machine.state == TrainingState.inSet &&
        (isRecognitionPaused?.call() ?? false);
    if (machine.state != TrainingState.paused && !stalled) {
      return deny('现在没有暂停');
    }
    if (onResumeRequested == null) {
      return machine.resume() ? {'ok': true} : deny('没能恢复');
    }
    if (!onResumeRequested!()) return deny('现在没有在做的一组，没有可恢复的');
    return machine.state != TrainingState.paused ? {'ok': true} : deny('没能恢复');
  }

  Future<void> _saveMemory(ToolCall call, String kind, String text) async {
    var ok = false;
    try {
      ok = await onMemoryRequested!(kind, text);
    } catch (_) {
      ok = false;
    }
    bridge.sendToolResult(
      call.callId,
      ok ? {'ok': true} : {'ok': false, 'reason': '没有保存成功'},
      // 成功不打断训练；失败且教练可以说话时才让它知道。
      respond: !ok && _speechAllowed,
    );
  }

  /// 记账型工具成功时不让教练再开口；失败或需要告诉用户结果时才说。
  bool _toolNeedsReply(String tool, Map<String, Object?> result) {
    // end_set 成功后页面会走“一组结束”，那条观察会让教练收尾，工具结果不再另说一句。
    const silentWhenOk = {'record_weight', 'dispute_error', 'end_set'};
    if (silentWhenOk.contains(tool) && result['ok'] == true) return false;
    // 没做成的要让他知道，哪怕是在休息或暂停里：他是开口让你做的，不是你主动说话。
    if (result['ok'] != true) return true;
    return _speechAllowed;
  }

  /// 复盘和暂停时教练不主动说话。
  bool get _speechAllowed => machine.state.coachMaySpeakUnprompted;

  /// 状态决定收音：复盘和暂停只听意图，不让教练自动开口。
  void _applyListenMode(TrainingState s) {
    bridge.setListenMode(switch (s) {
      TrainingState.noSession || TrainingState.closing => ListenMode.muted,
      TrainingState.review || TrainingState.paused => ListenMode.intentOnly,
      _ => ListenMode.full,
    });
  }

  /// 同步取消计时器。
  void stopTimers() {
    _openingTimer?.cancel();
    _openingTimer = null;
  }

  Future<void> dispose() async {
    _openingTimer?.cancel();
    _openingTimer = null;
    await _events.cancel();
    await _awake.release();
  }
}
