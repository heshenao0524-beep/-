import 'dart:io';

import 'package:flutter_lina/video/training_video_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory temp;
  late TrainingVideoStore store;
  late TrainingClip clip;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('lina_uploader_test');
    store = TrainingVideoStore(rootDirectory: () async => temp);
    final paths = await store.prepareClipPaths(
      sessionId: 's1',
      exerciseCode: 'pec_fly',
      setIndex: 1,
      attempt: 0,
      segment: 0,
    );
    await File(paths.videoPath).writeAsBytes([1, 2, 3]);
    await File(paths.trackPath).writeAsString('{"frames":[]}');
    clip = TrainingClip(
      id: 'c1',
      ownerId: '',
      sessionId: 's1',
      exerciseCode: 'pec_fly',
      exerciseName: '蝴蝶机夹胸',
      setIndex: 1,
      videoPath: paths.videoPath,
      trackPath: paths.trackPath,
      createdAt: DateTime(2026, 1, 1),
      errors: const {
        '耸肩': [2],
      },
    );
    await store.addClip(clip);
  });

  tearDown(() async {
    await temp.delete(recursive: true);
  });

  test('consent=false 绝不发上传请求，本地保留', () async {
    var calls = 0;
    final uploader = TrainingVideoUploader(
      store: store,
      confirmConsent: () async => false,
      upload: (path) async {
        calls++;
        return {};
      },
    );
    await uploader.uploadPending();
    expect(calls, 0);
    final clips = await store.loadClips();
    expect(clips.single.uploaded, isFalse);
    expect(await File(clip.videoPath).exists(), isTrue);
  });

  test('确认授权失败（抛异常）按未同意处理', () async {
    var calls = 0;
    final uploader = TrainingVideoUploader(
      store: store,
      confirmConsent: () async => throw StateError('network'),
      upload: (path) async {
        calls++;
        return {};
      },
    );
    await uploader.uploadPending();
    expect(calls, 0);
    expect((await store.loadClips()).single.uploaded, isFalse);
  });

  test('上传成功：登记远端 id、保留本地 mp4、保留轨迹 JSON', () async {
    final uploader = TrainingVideoUploader(
      store: store,
      confirmConsent: () async => true,
      upload: (path) async {
        expect(path, clip.videoPath);
        return {'id': 42, 'url': 'https://cdn/v/42.mp4'};
      },
    );
    await uploader.uploadPending();
    final updated = (await store.loadClips()).single;
    expect(updated.uploaded, isTrue);
    expect(updated.remoteId, '42');
    expect(updated.remoteUrl, 'https://cdn/v/42.mp4');
    expect(updated.errors, clip.errors);
    expect(await File(clip.videoPath).exists(), isTrue);
    expect(await File(clip.trackPath).exists(), isTrue);

    // 再跑一遍：已上传的不再重复上传。
    var calls = 0;
    final again = TrainingVideoUploader(
      store: store,
      confirmConsent: () async => true,
      upload: (path) async {
        calls++;
        return {};
      },
    );
    await again.uploadPending();
    expect(calls, 0);
  });

  test('上传失败不抛出，本地保留待下次', () async {
    final uploader = TrainingVideoUploader(
      store: store,
      confirmConsent: () async => true,
      upload: (path) async => throw StateError('offline'),
    );
    await uploader.uploadPending();
    final clips = await store.loadClips();
    expect(clips.single.uploaded, isFalse);
    expect(await File(clip.videoPath).exists(), isTrue);
  });

  test('视频文件丢失不删除原有轨迹和计划登记', () async {
    await File(clip.videoPath).delete();
    final uploader = TrainingVideoUploader(
      store: store,
      confirmConsent: () async => true,
      upload: (path) async => {},
    );
    await uploader.uploadPending();
    expect((await store.loadClips()).single.uploaded, isFalse);
  });

  test('按远端 id 找回本地登记（复盘取轨迹用）', () async {
    await store.updateClip(clip.copyWith(uploaded: true, remoteId: '42'));
    expect((await store.clipByRemoteId('42'))?.id, 'c1');
    expect(await store.clipByRemoteId('404'), isNull);
  });

  test('removeClip 删除登记与本地文件', () async {
    await store.removeClip('c1');
    expect(await store.loadClips(), isEmpty);
    expect(await File(clip.videoPath).exists(), isFalse);
    expect(await File(clip.trackPath).exists(), isFalse);
  });
}
