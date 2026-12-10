import 'perception_event.dart';
import 'set_stats.dart';

/// 把状态写成观察消息。只陈述事实，不规定措辞（工程文档 §2/§3）。
///
/// 观察是只给模型看的背景，提示词要求教练绝不念出来；
/// 标记 `[观察]`、`[需要回应]` 是代码这一侧的记号，也是泄露检测的依据；
/// 写进会话历史时桥接层会去掉方括号，模型看不到它们。
/// 日志绝不进入观察内容。
class ObservationBuilder {
  const ObservationBuilder();

  /// 顶点只更新进度或同次的正式改善；动作错误由 correction 单独传送。
  String peak({
    required int setIndex,
    required int repIndex,
    int? currentCount,
    required int targetReps,
    required SetStats stats,
    required List<String> recentUtterances,
    int? secondsSinceTranscript,
    String? improvement,
    List<String> keyPoints = const [],
    String? coverageNote,
    String? growth,
    bool everyRepCount = false,
  }) {
    final progress = targetReps > 0 ? '$repIndex/$targetReps' : '$repIndex';
    final b = StringBuffer('[观察] 动作到顶点。');
    if (improvement != null) b.write(' $improvement');
    final count = currentCount ?? repIndex;
    b.writeln(
      improvement != null || count != repIndex
          ? '\n${_progress(setIndex, count, repIndex)}${targetReps > 0 ? '，目标 $targetReps' : ''}'
          : '\n进度：第$setIndex组 第$progress次',
    );
    if (coverageNote != null) b.writeln('说明：$coverageNote');
    final pace = stats.paceSeconds;
    if (pace != null) {
      b.writeln(
        '用力阶段的用时：最先记到的3次平均${_sec(pace.first)}秒，'
        '最近记到的3次平均${_sec(pace.last)}秒',
      );
    }
    if (improvement == null && !stats.hasDisputedErrorAt(repIndex)) {
      b.writeln(
        stats.evaluatedReps.contains(repIndex)
            ? '这一次没有收到任何纠错，有部分项目的有效评估。'
            : '这一次没有收到任何纠错，尚无有效形态评估。',
      );
    }
    final points = keyPoints.where((p) => p.trim().isNotEmpty);
    if (points.isNotEmpty) b.writeln('动作资料（不是对这一下的判断）：${points.join('；')}');
    if (growth != null && repIndex == 1) {
      b.writeln('他这个动作以前的经历：$growth');
    }
    if (targetReps > 0 && count < targetReps) {
      b.writeln('还剩${targetReps - count}次');
    } else if (targetReps > 0 && count >= targetReps) {
      b.writeln(count == repIndex ? '这是最后一次' : '当前计数已到目标');
    }
    return _withContext(
      b,
      recentUtterances,
      secondsSinceTranscript,
      everyRepCount,
    );
  }

  String correction({
    required int setIndex,
    required int currentCount,
    required Iterable<FormErrorEvent> errors,
    SetStats? stats,
    Map<int, Set<String>> improvements = const {},
    List<String> recentUtterances = const [],
    int? secondsSinceTranscript,
    bool everyRepCount = false,
  }) {
    final b = StringBuffer('[观察] ');
    final byRep = <int, List<FormErrorEvent>>{};
    for (final e in errors) {
      (byRep[e.repIndex] ??= []).add(e);
    }
    for (final entry in byRep.entries) {
      // Only mixed batches need a source label on each block. This remains
      // one observation, with one current count even for late detector data.
      if (byRep.length > 1) b.writeln('检测所属动作：${entry.key}');
      // Put resolved context before the outstanding finding in this rep's
      // record. Neither the wording nor the order of speech is prescribed.
      for (final label in improvements[entry.key] ?? const <String>{}) {
        b.writeln(improvementFact(label));
      }
      for (final e in entry.value) {
        b.writeln(_correctionFact(e));
        if (stats?.errors[e.errorType]?.reps.contains(e.repIndex - 1) == true) {
          b.writeln(
            e.repIndex < currentCount ? '此前相邻的动作也有这项记录。' : '同一项目刚才也有记录。',
          );
        }
      }
    }
    b.write(_progress(setIndex, currentCount, byRep.keys.singleOrNull));
    return _withContext(
      b,
      recentUtterances,
      secondsSinceTranscript,
      everyRepCount,
    );
  }

