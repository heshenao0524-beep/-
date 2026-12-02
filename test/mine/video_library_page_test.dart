import 'package:flutter/material.dart';
import 'package:flutter_lina/api/v1/video_v1_api.dart';
import 'package:flutter_lina/video/training_video_store.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_lina/pages/mine/video_library_page.dart';
import 'package:flutter_lina/pages/session/plan_video_review_page.dart';
import 'package:flutter_test/flutter_test.dart';

/// 视频列表接口还没在后端上线：真机实测返回 HTTP 404。
class _BrokenVideoApi extends VideoV1Api {
  _BrokenVideoApi() : super(LiNaApiClient(baseUrl: 'http://localhost'));

  @override
  Future<List<Map<String, dynamic>>> list() async =>
      throw const LiNaRequestException('系统接口404异常');
}

class _Clips extends TrainingVideoStore {
  _Clips(this.clips);
  final List<TrainingClip> clips;

  @override
  Future<List<TrainingClip>> loadClips() async => clips;
}

final pendingClip = TrainingClip(
  id: 'c1',
  ownerId: '',
  sessionId: 's1',
  exerciseCode: 'squat',
  exerciseName: '徒手深蹲',
  setIndex: 0,
  videoPath: '',
  trackPath: '',
  createdAt: DateTime(2026, 11, 30),
);

void main() {
  Future<void> open(WidgetTester tester, TrainingVideoStore store) async {
    final api = _BrokenVideoApi();
    await tester.pumpWidget(
      MaterialApp(
        home: VideoLibraryPage(
          api: api,
          store: store,
          uploader: TrainingVideoUploader(
            store: store,
            confirmConsent: () async => false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('已上传列表拿不到时，本机待上传的片段照常显示', (tester) async {
    await open(tester, _Clips([pendingClip]));
    expect(find.textContaining('连续回放'), findsOneWidget);
    expect(find.textContaining('徒手深蹲'), findsOneWidget);
    expect(find.text('系统接口404异常'), findsNothing);
  });

  testWidgets('旧版录像直接点开本机回放，其他账号录像不可见，同一次训练只列一条', (tester) async {
    TrainingClip row(String id, String? owner, String title) =>
        TrainingClip.fromJson({
          ...pendingClip.toJson(),
          'id': id,
          'owner_id': owner,
          'plan_title': title,
        })!;
    await open(
      tester,
      _Clips([
        row('a', '', '我的计划'),
        row('b', '', '我的计划'),
        row('c', null, '旧版隐私'),
        row('d', 'other', '其他账号'),
      ]),
    );
    expect(find.text('我的计划'), findsOneWidget);
    expect(find.text('旧版隐私'), findsOneWidget);
    expect(find.text('其他账号'), findsNothing);
    await tester.tap(find.text('旧版隐私'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final page = tester.widget<PlanVideoReviewPage>(
      find.byType(PlanVideoReviewPage),
    );
    expect(page.localOnly, isTrue);
    expect(page.plan.clips.single.id, 'c');
  });

  testWidgets('两边都没有时给一句人话，不露接口报错', (tester) async {
    await open(tester, _Clips(const []));
    expect(find.text('已上传的视频暂时拿不到，请稍后重试'), findsOneWidget);
    expect(find.text('系统接口404异常'), findsNothing);
  });
}
