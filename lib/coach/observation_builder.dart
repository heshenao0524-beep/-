import 'set_stats.dart';

/// 把状态写成观察消息。只陈述事实，不规定措辞（方案 6.3 节）。
///
/// 观察是只给模型看的背景，提示词要求教练绝不念出来；
/// 标记 `[观察]`、`[需要回应]` 是代码这一侧的记号，也是泄露检测的依据；
/// 写进会话历史时桥接层会去掉方括号，模型看不到它们。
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
    final pace = stats.paceSeconds;
    if (pace != null) {
      b.writeln(
        '用力阶段的用时：最先记到的3次平均${_sec(pace.first)}秒，'
        '最近记到的3次平均${_sec(pace.last)}秒',
      );
    }
    if (recentUtterances.isNotEmpty) {
      b.writeln('你最近说过：${recentUtterances.map((e) => '“$e”').join('、')}');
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
    // 这一下说不说由她定：这里不带“需要回应”，那个标记留给“该你开口了”的时刻。
    b.write('这一下说不说由你定。不说就什么都不输出');
    return b.toString();
  }

  /// 一组结束。
  ///
  /// 只写事实：做了几次、错误出现在第几次、每次用时、接下来页面去哪。
  /// 这一组好不好、要不要夸、要不要看复盘，由教练自己判断，这里不下结论。
  /// [clean] 只决定页面去向（留在训练画面还是进复盘页），作为事实告诉教练。
  String setEnd({
    required int setIndex,
    required int reps,
    required SetStats stats,
    int? targetReps,
    double? weightKg,
    String? growth,
    bool clean = false,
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
        '接下来：不进复盘页，留在训练画面休息；'
        '休息时你保持安静，剩10秒时系统会再叫你提醒他',
      );
    } else {
      b.writeln('接下来：进复盘页，手机上会显示这一组的复盘和休息倒计时');
    }
    b.write(
      '[需要回应] 一句收尾：真人教练会说的那种，按这一组实际的情况说；'
      '和他以前比有进步或改好了，可以让他知道。再按“接下来”说他该做什么',
    );
    return b.toString();
  }

  /// 开场。当天第一个动作完整问候，之后每个动作只说“这组是××”。
  ///
  /// 只给事实，不规定措辞。没有的信息不写，教练不能编。
  String opening({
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
  }) {
    final b = StringBuffer();
    if (firstExerciseOfDay) {
      b.writeln('[观察] 训练开始，当天第一个动作：$exerciseName');
      if (partOfDay != null) b.writeln('现在是$partOfDay');
      if (nickname != null && nickname.isNotEmpty) b.writeln('他叫$nickname');
      if (todayBodyPart != null) b.writeln('今天练$todayBodyPart');
      if (lastTimeNote != null) b.writeln('上次的情况：$lastTimeNote');
      if (bodyStatusNote != null) b.writeln('他最近说过：$bodyStatusNote');
      if (firstTimeUser) b.writeln('他第一次使用，需要简单告诉他有事随时可以跟你说');
    } else {
      b.writeln('[观察] 换到下一个动作：$exerciseName');
      if (lastTimeNote != null) b.writeln('这个动作上次的情况：$lastTimeNote');
    }
    b.writeln('这个动作$totalSets组，每组$targetReps次');
    b.writeln('他还没开始，等他说准备好了或点按钮');
    b.write('[需要回应] 该你开口了');
    return b.toString();
  }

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
