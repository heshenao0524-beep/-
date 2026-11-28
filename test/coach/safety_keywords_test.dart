import 'package:flutter_lina/coach/safety_keywords.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('pain and discomfort trigger', () {
    for (final t in [
      '我膝盖有点疼',
      '肩膀好痛',
      '有点不舒服',
      '我好像受伤了',
      '腿抽筋了',
      '头晕',
      '手腕疼，停一下',
    ]) {
      expect(SafetyKeywords.triggered(t), isTrue, reason: t);
    }
  });

  test('negated or harmless sentences do not trigger', () {
    for (final t in [
      '不疼',
      '一点都不痛',
      '没受伤',
      '这个重量不痛不痒',
      '没有不舒服',
      '做得很痛快',
      '再来一个',
      '准备好了',
      '',
    ]) {
      expect(SafetyKeywords.triggered(t), isFalse, reason: t);
    }
  });

  test('spaces inside a clause are ignored', () {
    expect(SafetyKeywords.triggered('我 疼！'), isTrue);
  });

  test('a negation only counts inside its own clause', () {
    // 前一句的否定不能把后一句的真实不适盖掉。
    for (final t in ['不，疼', '别停，疼', '不行了，疼', '没事，肩膀疼', '没有，膝盖疼']) {
      expect(SafetyKeywords.triggered(t), isTrue, reason: t);
    }
    // 同一句里的否定照旧有效，后一句没有不适也不触发。
    for (final t in ['不疼，继续', '没有不舒服，再来一组', '一点都不痛。准备好了']) {
      expect(SafetyKeywords.triggered(t), isFalse, reason: t);
    }
  });

  test('a negation elsewhere does not hide a real complaint', () {
    expect(SafetyKeywords.triggered('肩膀不疼但是膝盖疼'), isTrue);
  });

  test('new discomfort words trigger', () {
    for (final t in ['有点难受', '胸闷', '我心慌', '想吐', '不太舒服', '喘不过气']) {
      expect(SafetyKeywords.triggered(t), isTrue, reason: t);
    }
  });

  test('new words respect negation in their own clause', () {
    for (final t in ['不难受', '没有胸闷', '不心慌', '不想吐', '没有不太舒服']) {
      expect(SafetyKeywords.triggered(t), isFalse, reason: t);
    }
  });

  test('doubt or worry prefixes are not negations', () {
    for (final t in ['不知道是不是拉伤', '是不是扭伤了', '怕受伤', '担心难受', '好像受伤']) {
      expect(SafetyKeywords.triggered(t), isTrue, reason: t);
    }
  });
}
