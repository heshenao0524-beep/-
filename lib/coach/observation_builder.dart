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

  /// 组中某次动作到顶点。
  ///
  /// [pendingError] 是上一次动作结束后才出现的错误，并入本次观察。
  String peak({
    required int setIndex,
    required int repIndex,
    required int targetReps,
    required SetStats stats,
    required List<String> recentUtterances,
    String? currentError,
    String? currentErrorSide,
    String? pendingError,
    List<String> moreErrors = const [],
    String? sdkCue,
    bool urgent = false,
    String? coachingCue,
    String? coverageNote,
    String? growth,
  }) {
    final b = StringBuffer()
      ..writeln('[观察] 第$setIndex组 第$repIndex/$targetReps次 到顶点');
    if (currentError != null) {
      final rec = stats.errors[currentError];
      final side = currentErrorSide == null
          ? ''
          : '，${_side(currentErrorSide)}';
      final reps = rec == null ? '' : '，第${_sorted(rec.reps)}次';
      b.writeln(
        '本次：$currentError$side。本组$currentError第${rec?.count ?? 1}次$reps',
      );
      if (rec?.disputed ?? false) {
        b.writeln('他认为没有这个问题');
      }
    }
    if (pendingError != null) b.writeln('上一次：$pendingError');
    if (moreErrors.isNotEmpty) b.writeln('同时还有：${moreErrors.join('、')}');
    // 规则自带的提示比一个笼统的标签具体，纠正时可以参考，不用照念。
    if (sdkCue != null) b.writeln('规则的提示：$sdkCue');
    if (coverageNote != null) b.writeln('说明：$coverageNote');
    final pace = stats.paceSeconds;
    if (pace != null) {
      b.writeln(
        '用力阶段的用时：最先记到的3次平均${_sec(pace.first)}秒，'
        '最近记到的3次平均${_sec(pace.last)}秒',
      );
    }
    // 没有错误的这一下要明说：不然她看见自己上一句「手腕别塌」，会当成现在还在塌，
    // 一次一次复读（真机上 8 次里 7 次是这样）。
    final noError = currentError == null && pendingError == null;
    if (noError && moreErrors.isEmpty) {
      b.writeln('这一次没有收到任何纠错，不要再提前面说过的问题');
    }
    if (recentUtterances.isNotEmpty) {
      b.writeln(
        '你最近说过（只是让你换说法、别重复，不是要你再说一遍）：'
        '${recentUtterances.map((e) => '“$e”').join('、')}',
      );
    }
    // 只在有问题、或者以前有问题这次没犯时带上经历：她才有东西可比。
    if (growth != null &&
        (currentError != null || pendingError != null || repIndex == 1)) {
      b.writeln('他这个动作以前的经历：$growth');
    }
    if (targetReps > 0 && repIndex < targetReps) {
      b.writeln('还剩${targetReps - repIndex}次');
    } else if (targetReps > 0 && repIndex >= targetReps) {
      b.writeln('这是最后一次');
    }
    if (urgent) {
      // 有要现在说的问题：不再「说不说由你定」，这是教练该做的事。
      b.write(
        '[需要回应] 先把「本次」或「上一次」里最要紧的一个问题说出来，不超过25个字，'
        '给他一个能马上改的做法；不要念标记和数字，别一口气说几个',
      );
    } else if (coachingCue != null) {
      b.writeln('带教提示：$coachingCue');
      b.write('[需要回应] 像真人私教那样带他一句，不超过20个字，换个说法，别照念提示');
    } else {
      // 没有要说的：这一下说不说由她定，不说就什么都不输出。
      b.write('这一下说不说由你定。没有新的问题就不说，别重复刚说过的提醒；不说就什么都不输出');
    }
    return b.toString();
  }

  /// SDK 给出事实，模型只决定怎么自然地提醒。
  String correction({
    required int setIndex,
    required Iterable<FormErrorEvent> errors,
  }) =>
      '[观察] 第$setIndex组动作纠错：${errors.map(_correctionFact).join('；')}。\n'
      '[需要回应] 用自己的话像现场教练一样提醒一句。只挑一个最要紧的错误，'
      '给一个可以马上试的调整办法；不念次数或标记，不猜测侧别或其他问题。';

  static String _correctionFact(FormErrorEvent e) {
    final side = switch (e.side) {
      'left' => e.errorType == '塌腕' ? '左手' : '左侧',
      'right' => e.errorType == '塌腕' ? '右手' : '右侧',
      _ => '',
    };
    final cue = e.cue;
    return '第${e.repIndex}次出现${e.errorType}${side.isEmpty ? '' : '，$side'}'
        '${cue == null || cue.isEmpty ? '' : '，规则的提示：$cue'}';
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
    Iterable<FormErrorEvent> recentCorrections = const [],
  }) {
    final b = StringBuffer()
      ..writeln(
        '[观察] 第$setIndex组结束，完成$reps次'
        '${weightKg == null ? '' : '，重量${_kg(weightKg)}公斤'}',
      );
    if (targetReps != null) b.writeln('目标$targetReps次');
    final errors = [
      for (final e in stats.errors.entries)
        if (e.value.count > 0)
          '${e.key}${e.value.count}次，第${_sorted(e.value.reps)}次'
              '${e.value.disputed ? '，他认为没有这个问题' : ''}',
    ];
    if (errors.isNotEmpty) b.writeln('本组：${errors.join('；')}');
    if (recentCorrections.isNotEmpty) {
      b.writeln('最近确认的纠错：${recentCorrections.map(_correctionFact).join('；')}');
      b.writeln('如果刚才还没提醒这些问题，收尾时用自己的话补一句最重要的；说过就不重复。');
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
    b.writeln('他刚点了开始摆放机位，屏幕上是摄像头实时画面，他在放手机、走到器械前');
    // 组前带教：提一个这个动作最关键的要领，再点一下他自己常犯的毛病。
    if (keyPoint != null) b.writeln('这个动作的要领（挑一条提醒他就够，别全念）：$keyPoint');
    if (usualError != null) b.writeln('他这个动作以前常犯：$usualError');
    b.write(
      '[需要回应] 像真人教练一样，一两句话：让器械和他整个人都进画面，'
      '再问他“准备好了吗”，放好了、准备好了就跟你说一声；这页没有按钮，他只能开口告诉你。'
      '他明确表示准备好了（比如“好了”“来吧”“站好了”）后系统会倒数3、2、1；'
      '还在调整就陪他调，别催',
    );
    return b.toString();
  }

  /// 示范页（prepareDemo）：他正在看动作示范。只给事实，不规定措辞。
  /// 当天第一个动作带一句开场，之后的动作只衔接。
  String demoIntro({
    required String exerciseName,
    required int exerciseIndex,
    required int exerciseCount,
    required int totalSets,
    required int targetReps,
    required bool firstExerciseOfDay,
  }) {
    final b = StringBuffer('[观察] 他打开了训练，正在看「$exerciseName」的示范视频');
    b.writeln('（今天第${exerciseIndex + 1}个动作，共$exerciseCount个）');
    b.writeln(firstExerciseOfDay ? '这是今天的第一个动作，还没开始热身' : '前面的动作已经做完了，他在接着练');
    b.writeln('这个动作$totalSets组，每组$targetReps次');
    b.write(
      '[需要回应] 像真人教练一样主动招呼他一句，再用一句话说这个动作练哪里、'
      '看完示范就可以摆放手机；不要把动作步骤一条条念出来，说完就停',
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
      '[观察] 他确认准备好了，这一组马上开始，屏幕上的数字会跟着你说的走\n'
      '[需要回应] 只说一遍“3、2、1，开始”，数字短促有力、间隔均匀，不要加别的字，说完就停';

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

  /// 不需要开口、只更新上下文的信息，如重量记录成功。
  String context(String fact) => '[观察] $fact';

  /// 整场训练结束，请她自己说一句道别。只给事实，不规定措辞。
  String farewell({
    required int exercises,
    required int sets,
    required int reps,
    required bool early,
  }) {
    final b = StringBuffer()
      ..writeln('[观察] 今天的训练全部结束了')
      ..writeln(
        '今天做了$exercises个动作，共$sets组、$reps次'
        '${early ? '，他中途自己决定提前结束' : '，计划的组都做完了'}',
      )
      ..write(
        '[需要回应] 用你自己的话简短、温暖地跟他道个别。不要列清单复述，'
        '不要编造没给你的事实，别像念报告一样报数字',
      );
    return b.toString();
  }

  static String _sec(double s) => s.toStringAsFixed(1);

  /// 错误是按到达顺序记的，后到的可能是更早的一次；给教练看的按次数排好。
  static String _sorted(List<int> reps) => ([...reps]..sort()).join('、');

  static String _side(String side) => side == 'left' ? '左手' : '右手';

  static String _kg(double kg) =>
      kg == kg.roundToDouble() ? '${kg.round()}' : kg.toStringAsFixed(1);
}
