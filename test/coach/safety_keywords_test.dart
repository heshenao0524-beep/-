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

  test('punctuation and spaces are ignored', () {
    expect(SafetyKeywords.triggered('我 疼！'), isTrue);
    expect(SafetyKeywords.triggered('不，疼'), isFalse);
  });

  test('a negation elsewhere does not hide a real complaint', () {
    expect(SafetyKeywords.triggered('肩膀不疼但是膝盖疼'), isTrue);
  });
}
