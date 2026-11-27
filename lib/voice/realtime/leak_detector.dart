/// 检测教练转写里是否出现了本应只给模型看的系统内容。
///
/// 只做识别，不决定怎么处理：命中后由桥接层取消当前回复并记日志。
class LeakDetector {
  LeakDetector({Iterable<String> toolNames = const []})
    : _toolNames = toolNames.toSet();

  final Set<String> _toolNames;

  /// 状态机状态名。
  static const _stateNames = [
    'NO_SESSION',
    'OPENING',
    'READY',
    'COUNTDOWN',
    'IN_SET',
    'SET_END',
    'REVIEW',
    'PAUSED',
    'PERSON_LOST',
    'CLOSING',
  ];

  // “你的回合：”是我们写进会话历史的回合提示；“[工具]”是真机上模型自己编的标签。
  static final _marker = RegExp(r'\[(观察|需要回应|背景|系统|工具)\]|你的回合[:：]');
  static final _snake = RegExp(r'\b[a-z]+(?:_[a-z0-9]+)+\b');
  static final _stack = RegExp(
    r'(Exception|Error:|StackTrace|#\d+\s+\S+\s+\(|at\s+\S+\.dart|Traceback)',
  );
  static final _json = RegExp(r'[{\[]\s*"[^"]+"\s*:');
  static final _errorCode = RegExp(r'\b(ERR|E)[_-]?\d{3,}\b|\bHTTP\s?\d{3}\b');
  static final _words = RegExp(r'(系统日志|系统提示|观察消息|工具调用|调试信息|检测到错误类型)');

  /// 返回命中的类别；没有泄露返回 null。
  String? check(String text) {
    if (text.isEmpty) return null;
    if (_marker.hasMatch(text)) return 'marker';
    for (final s in _stateNames) {
      if (text.contains(s)) return 'state';
    }
    for (final t in _toolNames) {
      if (text.contains(t)) return 'tool';
    }
    if (_json.hasMatch(text)) return 'json';
    if (_stack.hasMatch(text)) return 'stack';
    if (_errorCode.hasMatch(text)) return 'error_code';
    if (_snake.hasMatch(text)) return 'identifier';
    if (_words.hasMatch(text)) return 'system_word';
    return null;
  }
}
