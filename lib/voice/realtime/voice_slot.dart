import 'realtime_bridge.dart';

/// 一条待发声的请求。
class SlotRequest {
  SlotRequest({
    required this.id,
    required this.priority,
    required this.createdAt,
    this.expiresAt,
    this.onPlaybackStart,
    this.isTrainingCue = false,
  });

  final int id;
  final ObservationPriority priority;
  final DateTime createdAt;
  final DateTime? expiresAt;
  final void Function()? onPlaybackStart;
  final bool isTrainingCue;

  bool isExpired(DateTime now) => expiresAt != null && now.isAfter(expiresAt!);
}

/// 单一发声槽：同一时刻只有一句话在说。
///
/// 规则：
/// - 新请求到来时，正在说的同级或更低级请求被取消，换成新的。
/// - 正在说的请求不会被更低级的打断：安全提醒 > 回应他 > 报数。
/// - 过期的请求不再开口，由调用方丢弃。
class VoiceSlot {
  SlotRequest? _active;

  /// 一条回复超过这么久还没结束，就当它卡住了，平常的回合可以取代它。
  static const staleAfter = Duration(seconds: 8);

  SlotRequest? get active => _active;

  /// 新请求是否可以取代当前发声。true 表示调用方应取消当前回复再说新的。
  bool canPreempt(SlotRequest next) {
    final cur = _active;
    if (cur == null) return true;
    // 平常的回合（组中每一下动作）不去切断她正在说的话：她在纠错、在回他，
    // 新的一下只把事实放进上下文。回复一直没结束（卡住）的不算，不能永远占着。
    if (next.priority == ObservationPriority.normal) {
      return next.createdAt.difference(cur.createdAt) > staleAfter;
    }
    // 不能被更低优先级的打断：报数（normal）不能打断她在回应他（high）或安全提醒。
    // 真机反馈：教练为了报数会把正在说的话掐掉，交流体验很差。
    return next.priority.index <= cur.priority.index;
  }

  /// 占用发声槽。返回被取代的请求（没有则为 null）。
  /// 调用前应先用 [canPreempt] 判断。
  SlotRequest? acquire(SlotRequest next) {
    final replaced = _active;
    _active = next;
    return replaced;
  }

  /// 发声结束或被取消时释放。只释放同一个请求，避免误释放新请求。
  void release(int id) {
    if (_active?.id == id) _active = null;
  }

  void clear() => _active = null;
}
