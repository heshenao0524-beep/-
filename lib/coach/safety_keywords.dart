/// 安全关键词兜底（方案 7.2 第 1 条）。
///
/// 模型自己理解是第一道防线，这里是模型之外的兜底。
/// 否定句（“不疼”“不痛不痒”“没受伤”）不触发。
class SafetyKeywords {
  const SafetyKeywords._();

  static const _words = [
    '疼',
    '痛',
    '不舒服',
    '受伤',
    '抽筋',
    '拉伤',
    '扭伤',
    '头晕',
    '恶心',
    '喘不上',
    '喘不过气',
    '难受',
    '胸闷',
    '心慌',
    '想吐',
    '不太舒服',
  ];

  static const _negations = ['不', '没', '没有', '别', '无', '不是', '并不', '不太'];

  /// 否定词后面紧跟这些时，整体是正常表述，不是不适。
  static const _harmless = ['痛不痒', '痛快', '疼爱'];

  /// 分句的断点。否定词只在自己这一句里管用：「不，疼」「别停，疼」「没事，肩膀疼」
  /// 说的都是疼，前一句的否定不能把后一句的真实不适盖掉。
  static final _clauseBreak = RegExp(r'[，。！？；：、,.!?;:…\n]+');

  static bool triggered(String text) {
    for (final clause in text.split(_clauseBreak)) {
      if (_clause(clause)) return true;
    }
    return false;
  }

  static bool _clause(String clause) {
    final t = clause.replaceAll(RegExp(r'\s'), '');
    if (t.isEmpty) return false;
    for (final h in _harmless) {
      if (t.contains(h)) {
        // 去掉无害短语再判断剩余部分。
        return _scan(t.replaceAll(h, ''));
      }
    }
    return _scan(t);
  }

  static bool _scan(String t) {
    for (final word in _words) {
      var from = 0;
      while (true) {
        final i = t.indexOf(word, from);
        if (i < 0) break;
        if (!_negated(t, i, word)) return true;
        from = i + word.length;
      }
    }
    return false;
  }

  /// 疑问/担忧前缀：“是不是”“不知道是不是”里的“不”不是否定，反而是在怀疑不适。
  static const _notNegation = ['是不是', '怕', '担心', '好像'];

  /// 只看关键词紧邻前面的 1-2 个字是否含否定词；前面是疑问/担忧前缀时不算否定。
  static bool _negated(String t, int index, String word) {
    final head = t.substring(index - 3 < 0 ? 0 : index - 3, index);
    if (_notNegation.any(head.endsWith)) return false;
    final start = index - 2 < 0 ? 0 : index - 2;
    final before = t.substring(start, index);
    return _negations.any(before.contains);
  }
}
