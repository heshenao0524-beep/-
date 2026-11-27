import 'package:flutter_lina/voice/realtime/leak_detector.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final detector = LeakDetector(toolNames: ['start_set', 'end_set']);

  test('normal coaching lines pass', () {
    for (final text in [
      '七',
      '六，手腕立住',
      '对，就是这样',
      '这组是蝴蝶机夹胸',
      '手肘放低，手腕立住',
      '去看一下手机上的复盘',
    ]) {
      expect(detector.check(text), isNull, reason: text);
    }
  });

  test('observation markers are caught', () {
    expect(detector.check('[观察] 第2组 第7次'), 'marker');
    expect(detector.check('[需要回应] 先报七'), 'marker');
  });

  test('the your-turn hint and a made-up tool tag are caught', () {
    expect(detector.check('你的回合：他说开始吧'), 'marker');
    expect(detector.check('你的回合，他说开始吧'), isNull, reason: '平常口语不拦');
    expect(detector.check('[工具] 好了'), 'marker');
  });

  test('state names are caught', () {
    expect(detector.check('现在是 IN_SET 状态'), 'state');
    expect(detector.check('进入 REVIEW'), 'state');
  });

  test('tool names and identifiers are caught', () {
    expect(detector.check('我调用 start_set'), 'tool');
    expect(detector.check('rep_count 是 7'), 'identifier');
  });

  test('json, stack traces and error codes are caught', () {
    expect(detector.check('{"rep_count": 7}'), 'json');
    expect(detector.check('Exception: socket closed'), 'stack');
    expect(detector.check('出错了 HTTP 500'), 'error_code');
  });

  test('system words are caught', () {
    expect(detector.check('系统日志显示你塌腕'), 'system_word');
    expect(detector.check('检测到错误类型是塌腕'), 'system_word');
  });
}
