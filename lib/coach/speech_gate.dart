import 'dart:async';

/// 等教练把下一句话说完，再执行一个动作；教练不开口或说得太久就按时间兜底。
///
/// 用于强制复盘：教练要先说“停下、放下重量、看手机”，说完才停止识别。
/// 如果在教练说话前就停，用户还没听到提醒就被带到暂停页。
///
/// 流程：
/// 1. [arm] 开始等待，同时开两个兜底计时。
/// 2. 教练开口（[onSpeechStart]）后，开始等它说完，不再按“没开口”超时。
/// 3. 教练说完（[onSpeechEnd]）立即触发。
/// 4. 没开口超过 [noSpeechTimeout] 触发（教练不可用、回复被取消）。
/// 5. 开口后超过 [maxSpeech] 仍没说完也触发，避免用户被卡太久。
class SpeechGate {
  SpeechGate({required this.noSpeechTimeout, required this.maxSpeech});

  /// 教练一直没开口时最多等多久。
  final Duration noSpeechTimeout;

  /// 教练开口后最多等多久。
  final Duration maxSpeech;

  Timer? _noSpeech;
  Timer? _maxSpeech;
  void Function()? _action;
  bool _speaking = false;

  bool get armed => _action != null;
  bool get speaking => _speaking;

  /// 开始等待。已经在等时重新计时，只保留最新的动作。
  void arm(void Function() action) {
    cancel();
    _action = action;
    _noSpeech = Timer(noSpeechTimeout, _fire);
  }

  /// 教练开始说话。
  void onSpeechStart() {
    if (!armed) return;
    _speaking = true;
    _noSpeech?.cancel();
    _noSpeech = null;
    _maxSpeech ??= Timer(maxSpeech, _fire);
  }

  /// 教练说完。没在等，或者没听到开口就收到结束，都不触发（可能是别的话的结尾）。
  void onSpeechEnd() {
    if (!armed || !_speaking) return;
    _fire();
  }

  /// 放弃等待，不执行动作。
  void cancel() {
    _noSpeech?.cancel();
    _maxSpeech?.cancel();
    _noSpeech = null;
    _maxSpeech = null;
    _action = null;
    _speaking = false;
  }

  void _fire() {
    final action = _action;
    cancel();
    action?.call();
  }
}