  String rulePass({
    required int setIndex,
    required int currentCount,
    required RulePassEvent event,
    required bool last,
    List<String> recentUtterances = const [],
    int? secondsSinceTranscript,
    bool everyRepCount = false,
  }) {
    final b = StringBuffer(
      '[观察] ${improvementFact(event.ruleLabel)}\n'
      '${_progress(setIndex, currentCount, event.repIndex)}。',
    );
    if (last) b.write('这是最后一次。');
    return _withContext(
      b,
      recentUtterances,
      secondsSinceTranscript,
      everyRepCount,
    );
  }

  static String _withContext(
    StringBuffer b,
    List<String> recent,
    int? seconds,
    bool count,
  ) {
    if (recent.isNotEmpty) {
      b.write(
        '\n先前的教练转写（不是当前动作的判断${seconds == null ? '' : '，距最近转写$seconds秒'}）：'
        '${recent.map((e) => '“$e”').join('、')}',
      );
    }
    // Keep a scoped preference out of the bridge's retained silent facts.
    if (count) b.write('\n[需要回应] 用户明确要求逐下报数，数字以本组计数为准。');
    return b.toString().trimRight();
  }

  static String _progress(int set, int count, int? source) =>
      '${source != null && source != count ? '检测所属动作：$source\n' : ''}'
      '进度背景：第$set组，计数 $count';

  static String improvementFact(String label) => '确认改善：$label（仅此项）';

  static String _correctionFact(FormErrorEvent e) {
    final side = switch (e.side) {
      'left' => e.errorType == '塌腕' ? '左手' : '左侧',
      'right' => e.errorType == '塌腕' ? '右手' : '右侧',
      _ => '',
    };
    final detail = e.detail?.trim();
    final cue = e.cue?.trim();
    final grade = switch (e.severity) {
      'high' => '高',
      'medium' => '中',
      'low' => '低',
      _ => null,
    };
    return '观察到：$side${e.errorType}'
        '${detail == null || detail.isEmpty ? '' : '：$detail'}'
        '${grade == null ? '' : '，检测项目分级：$grade'}'
        '${cue == null || cue.isEmpty ? '' : '\n动作参考：$cue'}';
  }

  /// 一组结束。
  ///
  /// 只写事实：做了几次、错误出现在第几次、每次用时、接下来页面去哪。
  /// 这一组好不好、要不要夸，由教练自己判断，这里不下结论。
  /// [clean] 只决定页面去向（留在训练画面还是进休息复盘页），作为事实告诉教练。
  String setEnd({
    required int setIndex,
    required int reps,
    required SetStats stats,
    int? targetReps,
    double? weightKg,
    String? growth,
    bool clean = false,
    String? improvement,
    Iterable<FormErrorEvent> recentCorrections = const [],
  }) {
    final b = StringBuffer()
      ..writeln(
        '[观察] 第$setIndex组结束，完成$reps次'
        '${weightKg == null ? '' : '，重量${_kg(weightKg)}公斤'}',
      );
    if (targetReps != null) b.writeln('目标$targetReps次');
    if (improvement != null) b.writeln('本组确认的改善：$improvement。');
    final errors = [
      for (final e in stats.errors.entries)
        if (e.value.count > 0)
          '${e.key}${e.value.count}次，第${_sorted(e.value.reps)}次'
              '${e.value.disputed ? '，他认为没有这个问题' : ''}',
    ];
    if (stats.evaluatedReps.where((r) => r > 0 && r <= reps).length < reps) {
      b.writeln('有些次数没有有效形态评估，不评价整组稳定度。');
    }
    if (errors.isNotEmpty) b.writeln('本组：${errors.join('；')}');
    if (recentCorrections.isNotEmpty) {
      b.writeln(
        '最近确认的纠错：${recentCorrections.map((e) => '第${e.repIndex}次：${_correctionFact(e)}').join('；')}',
      );
    }
    final timed = stats.timedReps;
    if (timed.isNotEmpty) {
      b.writeln(
        '每次用力阶段的用时，单位秒：'
        '${timed.map((e) => '第${e.$1}次${_sec(e.$2)}').join('、')}',
      );
    }
    if (growth != null) b.writeln('他这个动作以前的经历：$growth');
    if (clean) {
      b.writeln(
        '接下来：留在训练画面休息；'
        '休息时你保持安静，剩10秒时系统会再叫你提醒他',
      );
    } else {
      b.writeln('接下来：进入组间休息，手机上会显示这一组的成绩和休息倒计时');
    }
    b.write(
      '[需要回应] 一句收尾：真人教练会说的那种，按这一组实际的情况说；'
      '和他以前比有进步或改好了，可以让他知道。再按“接下来”说他该做什么',
    );
    return b.toString();
  }

