import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/api/business/user_feedback_api.dart';
import 'package:flutter_lina/network/lina_api_client.dart';

void main() {
  test('提交反馈走 POST /app/monitor/feedback，并解析返回的反馈', () async {
    final client = _RecordingClient();
    final api = UserFeedbackApi(client);

    final feedback = await api.submit(
      feedbackType: 'problem',
      content: '登录页闪退',
      contact: '13800138000',
      images: const ['/profile/upload/a.png'],
    );

    expect(client.lastMethod, 'POST');
    expect(client.lastPath, '/app/monitor/feedback');
    expect(client.lastData?['feedbackType'], 'problem');
    expect(client.lastData?['content'], '登录页闪退');
    expect(client.lastData?['contact'], '13800138000');
    expect(client.lastData?['images'], ['/profile/upload/a.png']);

    expect(feedback.id, 9);
    expect(feedback.status, 'pending');
    expect(feedback.createdAt, DateTime(2026, 11, 4, 15, 0));
  });

  test('我的反馈列表走 /mine，传分页和状态并解析 rows/total', () async {
    final client = _RecordingClient();
    final api = UserFeedbackApi(client);

    final page = await api.listMine(
      status: 'resolved',
      pageNum: 2,
      pageSize: 10,
    );

    expect(client.lastMethod, 'GET');
    expect(client.lastPath, '/app/monitor/feedback/mine');
    expect(client.lastQuery?['pageNum'], 2);
    expect(client.lastQuery?['pageSize'], 10);
    expect(client.lastQuery?['status'], 'resolved');

    expect(page.total, 1);
    final feedback = page.rows.single;
    expect(feedback.feedbackType, 'problem');
    expect(feedback.typeLabel, '问题反馈');
    expect(feedback.statusLabel, '已处理');
    expect(feedback.hasReply, isTrue);
    expect(feedback.reply, '已修复，请升级到最新版本');
    expect(feedback.images, ['/profile/upload/a.png']);
  });
}

class _RecordingClient extends LiNaApiClient {
  _RecordingClient() : super(baseUrl: 'http://localhost');

  String? lastMethod;
  String? lastPath;
  Map<String, Object?>? lastData;
  Map<String, Object?>? lastQuery;

  @override
  Future<Map<String, dynamic>> post(
    String path, {
    Map<String, Object?>? data,
    bool useToken = true,
  }) async {
    lastMethod = 'POST';
    lastPath = path;
    lastData = data;
    return {
      'code': 200,
      'data': {
        'id': 9,
        'feedbackType': 'problem',
        'content': '登录页闪退',
        'contact': '13800138000',
        'images': ['/profile/upload/a.png'],
        'status': 'pending',
        'createdAt': '2026-11-04 15:00:00',
      },
    };
  }

  @override
  Future<Map<String, dynamic>> get(
    String path, {
    Map<String, Object?>? queryParameters,
    bool useToken = true,
    Duration? timeout,
  }) async {
    lastMethod = 'GET';
    lastPath = path;
    lastQuery = queryParameters;
    return {
      'total': 1,
      'rows': [
        {
          'id': 1,
          'feedbackType': 'problem',
          'content': '登录页闪退',
          'images': '/profile/upload/a.png',
          'status': 'resolved',
          'reply': '已修复，请升级到最新版本',
          'repliedAt': '2026-11-04 09:00:00',
          'createdAt': '2026-11-03 10:00:00',
        },
      ],
    };
  }
}
