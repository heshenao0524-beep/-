import 'dart:async';

import '../utils/lina_log.dart';
import '../voice/realtime/realtime_bridge.dart';
import 'coach_config.dart';
import 'orchestrator.dart';
import 'perception_event.dart';
import 'persona_prompts.dart';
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
      // 说疼之后的暂停只在他明确恢复（暂停 -> 继续）或这一组收尾时才解除；
      // 进暂停本身不解除，避免他还在疼时计数悄悄重新开始。
      if (from == TrainingState.paused && to != TrainingState.closing) {
        _clearSafety(notifyCoach: to == TrainingState.inSet);
      } else if (to == TrainingState.setEnd ||
          to == TrainingState.review ||
          to == TrainingState.ready) {
        _clearSafety();
      }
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

  /// 解除“说疼后暂停计数”。[notifyCoach] 时告诉教练记录已恢复（不让它开口）。
  void _clearSafety({bool notifyCoach = false}) {
    if (!_safetyActive) return;
    _safetyActive = false;
    if (!notifyCoach) return;
    bridge.sendObservation('[观察] 他恢复训练了，动作识别和计数重新开始', respond: false);
  }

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
    // 页面每个动作调用一次 begin：新动作开始，重量重新问，同一动作的各组之间不清。
    orchestrator.resetForNewExercise();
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

  bool _farewellSent = false;
  Completer<void>? _farewellDone;
  String? _farewellResponse;

  /// 整场训练结束（做完或提前结束）时让教练道别。每个会话只说一次。
  ///
  /// 没有会话（noSession）、教练静音/不可用、已经说过、他刚说了疼时什么都不做。
  /// 之后一直静音收音，他的杂音不会再触发回复；安全观察优先级更高，照样能打断它。
  /// 教练道别的音频播完或超过 [timeout] 时完成。状态不限：不必先进 closing。
  Future<void> sayFarewell({
    required int exercises,
    required int sets,
    required int reps,
    required bool early,
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (_farewellSent ||
        machine.state == TrainingState.noSession ||
        _safetyActive) {
      return;
    }
    _farewellSent = true;
    final done = _farewellDone = Completer<void>();
    _farewellResponse = null;
    // 先静音，再发观察：道别期间用户的声音不触发回复。
    _applyListenMode(machine.state);
    bridge.sendObservation(
      orchestrator.builder.farewell(
        exercises: exercises,
        sets: sets,
        reps: reps,
        early: early,
      ),
      respond: true,
      priority: ObservationPriority.high,
      maxOutputTokens: 80,
    );
    await done.future.timeout(timeout, onTimeout: () {});
    if (identical(_farewellDone, done)) _farewellDone = null;
  }

  void _finishFarewell() {
    final d = _farewellDone;
    if (d != null && !d.isCompleted) d.complete();
  }

  void _finishOpening() {
    _openingTimer?.cancel();
    _openingTimer = null;
    machine.tryGo(TrainingState.ready);
    // 开场里已经让他准备好了就告诉你；开场期间认出了人，不再为此多说一句
    // （实测：开场一句、“准备好了就开始”又一句，像念稿）。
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
      '[观察] 休息还剩不多，接下来是$next\n'
      '[需要回应] 休息快结束了，该你开口了',
      respond: true,
      priority: ObservationPriority.high,
      maxOutputTokens: 40,
    );
  }

  /// 镜头里看到他了，等他说准备好。
  void personSeen() {
    final s = machine.state;
    // 开场白还在说时认出了人：不插话，开场说完也不再补一句（开场里已经让他准备好了
    // 就告诉你，补一句只会重复）。
    if (s != TrainingState.ready) return;
    bridge.sendObservation(
      '[观察] 镜头里看到他了，位置可以，这一组还没开始，等他说准备好或点开始\n'
      '[需要回应] 该你开口了',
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
                '[需要回应] 该你开口了'
          : '[观察] 他回到镜头前了，这一组已经做了${orchestrator.repCount}次，下一次还没开始，这一轮不用报数\n'
                '[需要回应] 该你开口了',
      respond: true,
      priority: ObservationPriority.high,
      maxOutputTokens: 40,
    );
  }

  /// 这一组刚开始就停了，不算：回到准备状态重新来。
  void redoSet({int reps = 0}) {
    if (machine.state == TrainingState.ready) return;
    // 暂停着先恢复，否则状态机走不到准备状态。
    if (machine.state == TrainingState.paused && !machine.resume()) return;
    machine.tryGo(TrainingState.setEnd);
    machine.tryGo(TrainingState.review);
    machine.tryGo(TrainingState.ready);
    // 没能回到准备状态时不发“回到准备状态”的观察，免得和实际矛盾。
    if (machine.state != TrainingState.ready) return;
    bridge.sendObservation(
      '[观察] 这一组只做了$reps次就停了，不算一组，页面回到准备状态，不进复盘页\n'
      '[需要回应] 该你开口了',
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
    if (_farewellSent) return; // 已经道别，不再接话
    final where = switch (s) {
      TrainingState.inSet => '他正在做这一组（第${orchestrator.repCount}次）',
      TrainingState.review || TrainingState.paused => '他在休息',
      TrainingState.countdown => '马上开始这一组',
      _ => '他在准备，这一组还没开始',
    };
    bridge.sendObservation(
      '[观察] $where，他对你说：“$t”\n'
      '[需要回应] 他在跟你说话。要靠工具才办得到的事（开始、暂停、继续、结束这一组、改次数、'
      '加休息、想结束训练），先调用工具再回他；结束训练的第一次调用会让你先问他',
      respond: true,
      priority: ObservationPriority.high,
      maxOutputTokens: s == TrainingState.inSet ? 60 : 120,
    );
  }

  void _onBridgeEvent(BridgeEvent e) {
    switch (e) {
      case UserTranscript():
        if (SafetyKeywords.triggered(e.text)) {
          // 他说疼不算回答“要不要结束”，之前问过的也作废。
          _finishAskedAtTurn = null;
          _handleSafety(e.text);
        } else {
          _userTurns++;
          // 提问之后只有紧接着的这一次回答算数；再之后的话说明那次询问已经过期，
          // 模型要结束训练必须重新问。是不是同意由模型判断，这里不解析。
          final asked = _finishAskedAtTurn;
          if (asked != null && _userTurns > asked + 1) {
            _finishAskedAtTurn = null;
          }
          _answerUser(e.text);
        }
      case ToolCallEvent():
        _onToolCall(e.call);
      case CoachAudioStart():
        // 道别在排队时，先播完的是之前那句；道别开始之后的第一段音频才算。
        if (_farewellDone != null && _farewellResponse == null) {
          _farewellResponse = e.responseId;
        }
      case CoachAudioEnd():
        if (_farewellDone != null && e.responseId == _farewellResponse) {
          _finishFarewell();
        }
        // 开场话说完，进入 ready 等用户确认。
        if (machine.state == TrainingState.opening) _finishOpening();
      case CoachTranscript():
        orchestrator.noteCoachUtterance(e.text);
      case Disconnected():
        _finishFarewell(); // 断线了不会再有音频，不让页面干等
      case LeakDetected():
        // 泄露：桥接层已取消回复，并会为他的话补发一次。不再往会话里塞一条提醒：
        // 它自己也带着标记，会让模型更想念标记。
        break;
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

  /// 教练要查某个动作的成长档案（只读）。返回 null 表示没有记录。
  Future<String?> Function(String exercise)? onExerciseHistoryRequested;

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
      case 'recall_exercise_history':
        // 只读，异步查；不管成败都回传，教练必须能如实告诉他结果。
        unawaited(_recallHistory(call));
        return;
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
    // 识别被停着的那种恢复，状态机没有变化，监听器不会触发。
    if (machine.state == TrainingState.inSet) _clearSafety(notifyCoach: true);
    return machine.state != TrainingState.paused ? {'ok': true} : deny('没能恢复');
  }

  Future<void> _recallHistory(ToolCall call) async {
    final result = await recallExerciseResult(
      onExerciseHistoryRequested,
      call.arguments,
    );
    // 他问了才查，结果要让教练说出来，复盘和暂停里也一样。
    bridge.sendToolResult(call.callId, result, respond: true);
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
    // finish_training 成功后页面会让教练说结束语（sayFarewell），同样不再另说一句，
    // 否则她会先回一句工具结果、再说一遍道别。被拒绝（还没得到确认）时仍要开口去问他。
    const silentWhenOk = {
      'record_weight',
      'dispute_error',
      'end_set',
      'finish_training',
    };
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
      _ when _farewellSent => ListenMode.muted,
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
    _finishFarewell();
    await _events.cancel();
    await _awake.release();
  }
}
