import 'package:flutter_lina/voice/realtime/heard_up_to.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('heardUpTo', () {
    test('按已播放比例截断，退到最后一个句末标点', () {
      expect(heardUpTo('好的，我们开始。先做第一组。然后休息。', 0.5), '好的，我们开始');
    });

    test('没有句末标点时退到逗号，不带标点', () {
      expect(heardUpTo('那我们，换个动作试试看', 0.6), '那我们');
    });

    test('还没听到一个完整分句：返回空', () {
      expect(heardUpTo('我们先调整一下', 0.3), '');
      expect(heardUpTo('你好。', 0), '');
      expect(heardUpTo('你好。', double.nan), '');
      expect(heardUpTo('', 0.5), '');
    });

    test('全部播完：到最后一句', () {
      expect(heardUpTo('好的。开始。', 1.0), '好的。开始');
    });

    test('全部播完但末尾没有句读：整段都听到了', () {
      expect(heardUpTo('好的。开始', 1.0), '好的。开始');
      expect(heardUpTo('那我们，换个动作试试看', 1.0), '那我们，换个动作试试看');
    });
  });

  test('interruptedNotice 带上用户听到的部分和不复述的要求', () {
    final notice = interruptedNotice('好的，我们开始');
    expect(notice, contains('「好的，我们开始」'));
    expect(notice, contains('不要复述'));
  });
}