  /// 准备好了吗（prepareReadyCheck）。当天第一个动作完整问候，
  /// 之后每个动作只说“这组是××”。只给事实，不规定措辞。
  String readyCheck({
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
    String? keyPoint,
    String? usualError,
  }) {
    final b = StringBuffer();
    if (firstExerciseOfDay) {
      b.writeln('[观察] 他进了训练，当天第一个动作：$exerciseName');
      if (partOfDay != null) b.writeln('现在是$partOfDay');
      if (nickname != null && nickname.isNotEmpty) b.writeln('他叫$nickname');
      if (todayBodyPart != null) b.writeln('今天练$todayBodyPart');
      if (lastTimeNote != null) b.writeln('上次的情况：$lastTimeNote');
      if (bodyStatusNote != null) b.writeln('他最近说过：$bodyStatusNote');
      if (firstTimeUser) b.writeln('他第一次使用，需要简单告诉他有事随时可以跟你说');
    } else {
      b.writeln('[观察] 他进了训练，换到下一个动作：$exerciseName');
      if (lastTimeNote != null) b.writeln('这个动作上次的情况：$lastTimeNote');
    }
    b.writeln('这个动作$totalSets组，每组$targetReps次');
    b.writeln('机位说明已结束，用户还没有确认开始本组。');
    if (keyPoint != null && keyPoint.trim().isNotEmpty) b.writeln('这个动作的要领：$keyPoint');
    if (usualError != null) b.writeln('他这个动作以前常犯：$usualError');
    b.write(
      '[需要回应] ${keyPoint == null || keyPoint.trim().isEmpty ? '' : '根据上述动作要领，先简短告诉他这组怎么做。'}'
      '最后说“准备好了告诉我”，然后等他回答。'
      '不用再教他摆手机，不要预告开始。等本人明确愿意开始，用准备确认工具。',
    );
    return b.toString();
  }

  /// 示范阶段只提供此刻可用的资料，不把动作索引当作训练史或姿态观察。
  String demoIntro({
    required String exerciseName,
    required bool switchingExercise,
    bool firstSession = false,
    List<String> keyPoints = const [],
    String? exerciseHistory,
  }) {
    final b = StringBuffer('用户进入「$exerciseName」的示范视频页。还未开始检测动作。');
    if (switchingExercise) {
      b.writeln('这是本场换动作，直接承接，不代表上一项已经完成。');
    } else if (firstSession) {
      b.writeln('没有以往的训练记录，可以简短介绍自己。');
    } else {
      b.writeln('这是本场的开场，不推断是否初次见面。');
    }
    if (exerciseHistory != null && exerciseHistory.trim().isNotEmpty) {
      b.writeln('此动作的既往记录，仅作参考，不代表现在做错：$exerciseHistory');
    }
    final points = keyPoints.where((p) => p.trim().isNotEmpty).take(3);
    if (points.isNotEmpty) b.writeln('动作资料：${points.join('；')}');
    b.write(
      '现在请用声音主动开始带教，不用等他先说话。礼貌地说清动作名，让他知道先看什么。'
      '有合适的资料就挑一个能从示范里看到的要点，没有就只引导看示范。不要编要领、肌群或观察结论。',
    );
    return b.toString();
  }

