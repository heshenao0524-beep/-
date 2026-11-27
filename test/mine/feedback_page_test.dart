import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/api/business/user_feedback_api.dart';
import 'package:flutter_lina/models/user_feedback.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_lina/pages/mine/feedback_list_page.dart';
import 'package:flutter_lina/pages/mine/feedback_page.dart';

void main() {
  testWidgets('填写反馈类型和内容后提交', (tester) async {
    _useDesignSize(tester);

    final api = _FakeFeedbackApi();
    await tester.pumpWidget(MaterialApp(home: FeedbackPage(api: api)));
    await tester.pumpAndSettle();

    expect(find.text('意见反馈'), findsOneWidget);
    expect(find.text('我的反馈'), findsOneWidget);

    // 空内容先校验
    await tester.dragUntilVisible(
      find.text('提交反馈'),
      find.byType(ListView),
      const Offset(0, -300),
    );
    await tester.tap(find.text('提交反馈'));
    await tester.pumpAndSettle();
    expect(find.text('请填写反馈内容'), findsOneWidget);
    expect(api.content, isNull);
    // 等第一个 SnackBar 消失，避免后面的提交结果排在它后面
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    // 填类型和内容
    await tester.dragUntilVisible(
      find.text('功能建议'),
      find.byType(ListView),
      const Offset(0, 300),
    );
    await tester.tap(find.text('功能建议'));
    await tester.enterText(find.byType(TextField).first, '希望增加夜间模式');

    await tester.dragUntilVisible(
      find.text('提交反馈'),
      find.byType(ListView),
      const Offset(0, -300),
    );
    await tester.tap(find.text('提交反馈'));
    await tester.pumpAndSettle();

    expect(api.feedbackType, 'suggestion');
    expect(api.content, '希望增加夜间模式');
    expect(api.contact, '');
    expect(find.text('反馈已提交，感谢你的反馈'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('我的反馈列表展示处理状态、官方回复并支持状态筛选', (tester) async {
    _useDesignSize(tester);

    final api = _FakeFeedbackListApi();
    await tester.pumpWidget(MaterialApp(home: FeedbackListPage(api: api)));
    await tester.pumpAndSettle();

    expect(find.text('我的反馈'), findsOneWidget);
    expect(find.text('共 2 条反馈'), findsOneWidget);
    expect(find.text('问题反馈'), findsOneWidget);
    expect(find.text('已处理'), findsNWidgets(2)); // 筛选 chip + 状态标签
    expect(find.text('登录页闪退'), findsOneWidget);
    expect(find.text('官方回复'), findsOneWidget);
    expect(find.text('已修复，请升级到最新版本'), findsOneWidget);
    expect(find.text('功能建议'), findsOneWidget);
    expect(find.text('待处理'), findsNWidgets(2));

    await tester.tap(find.text('已处理').first);
    await tester.pumpAndSettle();

    expect(api.statuses.last, 'resolved');
    expect(find.text('共 2 条反馈'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _FakeFeedbackApi extends UserFeedbackApi {
  _FakeFeedbackApi() : super(LiNaApiClient(baseUrl: 'http://localhost'));

  String? feedbackType;
  String? content;
  String? contact;

  @override
  Future<UserFeedback> submit({
    required String feedbackType,
    required String content,
    String? contact,
    List<String> images = const [],
  }) async {
    this.feedbackType = feedbackType;
    this.content = content;
    this.contact = contact;
    return UserFeedback(
      id: 1,
      feedbackType: feedbackType,
      content: content,
      status: 'pending',
    );
  }
}

class _FakeFeedbackListApi extends UserFeedbackApi {
  _FakeFeedbackListApi() : super(LiNaApiClient(baseUrl: 'http://localhost'));

  final List<String?> statuses = [];

  @override
  Future<UserFeedbackPageData> listMine({
    String? feedbackType,
    String? status,
    int pageNum = 1,
    int pageSize = 10,
  }) async {
    statuses.add(status);
    return UserFeedbackPageData(
      rows: [
        UserFeedback(
          id: 1,
          feedbackType: 'problem',
          content: '登录页闪退',
          contact: '138****8000',
          status: 'resolved',
          reply: '已修复，请升级到最新版本',
          repliedAt: DateTime(2026, 11, 4, 9),
          createdAt: DateTime(2026, 11, 3, 10),
        ),
        UserFeedback(
          id: 2,
          feedbackType: 'suggestion',
          content: '希望支持夜间模式',
          status: 'pending',
          createdAt: DateTime(2026, 11, 4, 8),
        ),
      ],
      total: 2,
    );
  }
}

/// 设计稿是 390 × 844，按 3 倍屏换算成物理像素。
void _useDesignSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}
