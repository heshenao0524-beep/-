import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_lina/pages/session/plan_video_review_page.dart';
import 'package:flutter_lina/video/training_video_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// 模拟解码器发出结束事件，不需要摄像头、网络或用户画面。
class _Player extends VideoPlayerPlatform {
  final sources = <DataSource>[];
  final events = <StreamController<VideoEvent>>[];
  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    sources.add(options.dataSource);
    events.add(
      StreamController<VideoEvent>()..add(
        VideoEvent(
          eventType: VideoEventType.initialized,
          size: const Size(320, 240),
          duration: const Duration(seconds: 2),
        ),
      ),
    );
    return events.length - 1;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => events[playerId].stream;
  @override
  Future<void> dispose(int playerId) => events[playerId].close();
  @override
  Future<void> play(int playerId) async {}
  @override
  Future<void> pause(int playerId) async {}
  @override
  Future<void> seekTo(int playerId, Duration position) async {}
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;
  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      const SizedBox.shrink();
}

void main() {
  testWidgets('同一次计划优先打开本机文件，暂停不跳段，播放完毕自动换动作和错误记录', (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final platform = _Player();
    final previous = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = platform;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    final dir = Directory.systemTemp.createTempSync('lina-synthetic-player');
    addTearDown(() => dir.deleteSync(recursive: true));
    final clips = [
      for (var i = 0; i < 2; i++)
        TrainingClip(
          id: '$i',
          sessionId: 's',
          exerciseCode: '$i',
          exerciseName: '动作$i',
          setIndex: i,
          videoPath: '${dir.path}/$i.mp4',
          trackPath: '${dir.path}/$i.json',
          createdAt: DateTime(2026, 12, 1, 9, i),
          remoteUrl: 'https://example.invalid/$i',
          errors: {
            '错误$i': [1],
          },
        ),
    ];
    for (final c in clips) {
      File(c.videoPath).writeAsBytesSync([1]);
    }
    await tester.pumpWidget(
      MaterialApp(
        home: PlanVideoReviewPage(plan: TrainingVideoPlan.group(clips).single),
      ),
    );
    Future<void> waitSource(int n) async {
      for (int i = 0; i < 50 && platform.sources.length < n; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pump();
      expect(platform.sources.length, n);
    }

    await waitSource(1);
    expect(platform.sources.single.sourceType, DataSourceType.file);
    expect(find.text('错误0'), findsOneWidget);
    await tester.tap(find.byTooltip('暂停'));
    await tester.pump();
    expect(platform.sources.length, 1);
    await tester.tap(find.byTooltip('播放'));
    platform.events.first.add(VideoEvent(eventType: VideoEventType.completed));
    await tester.pump();
    await waitSource(2);
    expect(platform.sources.last.sourceType, DataSourceType.file);
    expect(platform.sources.last.uri, endsWith('/1.mp4'));
    expect(find.text('错误1'), findsOneWidget);
    expect(find.text('错误0'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
