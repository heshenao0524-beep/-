/// A short playout cushion, learned from recent *continuous* 24 kHz media,
/// including idle PCM. A turn with smooth delivery pays no fixed startup tax.
class LivePlayoutTiming {
  int? _lastAt, _lastStart, _lastEnd;
  int? _anchorAt, _anchorEnd;
  int _continuous = 0;
  bool _atLiveEdge = false;
  // Only true for a contiguous frame whose media deadline has arrived. A
  // server sending future audio in a burst must not cause us to clip a phrase.
  bool get atLiveEdge => _atLiveEdge;
  final _late = <int>[];

  void observe(int atMs, Object? start, Object? end) {
    _atLiveEdge = false;
    if (start is! num || end is! num || end <= start) {
      _anchorAt = _lastAt = null;
      _continuous = 0;
      return;
    }
    final s = start.round(), e = end.round();
    final at = _lastAt, last = _lastStart;
    if (at != null && last != null && s == _lastEnd && atMs - at < 5000) {
      _continuous++;
      _atLiveEdge = _continuous >= 3 && atMs - _anchorAt! >= e - _anchorEnd!;
    } else {
      _anchorAt = atMs;
      _anchorEnd = e;
      _continuous = 0;
    }
    if (at != null && last != null && s == _lastEnd && atMs - at < 1000) {
      final late = atMs - at - (s - last);
      _late.add(late > 20 ? late.clamp(0, 120) : 0);
      if (_late.length > 12) _late.removeAt(0);
    } else {
      _late.clear();
    }
    _lastStart = s;
    _lastEnd = e;
    _lastAt = atMs;
  }

  int get leadMs => _late.fold(0, (a, b) => a > b ? a : b);
}
