/// 用户实际听到的部分：按已播比例截到最后一个句读；全播完则只去掉末尾标点。
String heardUpTo(String text, double playedFraction) {
  if (text.isEmpty || !playedFraction.isFinite || playedFraction <= 0) return '';
  // 全播完时整段都听到了，不能因为末尾没有句读就报成「没听到」。
  if (playedFraction >= 1) {
    return text.replaceFirst(RegExp(r'[。！？；!?;，,、]+$'), '');
  }
  final cut = (text.length * playedFraction.clamp(0.0, 1.0)).floor();
  final head = text.substring(0, cut);
  final sentence = head.lastIndexOf(RegExp(r'[。！？；!?;]'));
  if (sentence > 0) return head.substring(0, sentence);
  final clause = head.lastIndexOf(RegExp(r'[，,、]'));
  if (clause > 0) return head.substring(0, clause);
  return '';
}

/// 用户打断后写进会话的系统消息：告诉模型他只听到哪里，不要复述。
String interruptedNotice(String heard) =>
    '用户刚打断了你，他只听到你说到「$heard」为止，后面的没有听到。'
    '不要复述已经说过的内容；先回应用户这句，再决定要不要补说没说的部分。';