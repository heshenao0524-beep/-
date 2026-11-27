import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/api/business/plan_template_api.dart';
import 'package:flutter_lina/api/business/schedule_api.dart';
import 'package:flutter_lina/models/user_plan_schedule.dart';
import 'package:flutter_lina/network/lina_api_client.dart';

void main() {
  test('修改排期时间走 PUT /app/business/schedule，删除走 DELETE', () async {
    final client = _RecordingClient();
    final api = ScheduleApi(client);

    await api.updateSchedule(
      UserPlanSchedule(
        id: 7,
        planTemplateId: 10,
        scheduledDate: DateTime(2026, 11, 4, 19, 30),
        status: 'planned',
      ),
    );

    expect(client.lastMethod, 'PUT');
    expect(client.lastPath, '/app/business/schedule');
    expect(client.lastData?['id'], 7);
    expect(client.lastData?['planTemplateId'], 10);
    expect(client.lastData?['scheduledDate'], '2026-11-04 19:30');
    expect(client.lastData?['status'], 'planned');

    await api.deleteSchedule(7);
    expect(client.lastMethod, 'DELETE');
    expect(client.lastPath, '/app/business/schedule/7');
  });

  test('删除计划动作走 DELETE /app/business/planTemplate/mine/item/{id}', () async {
    final client = _RecordingClient();
    final api = PlanTemplateApi(client);

    await api.deleteItem(5);
    expect(client.lastMethod, 'DELETE');
    expect(client.lastPath, '/app/business/planTemplate/mine/item/5');
  });
}

class _RecordingClient extends LiNaApiClient {
  _RecordingClient() : super(baseUrl: 'http://localhost');

  String? lastMethod;
  String? lastPath;
  Map<String, Object?>? lastData;

  @override
  Future<Map<String, dynamic>> put(
    String path, {
    Map<String, Object?>? data,
  }) async {
    lastMethod = 'PUT';
    lastPath = path;
    lastData = data;
    return {'code': 200};
  }

  @override
  Future<Map<String, dynamic>> delete(String path) async {
    lastMethod = 'DELETE';
    lastPath = path;
    return {'code': 200};
  }
}
