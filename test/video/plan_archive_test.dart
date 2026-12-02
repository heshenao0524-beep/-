import 'dart:io';

import 'package:flutter_lina/video/training_video_store.dart';
import 'package:flutter_test/flutter_test.dart';

TrainingClip clip(
  int i,
  String run, {
  String? owner = '',
  String? title = '上肢训练',
}) => TrainingClip(
  id: '$i',
  sessionId: run,
  ownerId: owner,
  planTitle: title,
  exerciseCode: 'ex${i % 2}',
  exerciseName: i.isEven ? '夹胸' : '推胸',
  setIndex: i % 3,
  createdAt: DateTime(2026, 12, 1, 9, i),
  videoPath: 'v$i.mp4',
  trackPath: 'v$i.json',
);

void main() {
  test('按执行而非组、动作或模板聚合，恢复片段按时间播放；历史缺失 ID 不误合并', () {
    final plans = TrainingVideoPlan.group([
      clip(4, 'b'),
      clip(3, 'a'),
      clip(1, 'a'),
      clip(2, 'a'),
    ]);
    expect(plans.map((p) => p.title), ['上肢训练', '上肢训练']);
    expect(plans.last.clips.map((c) => c.id), ['1', '2', '3']);
    expect(plans.last.actions, ['推胸', '夹胸']);
    final old = TrainingVideoPlan.group([
      clip(1, 'old', owner: null, title: null),
      clip(2, 'old', owner: null, title: null),
    ]).single;
    expect(old.title, '推胸、夹胸');
    expect(TrainingVideoPlan.group([clip(1, ''), clip(2, '')]).length, 2);
  });
  test('录像器与上传器并发登记、标记备份不互相覆盖，清单损坏不覆盖原件', () async {
    final root = await Directory.systemTemp.createTemp('lina_archive');
    addTearDown(() => root.delete(recursive: true));
    final a = TrainingVideoStore(rootDirectory: () async => root),
        b = TrainingVideoStore(rootDirectory: () async => root);
    await a.addClip(clip(1, 's1'));
    await Future.wait([
      b.updateClip(clip(1, 's1').copyWith(uploaded: true)),
      for (var i = 2; i < 20; i++) (i.isEven ? a : b).addClip(clip(i, 's1')),
    ]);
    final rows = await b.loadClips();
    expect(rows.length, 19);
    expect(rows.first.uploaded, isTrue);
    final manifest = File('${root.path}/training_videos/clips.json');
    await manifest.writeAsString('{damaged');
    await expectLater(a.addClip(clip(21, 's1')), throwsFormatException);
    expect(await manifest.readAsString(), '{damaged');
  });
  test('旧版无账号录像、其他账号录像都不补传；无远端凭据不宣称备份成功', () async {
    final root = await Directory.systemTemp.createTemp('lina_archive');
    addTearDown(() => root.delete(recursive: true));
    final store = TrainingVideoStore(rootDirectory: () async => root);
    for (final (i, owner) in [null, 'other', ''].indexed) {
      final c = clip(i, 's', owner: owner);
      final path = '${root.path}/$i.mp4';
      await File(path).writeAsBytes([1]);
      await store.addClip(
        TrainingClip.fromJson({...c.toJson(), 'video_path': path})!,
      );
    }
    final calls = <String>[];
    await TrainingVideoUploader(
      store: store,
      confirmConsent: () async => true,
      upload: (path) async {
        calls.add(path);
        return {};
      },
    ).uploadPending();
    expect(calls, ['${root.path}/2.mp4']);
    expect((await store.loadClips()).any((c) => c.uploaded), isFalse);
  });
}
