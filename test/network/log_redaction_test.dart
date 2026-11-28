import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final client = LiNaApiClient(baseUrl: 'http://127.0.0.1:1');

  const request = {
    'preferences': [
      {'text': '膝盖不好'},
    ],
    'bodyStatus': [
      {'text': '腰疼'},
    ],
    'injuryCodes': ['knee'],
    'currentWeightKg': 80,
    'bodyFatPct': 20,
    'goalNote': '减肥',
    'goalCode': 'lose',
  };

  for (final response in [false, true]) {
    test('日志脱敏：记忆、伤病、问卷、身体数据（response=$response）', () {
      final out = client.redactForLog(request, response: response);
      expect(out, isNot(contains('膝盖不好')));
      expect(out, isNot(contains('腰疼')));
      expect(out, isNot(contains('knee')));
      expect(out, isNot(contains('80')));
      expect(out, isNot(contains('减肥')));
      expect(out, contains('goalCode'));
      expect(out, contains('lose'));
    });
  }
}