  /// 摆放手机页（prepareCameraGuide）：页面上写着手机放稳、离 2–3 米、光线要够。
  String cameraGuide({required String exerciseName}) =>
      '[观察] 他看完示范，正在摆放手机，准备做「$exerciseName」\n'
      '页面上提示：手机放稳、离他 2 到 3 米、光线要够、让全身都进画面\n'
      '[需要回应] 用一句话提醒他把手机摆好，口语化，不要照着页面文字念；'
      '摆好了他会点按钮，说完就停';

  /// 进入 3-2-1 倒计时（prepareCountdown）。
  String countdown() =>
      '[观察] 他刚亲口确认，现在愿意开始这一组\n'
      '[需要回应] 先用自己的话轻声简短回应他的确认（如“好，那我们开始。”），同一句话里说完应答后先明显停顿约一秒钟给他握好器械的时间，'
      '再放慢语速、按一秒一拍的从容慢节奏稳稳带他数“3、2、1，开始”——像“三…… 二…… 一…… 开始。”这样每两个词之间都留出约一秒的清晰呼吸停顿，绝不能急促连报。'
      '语气亲切柔和、声音放松，保持平实的中低音区不拔高音调。不再提问，不另作讲解。';

  /// 连续错误达到预警阈值（默认 4 次，可配置）。同一连续段只发一次。
  String errorWarning({required int consecutive, String? main}) =>
      '[观察] 他的动作连续$consecutive次出现错误，达到预警线'
      '${main == null ? '' : '，出得最多的是「$main」'}\n'
      '[需要回应] 语音预警一次：指出最要紧的一个问题，告诉他再这样下去会先停下来调整；'
      '语气稳，不吓他';

  /// 连续错误达到强制暂停阈值（默认 6 次，可配置），系统已进入 forcedPause。
  String forcedPause({required int consecutive, String? main}) =>
      '[观察] 连续错误达到$consecutive次${main == null ? '' : '（主要是「$main」）'}，系统已强制暂停这一组，'
      '手机上进入暂停页，他可以选再试、跳过或结束\n'
      '[需要回应] 先让他停下、放下重量、看手机，一两句，语气稳';

  /// 整场训练结束，请她自己说一句道别。只给事实，不规定措辞。
  String farewell({
    required int exercises,
    required int sets,
    required int reps,
    required bool early,
    String? preWorkoutState,
  }) {
    final cleanState = preWorkoutState
        ?.replaceAll(RegExp(r'[()（）\[\]【】]'), ' ')
        .trim();
    final b = StringBuffer()
      ..writeln('[观察] 今天的训练全部结束了')
      ..writeln(
        '今天做了$exercises个动作，共$sets组、$reps次'
        '${early ? '，他中途自己决定提前结束' : '，计划的组都做完了'}',
      );
    if (cleanState != null && cleanState.isNotEmpty && sets > 0) {
      b.writeln(
        early
            ? '他今天原本状态是：$cleanState，能动起来已经很好了，让他好好休息别有负担'
            : '他今天原本状态是：$cleanState，但还是坚持把训练拿下来了，值得真诚夸一句',
      );
    }
    b.write(
      '[需要回应] 用你自己的话简短、温暖地跟他道个别。不要列清单复述，'
      '不要编造没给你的事实，别像念报告一样报数字',
    );
    return b.toString();
  }

  static String _sec(double s) => s.toStringAsFixed(1);

  /// 错误是按到达顺序记的，后到的可能是更早的一次；给教练看的按次数排好。
  static String _sorted(List<int> reps) => ([...reps]..sort()).join('、');

  static String _kg(double kg) =>
      kg == kg.roundToDouble() ? '${kg.round()}' : kg.toStringAsFixed(1);
}
