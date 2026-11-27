import 'set_stats.dart';

/// 把状态写成观察消息。只陈述事实，不规定措辞（方案 6.3 节）。
///
/// 观察是只给模型看的背景，提示词要求教练绝不念出来；
/// 标记 `[观察]`、`[需要回应]` 同时是泄露检测的依据。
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
    int maxChars = 12,
    String? growth,
  }) {
    final b = StringBuffer()
      ..writeln('[观察] 第$setIndex组 第$repIndex/$targetReps次 到顶点');
    if (currentError != null) {
      final rec = stats.errors[currentError];
      final side = currentErrorSide == null
          ? ''
          : '（${_side(currentErrorSide)}）';
      final reps = rec == null ? '' : '（第${rec.reps.join('、')}次）';
      b.writeln(
        '本次：$currentError$side。本组$currentError第${rec?.count ?? 1}次$reps',
      );
      if (rec?.disputed ?? false) {
        b.writeln('他认为没有这个问题');
      }
    }
    if (pendingError != null) b.writeln('上一次：$pendingError');
    final fatigue = _fatigue(stats.fatigue);
    if (fatigue != null) b.writeln('速度：$fatigue');
    if (recentUtterances.isNotEmpty) {
      b.writeln('你最近说过：${recentUtterances.map((e) => '“$e”').join('、')}');
    }
    // 只在有问题、或者以前有问题这次没犯时带上经历：她才有东西可比。
    if (growth != null &&
        (currentError != null || pendingError != null || repIndex == 1)) {
      b.writeln('他这个动作以前的经历：$growth');
    }
    b.write('[需要回应] 先报“$repIndex”，后面说不说、说什么你判断，不超过$maxChars个字');
    return b.toString();
  }

  /// 一组结束。
  String setEnd({
    required int setIndex,
    required int reps,
    required SetStats stats,
    double? weightKg,
    required Duration rest,
    String? growth,
    bool clean = false,
  }) {
    final b = StringBuffer()
      ..writeln(
        '[观察] 第$setIndex组结束，完成$reps次'
        '${weightKg == null ? '' : '，重量${_kg(weightKg)}公斤'}',
      );
    if (stats.errors.isNotEmpty) {
      final parts = [
        for (final e in stats.errors.entries)
          if (e.value.count > 0) '${e.key}${e.value.count}次',
      ];
      if (parts.isNotEmpty) b.writeln('本组：${parts.join('，')}');
    }
    final fatigue = _fatigue(stats.fatigue);
    if (fatigue != null) b.writeln('速度：$fatigue');
    if (growth != null) b.writeln('他这个动作以前的经历：$growth');
    if (clean) {
      b.writeln(
        '这一组做得很好，他不用看复盘，留在训练画面休息${rest.inSeconds}秒；休息时你保持安静，剩10秒时系统会再叫你提醒他',
      );
      b.write(
        '[需要回应] 一句收尾：真人教练会说的那种，具体夸他这一组好在哪；'
        '和他以前比有进步或改好了，可以让他知道。然后让他放松休息',
      );
    } else {
      b.writeln('接下来：复盘页，休息${rest.inSeconds}秒；他需要看手机上的复盘');
      b.write(
        '[需要回应] 一句收尾：真人教练会说的那种，有具体的肯定或一个重点；'
        '和他以前比有进步或改好了，可以让他知道。然后让他去看手机上的复盘',
      );
    }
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
    b.write(
      firstExerciseOfDay
          ? '[需要回应] 像熟人见面一样自然地打招呼，名字顺口带出来，别把名字单独停一下；'
                '说今天练什么，然后让他准备好就告诉你'
          : '[需要回应] 只说这组是什么动作，让他准备好就告诉你',
    );
    return b.toString();
  }

  /// 不需要开口、只更新上下文的信息，如重量记录成功。
  String context(String fact) => '[观察] $fact';

  static String? _fatigue(Fatigue f) => switch (f) {
    Fatigue.none => null,
    Fatigue.rising => '最近3次明显变慢',
    Fatigue.high => '最近3次非常慢，吃力明显',
  };

  static String _side(String side) => side == 'left' ? '左手' : '右手';

  static String _kg(double kg) =>
      kg == kg.roundToDouble() ? '${kg.round()}' : kg.toStringAsFixed(1);
}
