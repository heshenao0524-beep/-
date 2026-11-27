import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/models/generated_plan.dart';

void main() {
  test('确认方案时原样回传 /app/question 的四个字段', () {
    final response = <String, dynamic>{
      'code': 200,
      'msg': '操作成功',
      'questionnaire': {'goalCode': 'fat_loss', 'scheduleWeekdays': '1,3,5'},
      'planTemplate': {
        'name': '4 周减脂计划',
        'weeklyCount': 3,
        'sessionMinutes': 30,
        'items': [
          {'exerciseName': '深蹲', 'targetSets': 3, 'targetReps': 12},
        ],
      },
      'schedule': [
        {'dayOfWeekName': '周一', 'weekNo': 1, 'time': '19:30'},
      ],
      'meta': {'generatedBy': 'fallback'},
    };

    final plan = GeneratedPlan.fromJson(response);
    final payload = plan.confirmPayload;

    expect(
      payload.keys,
      containsAll(<String>[
        'questionnaire',
        'planTemplate',
        'schedule',
        'meta',
      ]),
    );
    expect(payload['questionnaire'], response['questionnaire']);
    expect(payload['planTemplate'], response['planTemplate']);
    expect(payload['schedule'], response['schedule']);
    expect(payload['meta'], response['meta']);
  });
}
