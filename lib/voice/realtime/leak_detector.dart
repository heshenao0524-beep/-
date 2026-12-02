/// 检测教练转写里是否出现了本应只给模型看的系统内容。
///
/// 只做识别，不决定怎么处理：命中后由桥接层取消当前回复并记日志。
class LeakDetector {
  LeakDetector({Iterable<String> toolNames = const []})
    : _toolNames = toolNames.toSet();

  final Set<String> _toolNames;

  /// 状态机 8 个状态的名字。和 TrainingState 是否一致由 leak_detector_test.dart 保证。
  static const _stateNames = [
    'prepareDemo',
    'prepareCameraGuide',
    'prepareReadyCheck',
    'prepareCountdown',
    'guiding',
    'resting',
    'forcedPause',
    'completed',
  ];

  /// 原样 / 全大写 / 全小写三种写法都算泄露。
  static final _stateSpellings = [
    for (final n in _stateNames) ...[n, n.toUpperCase(), n.toLowerCase()],
  ];

  /// 测试用：当前检测的状态名。
  static List<String> get stateNames => List.unmodifiable(_stateSpellings);

  // “你的回合：”是我们写进会话历史的回合提示；“[工具]”是真机上模型自己编的标签；
  // 英文方括号长句是模型把自己的内部指令念了出来（真机上出现过）。
  static final _marker = RegExp(r'\[(观察|需要回应|背景|系统|工具)\]|你的回合[:：]');
  static final _englishBracket = RegExp(r"\[[A-Za-z]+(?:\s+[A-Za-z']+){3,}[^\[\]]*\]");
  static final _snake = RegExp(r'\b[a-z]+(?:_[a-z0-9]+)+\b');
  static final _stack = RegExp(
    r'(Exception|Error:|StackTrace|#\d+\s+\S+\s+\(|at\s+\S+\.dart|Traceback)',
  );
  static final _json = RegExp(r'[{\[]\s*"[^"]+"\s*:');
  static final _errorCode = RegExp(r'\b(ERR|E)[_-]?\d{3,}\b|\bHTTP\s?\d{3}\b');
  static final _words = RegExp(r'(训练页面背景|系统日志|系统提示|观察消息|工具调用|调试信息|检测到错误类型)');

  /// 返回命中的类别；没有泄露返回 null。
  String? check(String text) {
    if (text.isEmpty) return null;
    if (_marker.hasMatch(text)) return 'marker';
    if (_englishBracket.hasMatch(text)) return 'marker';
    for (final s in _stateSpellings) {
      if (text.contains(s)) return 'state';
    }
    for (final t in _toolNames) {
      if (text.contains(t)) return 'tool';
    }
    if (_json.hasMatch(text)) return 'json';
    if (_stack.hasMatch(text)) return 'stack';
    if (_errorCode.hasMatch(text)) return 'error_code';
    if (_snake.hasMatch(text)) return 'identifier';
    if (RegExp(r'^\s*(?:回复|语音|内容)?生成失败').hasMatch(text)) return 'service_error';
    if (_words.hasMatch(text)) return 'system_word';
    return null;
  }
}
