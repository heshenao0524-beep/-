/// 倒数的数字在语音里的位置。
///
/// 教练说「3、2、1，开始」，页面上的大数字要和她说的对上：说到「2」这个字的时候
/// 屏幕才跳到 2。按字符位置在整段音频里线性折算，和 heardUpTo 估算「他听到哪」
/// 是同一个思路；说话不会绝对匀速，会有一百来毫秒的偏差，换来不需要额外的
/// 逐字时间戳。
///
/// 返回 4 个时间点：数字 3、2、1 出现、以及「开始」出现的时刻（相对音频开头）。
/// 文字里找不到按顺序出现的 3、2、1，或音频时长不像一句倒数，返回 null，
/// 调用方改用固定节奏。
List<Duration>? countdownCues(String text, int audioMs) {
  final t = text.replaceAll(RegExp(r'\s+'), '');
  if (t.isEmpty || audioMs < 800 || audioMs > 6000) return null;
  final i3 = t.indexOf(RegExp('[3三]'));
  if (i3 < 0) return null;
  final i2 = t.indexOf(RegExp('[2二]'), i3 + 1);
  if (i2 < 0) return null;
  final i1 = t.indexOf(RegExp('[1一]'), i2 + 1);
  if (i1 < 0) return null;
  var iGo = t.indexOf('开始', i1 + 1);
  if (iGo < 0) iGo = t.indexOf('出发', i1 + 1);

  Duration at(int index) =>
      Duration(milliseconds: (index / t.length * audioMs).round());

  final c3 = at(i3);
  final c2 = at(i2);
  final c1 = at(i1);
  // 没有「开始」：1 之后给一小段，不超过音频末尾。
  var go = iGo >= 0
      ? at(iGo)
      : c1 + Duration(milliseconds: (audioMs - c1.inMilliseconds).clamp(0, 900));
  // 每个数字至少亮 400 毫秒，免得一闪而过。为此结束点可能比音频末尾晚一点点
  // （没有「开始」、最后一个数字又贴着音频末尾时），宁可晚一两百毫秒也不一闪而过。
  const minShow = Duration(milliseconds: 400);
  var s2 = c2;
  var s1 = c1;
  if (s2 - c3 < minShow) s2 = c3 + minShow;
  if (s1 - s2 < minShow) s1 = s2 + minShow;
  if (go - s1 < minShow) go = s1 + minShow;
  return [c3, s2, s1, go];
}
