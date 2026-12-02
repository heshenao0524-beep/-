import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_lina/fitness/fitness_action.dart';
import 'package:flutter_lina/fitness/fitness_worker.dart';
import 'package:flutter_lina/memory/memory_provider.dart';
import 'package:flutter_lina/memory/memory_store.dart';
import 'package:flutter_lina/models/exercise.dart';
import 'package:flutter_lina/pages/counter/exercise_counter_screen.dart';
import 'package:flutter_lina/coach/coach_link.dart';
import 'package:flutter_lina/coach/coach_runtime.dart';
import 'package:flutter_lina/coach/coach_prompts.dart';
import 'package:flutter_lina/coach/training_state_machine.dart';
import 'package:flutter_lina/voice/realtime/realtime_bridge.dart';
import 'package:ultralytics_yolo/ultralytics_yolo.dart';

/// 页面测试不碰录音和网络：教练直接标为不可用，训练照常。
Future<CoachRuntime?> noCoach({
  required Map<String, dynamic> action,
  required TrainingPromptInput prompt,
  required OpeningFacts facts,
  required ValueNotifier<CoachLink> link,
  RealtimeBridge? bridgeOverride,
  void Function()? tone,
  MicInput? mic,
  TrainingStateMachine? machine,
}) async {
  link.value = CoachLink.unavailable;
  return null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const storage = MethodChannel('plugins.flutter.io/path_provider');
  const model = MethodChannel('yolo_single_image_channel');
  const share = MethodChannel('dev.fluttercommunity.plus/share');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory directory;
  Map? exportedRules;
  String? exportedPath;
  var frameIndex = 0;

  test('AI guidance defaults to the bundled 640-pixel pose model', () async {
    const modelPath = 'assets/models/yolo26n-pose-640.tflite';
    final screen = ExerciseCounterScreen(
      exercise: Exercise(code: 'pec_fly_handle', name: '后台动作'),
      startCoach: noCoach,
    );
    expect(screen.modelPath, modelPath);
    final asset = await rootBundle.load(modelPath);
    expect(asset.buffer.asUint8List(asset.offsetInBytes + 4, 4), [
      84,
      70,
      76,
      51,
    ]);
    final assets = (await AssetManifest.loadFromAssetBundle(
      rootBundle,
    )).listAssets();
    expect(assets, contains('assets/models/yolo26n-pose-320.tflite'));
    expect(assets, contains('assets/models/wrist/seed123-75.tflite'));
    expect(
      assets.where(
        (path) =>
            path.startsWith('assets/models/asr/') ||
            path.startsWith('assets/models/kws/') ||
            path.endsWith('.tflite.bak'),
      ),
      isEmpty,
    );
  });

  setUp(() async {
    rootBundle.clear();
    frameIndex = 0;
    exportedRules = null;
    exportedPath = null;
    // 单独打开识别页时教练会读记忆：用内存存储，不碰真实的 SharedPreferences。
    MemoryProvider.useStoreForTesting(LocalMemoryStore(MemoryKeyValueStore()));
    directory = await Directory.systemTemp.createTemp('fitness-tuning-');
    await File('${directory.path}/yolo26n-pose-640.tflite').writeAsBytes([0]);
    messenger.setMockMethodCallHandler(storage, (_) async => directory.path);
    messenger.setMockMethodCallHandler(model, (_) async => {'task': 'pose'});
    messenger.setMockMethodCallHandler(share, (call) async {
      exportedPath =
          ((call.arguments as Map)['paths'] as List).single as String;
      exportedRules =
          jsonDecode(await File(exportedPath!).readAsString()) as Map;
      return 'test';
    });
  });
  tearDown(() async {
    MemoryProvider.clearTestOverrides();
    rootBundle.clear();
    messenger.setMockMethodCallHandler(storage, null);
    messenger.setMockMethodCallHandler(model, null);
    messenger.setMockMethodCallHandler(share, null);
    await directory.delete(recursive: true);
  });

  Future<void> waitFor(WidgetTester tester, bool Function() ready) async {
    for (var i = 0; i < 150 && !ready(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(
      ready(),
      isTrue,
      reason: tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data)
          .join('\n'),
    );
  }

  Future<void> open(
    WidgetTester tester, {
    String code = 'pec_fly_handle',
    bool asRoute = false,
    EmbeddedSet? embedded,
    Future<FitnessWorker> Function(Map<String, dynamic>) startWorker =
        FitnessWorker.start,
  }) async {
    final screen = ExerciseCounterScreen(
      exercise: Exercise(code: code, name: '后台动作'),
      startWorker: startWorker,
      startCoach: noCoach,
      embedded: embedded,
    );
    if (asRoute) {
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          home: const Scaffold(body: Text('动作详情')),
        ),
      );
      unawaited(
        navigator.currentState!.push<void>(
          MaterialPageRoute<void>(builder: (_) => screen),
        ),
      );
      await tester.pumpAndSettle();
    } else {
      await tester.pumpWidget(MaterialApp(home: screen));
    }
    await waitFor(
      tester,
      embedded != null
          ? () => find.byType(YOLOView).evaluate().isNotEmpty
          : () =>
                tester
                    .widget<IconButton>(
                      find.widgetWithIcon(IconButton, Icons.tune),
                    )
                    .onPressed !=
                null,
    );
  }

  void selectPerson(
    WidgetTester tester, {
    List<double>? points,
    List<Map<String, dynamic>>? detections,
    int frames = 3,
  }) {
    final camera = tester.widget<YOLOView>(find.byType(YOLOView));
    for (var j = 0; j < frames; j++) {
      frameIndex++;
      camera.onStreamingData!({
        'analysisInputFrameIndex': frameIndex,
        'captureTimestampNs': frameIndex * 33000000,
        'imageWidth': 640,
        'imageHeight': 480,
        'detections':
            detections ??
            [
              {
                'classIndex': 0,
                'confidence': .99,
                'boundingBox': {
                  'left': 0.0,
                  'top': 0.0,
                  'right': 640.0,
                  'bottom': 480.0,
                },
                'keypoints':
                    points ??
                    [
                      for (var i = 0; i < 17; i++) ...[320.0, 240.0, .99],
                    ],
              },
            ],
      });
    }
  }

  Future<void> sendSeatedRep(
    WidgetTester tester,
    FitnessAction action, {
    void Function(int frame)? afterPose,
  }) async {
    for (var i = 0; i <= 180; i++) {
      final local = i / 30 - 1.4;
      final q = local < 0
          ? 0.0
          : local < 1
          ? local
          : local < 1.4
          ? 1.0
          : local < 2.7
          ? 1 - (local - 1.4) / 1.3
          : 0.0;
      final p = <double>[
        for (var k = 0; k < 17; k++) ...[320.0, 100.0, .99],
      ];
      void point(int k, double x, double y) {
        p[k * 3] = x;
        p[k * 3 + 1] = y;
      }

      for (final (side, s, e, w, x) in [
        ('left', 5, 7, 9, 400.0),
        ('right', 6, 8, 10, 240.0),
      ]) {
        final ref = action.profile['motion_reference'][side];
        final axis = action.action['motion_feature'][side]['axis'];
        final signal =
            (ref['return'] as num).toDouble() +
            q * ((ref['effort'] as num) - (ref['return'] as num));
        final wx = x + signal * 160 * (axis[0] as num),
            wy = 180 - signal * 160 * (axis[1] as num);
        point(s, x, 180);
        point(w, wx, wy);
        point(e, (x + wx) / 2, (180 + wy) / 2 + 60 - 37 * q);
      }
      point(11, 360, 400);
      point(12, 280, 400);
      selectPerson(tester, points: p, frames: 1);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 12)),
      );
      await tester.pump(const Duration(milliseconds: 40));
      afterPose?.call(i);
    }
  }

  Finder field(String label) => find.widgetWithText(TextFormField, label);
  Future<void> tune(WidgetTester tester) async {
    await tester.tap(find.byTooltip('现场调参（仅内存）'));
    await tester.pumpAndSettle();
  }

  Future<void> writeOverride(WidgetTester tester, num threshold) async {
    await tester.runAsync(() async {
      final rules =
          jsonDecode(
                await File(
                  'assets/fitness/rules/pec_fly_handle.rules.json',
                ).readAsString(),
              )
              as Map;
      rules['rules']['open_range']['threshold'] = threshold;
      final folder = Directory('${directory.path}/fitness_overrides');
      await folder.create(recursive: true);
      await File(
        '${folder.path}/pec_fly_handle.rules.json',
      ).writeAsString(jsonEncode(rules));
    });
  }

  Future<void> start(WidgetTester tester) async {
    selectPerson(tester);
    await tester.pump();
    await tester.tap(find.text('开始新一组'));
    await waitFor(tester, () => find.text('结束本组').evaluate().isNotEmpty);
  }

  Future<void> stop(WidgetTester tester) async {
    final end = find.widgetWithText(FilledButton, '结束本组').hitTestable();
    expect(end, findsOneWidget);
    expect(
      tester.getRect(end).top,
      greaterThanOrEqualTo(tester.getRect(find.byType(YOLOView)).bottom),
    );
    await tester.tap(end);
    await waitFor(tester, () => find.text('开始新一组').evaluate().isNotEmpty);
  }

  testWidgets(
    'pending incline start leaves a visible tappable control and cannot revive after cancellation',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final delayed = Completer<FitnessWorker>();
      Map<String, dynamic>? firstConfig;
      var blocked = false;
      await open(
        tester,
        code: 'incline_chest_press',
        startWorker: (config) {
          if (blocked) return FitnessWorker.start(config);
          blocked = true;
          firstConfig = config;
          return delayed.future;
        },
      );
      try {
        selectPerson(tester);
        await tester.pump();
        await tester.tap(find.text('开始新一组'));
        await waitFor(tester, () => blocked);
        final cancel = find.widgetWithText(FilledButton, '取消准备').hitTestable();
        expect(cancel, findsOneWidget);
        expect(tester.widget<FilledButton>(cancel).onPressed, isNotNull);
        expect(
          tester.getRect(cancel).top,
          greaterThanOrEqualTo(tester.getRect(find.byType(YOLOView)).bottom),
        );
        await tester.tap(cancel);
        await tester.pump();
        expect(find.text('开始新一组'), findsOneWidget);
        await start(tester);
        await tester.runAsync(() async {
          delayed.complete(await FitnessWorker.start(firstConfig!));
        });
        tester.view.physicalSize = const Size(740, 360);
        await tester.pump();
        await stop(tester);
        final logs = await tester.runAsync(() async {
          final files = await directory
              .list()
              .where((e) => e.path.endsWith('.jsonl'))
              .toList();
          return (files.single as File).readAsLines();
        });
        expect(jsonDecode(logs!.last)['reason'], 'user_stop');
      } finally {
        await tester.pumpWidget(const SizedBox());
        if (!delayed.isCompleted && firstConfig != null) {
          await tester.runAsync(() async {
            delayed.complete(await FitnessWorker.start(firstConfig!));
          });
          await tester.pump();
        }
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'idle reset disables start until a trainer is selected again',
    (tester) async {
      await open(tester, code: 'incline_chest_press');
      final start = find.widgetWithText(FilledButton, '开始新一组');
      selectPerson(tester);
      await tester.pump();
      expect(tester.widget<FilledButton>(start).onPressed, isNotNull);
      await tester.tap(find.text('重置'));
      await tester.pump();
      expect(tester.widget<FilledButton>(start).onPressed, isNull);
      selectPerson(tester);
      await tester.pump();
      expect(tester.widget<FilledButton>(start).onPressed, isNotNull);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'leaving training completes even when the worker crashes during finish',
    (tester) async {
      try {
        await open(
          tester,
          code: 'incline_chest_press',
          asRoute: true,
          startWorker: (config) =>
              FitnessWorker.start(config, entryPoint: _crashWhenFinishing),
        );
        await start(tester);
        await tester.tap(find.byType(BackButton));
        await waitFor(
          tester,
          () => find.byType(ExerciseCounterScreen).evaluate().isEmpty,
        );
        expect(find.text('动作详情'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'AI guidance back cancels a set that is still preparing',
    (tester) async {
      await open(tester, asRoute: true);
      final pendingDirectory = Completer<String>();
      messenger.setMockMethodCallHandler(
        storage,
        (_) => pendingDirectory.future,
      );
      try {
        selectPerson(tester);
        await tester.pump();
        await tester.tap(find.text('开始新一组'));
        await tester.pump();
        expect(find.text('正在准备…'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('动作详情'), findsOneWidget);
        expect(find.byType(ExerciseCounterScreen), findsNothing);
      } finally {
        pendingDirectory.complete(directory.path);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  for (final code in [
    'seated_chest_press',
    'incline_chest_press',
    'flat_chest_press',
    'seated_shoulder_press',
    'pec_fly_handle',
  ]) {
    testWidgets(
      '$code: live wrist states are separate from silent repetition corrections',
      (tester) async {
        final calls = <MethodCall>[];
        final tts = <MethodCall>[];
        const ttsChannel = MethodChannel('flutter_tts');
        final viewChannels = <MethodChannel>[];
        Map<dynamic, dynamic>? cameraParams;
        messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
          call,
        ) async {
          if (call.method != 'create') return null;
          final args = call.arguments as Map;
          final params =
              const StandardMessageCodec().decodeMessage(
                    ByteData.sublistView(args['params'] as Uint8List),
                  )
                  as Map;
          cameraParams = params;
          final id = params['viewId'];
          for (final name in ['controlChannel', 'detectionResults']) {
            final channel = MethodChannel('com.ultralytics.yolo/${name}_$id');
            viewChannels.add(channel);
            messenger.setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'setWristInference') calls.add(call);
              return null;
            });
          }
          return 0;
        });
        messenger.setMockMethodCallHandler(ttsChannel, (call) async {
          tts.add(call);
          return 1;
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(
            SystemChannels.platform_views,
            null,
          );
          for (final channel in viewChannels) {
            messenger.setMockMethodCallHandler(channel, null);
          }
          messenger.setMockMethodCallHandler(ttsChannel, null);
        });
        try {
          await open(tester, code: code, asRoute: true);
          final camera = tester.widget<YOLOView>(find.byType(YOLOView));
          await waitFor(tester, () => camera.controller!.isInitialized);

          expect(cameraParams, containsPair('previewWidth', 1440));
          expect(cameraParams, containsPair('previewHeight', 1080));
          final streaming = cameraParams!['streamingConfig'];
          expect(streaming, containsPair('analysisWidth', 480));
          expect(streaming, containsPair('analysisHeight', 360));

          expect(calls, isEmpty);
          selectPerson(tester, frames: 1);
          await tester.pump();
          const pilot = bool.fromEnvironment(
            'WRIST_FEEDBACK_PILOT',
            defaultValue: true,
          );
          if (!pilot || code == 'pec_fly_handle') {
            expect(calls, isEmpty);
            return;
          }
          expect(
            calls,
            hasLength(1),
            reason: 'YOLO preview starts wrist inference before a set',
          );
          expect(find.byTooltip('开启腕部试点'), findsNothing);
          expect(find.text('开始新一组'), findsOneWidget);
          final args = calls.single.arguments as Map;
          expect(args['enabled'], isTrue);
          expect(args['modelPath'], 'assets/models/wrist/seed123-75.tflite');
          final token = args['sessionToken'];

          camera.controller!.onNativeEvent({
            'type': 'wristInferenceStatus',
            'sessionToken': token,
            'status': 'ready',
          });
          await tester.pump();
          expect(find.text('腕部：正在评估'), findsOneWidget);
          await tester.pump(const Duration(milliseconds: 501));
          expect(find.text('左：不可评估　右：不可评估'), findsOneWidget);
          expect(tts, isEmpty);

          void sendWrist(int index, {List<double>? right, int detection = 0}) {
            camera.controller!.onNativeEvent({
              'type': 'wristInference',
              'sessionToken': token,
              'captureTimestampNs': index * 33000000,
              'analysisInputFrameIndex': index,
              'detectionIndex': detection,
              'modelId': 'p1p2_bn_frozen_seed123_75_fp32',
              'left': [0.05, 0.90, 0.05],
              'right': ?right,
            });
          }

          selectPerson(tester);

          // Seven pose frames between wrist observations: ~0.23 s without
          // violating TrainerLock's 0.25 s frame-gap limit.
          for (var i = 0; i < 3; i++) {
            selectPerson(tester, frames: 7);
            sendWrist(frameIndex, right: [0.90, 0.05, 0.05]);
            await tester.pump();
            if (i < 2) {
              expect(find.text('左：看不清　右：正常'), findsOneWidget);
              expect(tts, isEmpty);
            }
          }
          await tester.pump();
          final wristStatus = find.text('左：塌腕　右：正常');
          expect(wristStatus, findsOneWidget);
          expect(find.textContaining('已采样'), findsNothing);
          expect(
            find.ancestor(
              of: wristStatus,
              matching: find.byType(SingleChildScrollView),
            ),
            findsOneWidget,
            reason: 'Wrist status must be inside the YOLO information panel',
          );
          final correction = find.textContaining('腕保持中立');
          expect(correction, findsNothing);
          expect(tts, isEmpty);
          await start(tester);
          expect(calls, hasLength(1));
          expect(find.byTooltip('开启腕部试点'), findsNothing);
          expect(find.byTooltip('关闭腕部试点'), findsNothing);
          if (code == 'seated_chest_press') {
            final people = [
              for (final (left, right, bottom) in [
                (0.0, 640.0, 400.0),
                (110.0, 530.0, 480.0),
              ])
                <String, dynamic>{
                  'classIndex': 0,
                  'confidence': .99,
                  'boundingBox': {
                    'left': left,
                    'top': 0.0,
                    'right': right,
                    'bottom': bottom,
                  },
                  'keypoints': [
                    for (var i = 0; i < 17; i++) ...[320.0, 240.0, .99],
                  ],
                },
            ];
            // Update the lock before a larger bystander enters at detection 0.
            selectPerson(tester, frames: 1, detections: [people[1]]);
            for (var i = 0; i < 3; i++) {
              selectPerson(tester, detections: people, frames: 7);
              sendWrist(frameIndex, right: [0.05, 0.90, 0.05]);
              sendWrist(frameIndex, detection: 1, right: [0.90, 0.05, 0.05]);
              await tester.pump();
            }
            expect(find.text('左：塌腕　右：正常'), findsOneWidget);
            expect(correction, findsNothing);
            final action = await tester.runAsync(
              () => FitnessAction.load(code, assetOnly: true),
            );
            await sendSeatedRep(
              tester,
              action!,
              afterPose: (i) {
                if (i >= 42 && i <= 91 && i % 7 == 0) {
                  sendWrist(frameIndex);
                }
                if (i == 90) {
                  expect(find.text('0 次'), findsOneWidget);
                  expect(correction, findsNothing);
                  expect(tts, isEmpty);
                }
              },
            );
            expect(find.text('1 次'), findsOneWidget);
            expect(find.textContaining('左腕保持中立'), findsOneWidget);
            expect(tts, isEmpty);
            expect(find.byIcon(Icons.volume_up), findsNothing);
            expect(find.byIcon(Icons.volume_off), findsNothing);
            await tester.tap(find.text('查看全部'));
            await tester.pumpAndSettle();
            expect(find.text('本次动作纠错'), findsOneWidget);
            expect(find.textContaining('• 左腕保持中立'), findsOneWidget);
            // The unavailable wrist pipeline cannot deliver another sample. On
            // the next count, even an already-open dialog must update immediately.
            camera.controller!.onNativeEvent({
              'type': 'wristInferenceStatus',
              'sessionToken': token,
              'status': 'unavailable',
            });
            await tester.pump();
            var sawSecondRep = false;
            await sendSeatedRep(
              tester,
              action,
              afterPose: (_) {
                if (!sawSecondRep && find.text('2 次').evaluate().isNotEmpty) {
                  sawSecondRep = true;
                  expect(find.textContaining('• 左腕保持中立'), findsNothing);
                  expect(find.textContaining('腕部我看不清'), findsOneWidget);
                }
              },
            );
            expect(sawSecondRep, isTrue);
            expect(tts, isEmpty);
            await tester.tap(find.text('关闭'));
            await tester.pumpAndSettle();
          }
          await stop(tester);
          expect(calls, hasLength(2));
          expect((calls.last.arguments as Map)['enabled'], isFalse);
          sendWrist(frameIndex + 7);
          await tester.pump();
          expect(tts, isEmpty);
          selectPerson(tester, frames: 1);
          await tester.pump();
          final restarted = calls.last.arguments as Map;
          expect(restarted['enabled'], isTrue);
          expect(restarted['sessionToken'], isNot(token));

          await start(tester);
          expect(correction, findsNothing);
          await tester.tap(find.byType(BackButton));
          await waitFor(
            tester,
            () => find.byType(ExerciseCounterScreen).evaluate().isEmpty,
          );
          expect(find.text('动作详情'), findsOneWidget);
          expect((calls.last.arguments as Map)['enabled'], isFalse);
        } finally {
          await tester.pumpWidget(const SizedBox());
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  const observed = '（无量纲，未标定/仅观察）';
  for (final (code, labels) in [
    (
      'dumbbell_lateral_raise',
      ['上举不足·肘高下限$observed', '过度上举·肘高上限$observed', '往前举·双腕间距下限$observed'],
    ),
    (
      'seated_shoulder_press',
      ['上举不足·腕高下限$observed', '下放过低·肘高下限$observed', '肘部后送·上臂长度下限$observed'],
    ),
    (
      'rear_delt_fly',
      ['打开过大·双腕间距上限$observed', '耸肩比例触发$observed', '不同步时间差上限（秒）'],
    ),
  ]) {
    testWidgets(
      '$code: tuning panel lists its metric rules and applies edits',
      (tester) async {
        await open(tester, code: code);
        await start(tester);
        await tune(tester);
        for (final label in labels) {
          expect(field(label), findsOneWidget, reason: label);
        }
        await tester.enterText(field(labels.first), '0.2');
        await tester.tap(find.text('应用并重启评价'));
        await tester.pumpAndSettle();
        expect(find.textContaining('参数校验失败'), findsNothing);
        expect(find.text('现场调参'), findsNothing);
        await waitFor(tester, () => find.text('结束本组').evaluate().isNotEmpty);
        await stop(tester);
        await tester.pumpWidget(const SizedBox());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );
  }

  testWidgets(
    'metric tuning hides disabled rules and keeps observation switches on apply export cancel',
    (tester) async {
      const push = '手臂直线度下限（无量纲，未标定/仅观察）';
      const elbow = '肘部抬升上限（无量纲，未标定/仅观察）';
      const trigger = '耸肩比例触发（无量纲，未标定/仅观察）';
      const recovery = '耸肩比例恢复（无量纲，未标定/仅观察）';
      const duration = '耸肩比例持续（秒，未标定/仅观察）';
      await open(tester, code: 'seated_chest_press');
      await start(tester);
      await tune(tester);
      expect(field('推出肘角下限（°）'), findsNothing);
      expect(field('左肩耸肩触发（px）'), findsNothing);
      expect(
        tester.widget<TextFormField>(field(push)).controller!.text,
        '0.92',
      );
      for (final (label, value) in [
        (push, '0.96'),
        (elbow, '0.55'),
        (trigger, '0.14'),
        (recovery, '0.3'),
        (duration, '0.4'),
      ]) {
        await tester.enterText(field(label), value);
      }
      await tester.tap(find.text('应用并重启评价'));
      await tester.pumpAndSettle();
      expect(find.textContaining('参数校验失败'), findsOneWidget);
      await tester.enterText(field(recovery), '0.07');
      await tester.tap(find.text('导出规则 JSON'));
      await waitFor(tester, () => exportedRules != null);
      expect(exportedRules!['rules']['push_short']['threshold'], .96);
      for (final key in ['push_short', 'elbow_rise', 'shrug_ratio']) {
        expect(exportedRules!['rules'][key]['feedback_enabled'], false);
      }
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tune(tester);
      expect(
        tester.widget<TextFormField>(field(push)).controller!.text,
        '0.92',
      );
      for (final (label, value) in [
        (push, '0.96'),
        (elbow, '0.55'),
        (trigger, '0.14'),
        (recovery, '0.07'),
        (duration, '0.4'),
      ]) {
        await tester.enterText(field(label), value);
      }
      await tester.tap(find.text('应用并重启评价'));
      await tester.pumpAndSettle();
      await waitFor(
        tester,
        () =>
            find.byType(AlertDialog).evaluate().isEmpty &&
            find.text('结束本组').evaluate().isNotEmpty,
      );
      await stop(tester);
      await tester.runAsync(() async {
        final logs = directory
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.jsonl'))
            .map(
              (f) =>
                  f.readAsLinesSync().map((s) => jsonDecode(s) as Map).toList(),
            )
            .toList();
        expect(logs, hasLength(2));
        final edited = logs.singleWhere(
          (l) =>
              l.first['config']['rules']['rules']['push_short']['threshold'] ==
              .96,
        );
        final rules = edited.first['config']['rules']['rules'];
        expect(rules['elbow_rise']['threshold'], .55);
        expect(rules['shrug_ratio']['threshold'], .14);
        expect(rules['shrug_ratio']['recovery'], .07);
        expect(rules['shrug_ratio']['min_duration_sec'], .4);
        expect(rules['shrug_ratio']['feedback_enabled'], false);
        expect(
          Directory('${directory.path}/fitness_overrides').existsSync(),
          false,
        );
        expect(logs.any((l) => l.last['reason'] == 'rules_changed'), true);
      });
      await tester.pumpWidget(const SizedBox());
      await open(tester, code: 'incline_chest_press');
      await tune(tester);
      expect(field(elbow), findsNothing);
      expect(
        tester.widget<TextFormField>(field('回程过快阈值（秒，仅观察）')).controller!.text,
        '0.6',
      );
      expect(field('打开允许短缺时间（秒）'), findsNothing);
      expect(
        tester
            .widget<TextFormField>(field('腕部抬升下限（无量纲，未标定/仅观察）'))
            .controller!
            .text,
        '0.31',
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'incline drops retired elbow rise but keeps other signed override settings',
    (tester) async {
      const wrist = '腕部抬升下限（无量纲，未标定/仅观察）';
      const elbow = '肘部抬升上限（无量纲，未标定/仅观察）';
      const recovery = '耸肩比例恢复（无量纲，未标定/仅观察）';
      const duration = '耸肩比例持续（秒，未标定/仅观察）';
      final action = await tester.runAsync(
        () => FitnessAction.load('incline_chest_press', assetOnly: true),
      );
      final rules = jsonDecode(jsonEncode(action!.rules)) as Map;
      rules['rules']['push_short']['threshold'] = -.15;
      final seated = await tester.runAsync(
        () => FitnessAction.load('seated_chest_press', assetOnly: true),
      );
      rules['rules']['elbow_rise'] = {
        ...seated!.rules['rules']['elbow_rise'] as Map,
        'threshold': -.1,
      };
      rules['rules']['shrug_ratio']['recovery'] = -.02;
      final overrideText = jsonEncode(rules);
      final override = File(
        '${directory.path}/fitness_overrides/incline_chest_press.rules.json',
      );
      await tester.runAsync(() async {
        await override.parent.create();
        await override.writeAsString(overrideText);
        final loaded = await FitnessAction.load('incline_chest_press');
        expect(loaded.rules['rules'], isNot(contains('elbow_rise')));
        expect(loaded.rules['rules']['push_short']['threshold'], -.15);
      });
      await open(tester, code: 'incline_chest_press');
      await start(tester);
      await tune(tester);
      expect(
        tester.widget<TextFormField>(field(wrist)).controller!.text,
        '-0.15',
      );
      expect(field(elbow), findsNothing);
      await tester.enterText(field(wrist), '-0.2');
      await tester.enterText(field(recovery), '-0.08');
      await tester.tap(find.text('导出规则 JSON'));
      await tester.pumpAndSettle();
      expect(find.text('请输入有限的非负数'), findsNothing);
      await waitFor(tester, () => exportedRules != null);
      expect(exportedRules!['rules'], isNot(contains('elbow_rise')));
      expect(exportedRules!['rules']['push_short']['threshold'], -.2);
      expect(exportedRules!['rules']['shrug_ratio']['recovery'], -.08);
      for (final label in [wrist, recovery]) {
        expect(
          tester
              .widget<TextField>(
                find.descendant(
                  of: field(label),
                  matching: find.byType(TextField),
                ),
              )
              .keyboardType
              .signed,
          true,
        );
      }
      expect(
        tester
            .widget<TextField>(
              find.descendant(
                of: field(duration),
                matching: find.byType(TextField),
              ),
            )
            .keyboardType
            .signed,
        false,
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tune(tester);
      expect(
        tester.widget<TextFormField>(field(wrist)).controller!.text,
        '-0.15',
      );
      expect(
        tester.widget<TextFormField>(field(recovery)).controller!.text,
        '-0.02',
      );
      await tester.enterText(field(wrist), '-0.2');
      await tester.enterText(field(recovery), '-0.08');
      await tester.enterText(field(duration), '0');
      await tester.tap(find.text('应用并重启评价'));
      await tester.pumpAndSettle();
      expect(find.textContaining('参数校验失败'), findsOneWidget);
      await tester.enterText(field(duration), '0.4');
      await tester.tap(find.text('应用并重启评价'));
      await waitFor(
        tester,
        () =>
            find.byType(AlertDialog).evaluate().isEmpty &&
            find.text('结束本组').evaluate().isNotEmpty,
      );
      await stop(tester);
      await tester.runAsync(() async {
        final logs = directory
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.jsonl'))
            .map((f) => jsonDecode(f.readAsLinesSync().first) as Map)
            .toList();
        expect(logs, hasLength(2));
        final edited = logs.singleWhere(
          (l) =>
              l['config']['rules']['rules']['push_short']['threshold'] == -.2,
        );
        final actual = edited['config']['rules']['rules'];
        expect(actual, isNot(contains('elbow_rise')));
        expect(actual['shrug_ratio']['recovery'], -.08);
        expect(actual['shrug_ratio']['min_duration_sec'], .4);
        for (final id in ['push_short', 'shrug_ratio']) {
          expect(actual[id]['feedback_enabled'], false);
        }
        expect(await override.readAsString(), overrideText);
      });
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'valid legacy override exposes its enabled legacy tuning fields',
    (tester) async {
      final action = await FitnessAction.load(
        'seated_chest_press',
        assetOnly: true,
      );
      final rules = jsonDecode(jsonEncode(action.rules)) as Map;
      for (final id in ['push_short', 'elbow_rise', 'shrug_ratio']) {
        (rules['rules'] as Map).remove(id);
      }
      rules['rules']['push_extension'] = {'enabled': false};
      rules['rules']['shoulder_shrug']['enabled'] = true;
      rules['rules']['bilateral_sync']['threshold_sec'] = .25;
      await tester.runAsync(() async {
        final folder = Directory('${directory.path}/fitness_overrides');
        await folder.create();
        await File(
          '${folder.path}/seated_chest_press.rules.json',
        ).writeAsString(jsonEncode(rules));
      });
      await open(tester, code: 'seated_chest_press');
      await tune(tester);
      expect(field('推出肘角下限（°）'), findsNothing);
      expect(field('左肩耸肩触发（px）'), findsOneWidget);
      expect(
        tester.widget<TextFormField>(field('不同步时间差上限（秒）')).controller!.text,
        '0.25',
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'completed observation failure appears at the top but not in live errors',
    (tester) async {
      final action = await tester.runAsync(
        () => FitnessAction.load('seated_chest_press', assetOnly: true),
      );
      await open(tester, code: 'seated_chest_press');
      await start(tester);
      await sendSeatedRep(
        tester,
        action!,
        afterPose: (i) {
          if (i == 90) expect(find.text('查看全部'), findsNothing);
        },
      );
      expect(find.text('1 次'), findsOneWidget);
      expect(find.textContaining('再推到位'), findsOneWidget);
      expect(find.text('查看全部'), findsOneWidget);
      await stop(tester);
      await tester.runAsync(() async {
        final log = directory.listSync().whereType<File>().singleWhere(
          (f) => f.path.endsWith('.jsonl'),
        );
        final rows = log.readAsLinesSync().map((l) => jsonDecode(l) as Map);
        final results = rows
            .where((r) => r['type'] == 'frame' && r['result'] != null)
            .map((r) => r['result'] as Map)
            .toList();
        expect(
          results.any(
            (r) => r['active_rules']['push_short']?['result'] == 'FAIL',
          ),
          true,
        );
        expect(
          results
              .expand((r) => r['errors'] as List)
              .any((e) => e['code'] == 'push_short'),
          false,
        );
        expect(results.last['completed_reps'], 1);
      });
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'unknown and empty action codes cannot start or fall back to pec fly',
    (tester) async {
      for (final code in ['unknown_action', 'pec_fly_handle_typo', '']) {
        await tester.pumpWidget(
          MaterialApp(
            home: ExerciseCounterScreen(
              exercise: Exercise(code: code, name: '后台新增动作'),
              startCoach: noCoach,
            ),
          ),
        );
        await waitFor(
          tester,
          () => find.textContaining('暂不支持此动作的评价').evaluate().isNotEmpty,
        );
        expect(find.byType(YOLOView), findsNothing);
        expect(
          tester
              .widget<FilledButton>(find.widgetWithText(FilledButton, '开始新一组'))
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.tune))
              .onPressed,
          isNull,
        );
        expect(find.text('后台新增动作'), findsOneWidget);
        expect(
          directory.listSync().whereType<File>().where(
            (f) => f.path.endsWith('.jsonl'),
          ),
          isEmpty,
        );
        await tester.pumpWidget(const SizedBox());
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'all registered codes and the pec fly alias can load evaluation',
    (tester) async {
      for (final code in [
        '001',
        'pec_fly_handle',
        'pec_fly',
        'seated_chest_press',
        'flat_chest_press',
        'incline_chest_press',
      ]) {
        await open(tester, code: code);
        selectPerson(tester);
        await tester.pump();
        expect(
          tester
              .widget<FilledButton>(find.widgetWithText(FilledButton, '开始新一组'))
              .onPressed,
          isNotNull,
        );
        await tester.pumpWidget(const SizedBox());
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'multiple people can start and keep the selected trainee when another box grows',
    (tester) async {
      await open(tester);
      final trainee = <String, dynamic>{
        'classIndex': 0,
        'confidence': .99,
        'boundingBox': {
          'left': 380.0,
          'top': 0.0,
          'right': 640.0,
          'bottom': 480.0,
        },
        'keypoints': [
          for (var i = 0; i < 17; i++) ...[500.0, 240.0, .99],
        ],
      };
      final bystander = <String, dynamic>{
        'classIndex': 0,
        'confidence': .99,
        'boundingBox': {
          'left': 0.0,
          'top': 0.0,
          'right': 300.0,
          'bottom': 300.0,
        },
        'keypoints': [
          for (var i = 0; i < 17; i++) ...[150.0, 240.0, .99],
        ],
      };
      selectPerson(tester, detections: [bystander, trainee]);
      await tester.pump();
      expect(find.textContaining('已自动选定最靠近的训练者'), findsOneWidget);
      await tester.tap(find.text('开始新一组'));
      final largerBystander = <String, dynamic>{
        ...bystander,
        'boundingBox': {
          'left': 0.0,
          'top': 0.0,
          'right': 300.0,
          'bottom': 480.0,
        },
      };
      selectPerson(tester, detections: [largerBystander, trainee], frames: 1);
      await waitFor(tester, () => find.text('结束本组').evaluate().isNotEmpty);
      selectPerson(tester, detections: [largerBystander, trainee], frames: 1);
      await stop(tester);
      await tester.runAsync(() async {
        final log = directory.listSync().whereType<File>().singleWhere(
          (f) => f.path.endsWith('.jsonl'),
        );
        final rows = log.readAsLinesSync().map((l) => jsonDecode(l) as Map);
        final people =
            rows.firstWhere((r) => r['type'] == 'frame')['input']['people']
                as List;
        expect(people, hasLength(1));
        expect(people.single['box']['x1'], 380);
      });
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'occlusion and unconfirmed return do not feed frames to the SDK',
    (tester) async {
      final counts = <int>[];
      final away = <bool>[];
      final controller = EmbeddedSetController();
      var started = false;
      int? stoppedAt;
      await open(
        tester,
        embedded: EmbeddedSet(
          runtime: () => null,
          onCount: counts.add,
          onSetStopped: (_, count) => stoppedAt = count,
          onStatus: (_, _) {},
          onStarted: () => started = true,
          onAway: away.add,
          controller: controller,
          startFromRep: 4,
        ),
      );
      Map<String, dynamic> detection(
        double left,
        double right,
        double bottom,
        double shoulderWidth,
      ) {
        const center = 240.0;
        return {
          'classIndex': 0,
          'confidence': .99,
          'boundingBox': {
            'left': left,
            'top': 40.0,
            'right': right,
            'bottom': bottom,
          },
          'keypoints': [
            for (var i = 0; i < 17; i++)
              ...switch (i) {
                5 => [center - shoulderWidth / 2, 155.0, .99],
                6 => [center + shoulderWidth / 2, 155.0, .99],
                11 => [center - shoulderWidth * .4, 265.0, .99],
                12 => [center + shoulderWidth * .4, 265.0, .99],
                _ => [center, 180.0, .99],
              },
          ],
        };
      }

      final trainee = detection(130, 350, 400, 60);
      final passer = detection(105, 375, 444, 112);
      selectPerson(tester, detections: [trainee]);
      await waitFor(tester, () => started);

      Future<void> send(Map<String, dynamic> person, int frames) async {
        for (var i = 0; i < frames; i++) {
          selectPerson(tester, detections: [person], frames: 1);
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 12)),
          );
          await tester.pump();
        }
      }

      await send(trainee, 4);
      final lastBeforeOcclusion = frameIndex;
      await send(passer, 13);
      expect(away, [true]);
      expect(stoppedAt, isNull, reason: 'same set');
      final firstReturnFrame = frameIndex + 1;
      await send(trainee, 16);
      expect(away, [true, false]);
      expect(counts, isNotEmpty);
      expect(counts, everyElement(4));
      controller.stop('user_stop');
      await waitFor(tester, () => stoppedAt != null);
      expect(stoppedAt, 4);

      final rows = await tester.runAsync(() async {
        final log = directory.listSync().whereType<File>().singleWhere(
          (f) => f.path.endsWith('.jsonl'),
        );
        return log.readAsLinesSync().map((l) => jsonDecode(l) as Map).toList();
      });
      final inputs = [
        for (final row in rows!)
          if (row['type'] == 'frame') row['input'] as Map,
      ];
      expect(
        inputs.where((input) => input['frame_index'] <= lastBeforeOcclusion),
        isNotEmpty,
      );
      final afterOcclusion = inputs
          .where((input) => input['frame_index'] > lastBeforeOcclusion)
          .toList();
      expect(
        afterOcclusion,
        isNotEmpty,
        reason: 'original trainee is reacquired',
      );
      expect(
        afterOcclusion.first['frame_index'],
        greaterThanOrEqualTo(firstReturnFrame + 10),
      );
      for (final input in inputs) {
        final people = input['people'] as List;
        expect(people, hasLength(1));
        expect(people.single['box']['x1'], 130);
      }
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'stable selection follows the same approaching person before starting',
    (tester) async {
      await open(tester);
      for (final width in [160.0, 180.0, 210.0, 250.0, 290.0, 320.0]) {
        selectPerson(
          tester,
          detections: [
            {
              'classIndex': 0,
              'confidence': .99,
              'boundingBox': {
                'left': 320 - width / 2,
                'top': 100.0,
                'right': 320 + width / 2,
                'bottom': 460.0,
              },
              'keypoints': [
                for (var i = 0; i < 17; i++) ...[320.0, 240.0, .99],
              ],
            },
          ],
        );
      }
      await tester.pump();
      await tester.tap(find.text('开始新一组'));
      await waitFor(tester, () => find.text('结束本组').evaluate().isNotEmpty);
      expect(find.textContaining('未能确认已选定的训练者'), findsNothing);
      await stop(tester);
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'blocked setup remains visible as status, not a repetition correction',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      for (final size in [const Size(360, 640), const Size(740, 360)]) {
        tester.view.physicalSize = size;
        await open(tester);
        await start(tester);
        final points = <double>[
          for (var i = 0; i < 17; i++) ...[320.0, 130.0, .99],
        ];
        void point(int i, double x, double y) {
          points[i * 3] = x;
          points[i * 3 + 1] = y;
        }

        point(5, 400, 160);
        point(6, 240, 210);
        point(7, 440, 220);
        point(8, 200, 220);
        point(9, 600, 240);
        point(10, 40, 240);
        point(11, 360, 380);
        point(12, 280, 380);
        for (var i = 0; i < 35; i++) {
          selectPerson(tester, points: points, frames: 1);
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(find.text('0 次'), findsOneWidget);
        expect(find.textContaining('先坐正'), findsOneWidget);
        expect(find.text('查看全部'), findsNothing);
        await stop(tester);
        expect(find.text('查看全部'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'cancel and invalid edits preserve config; export does not apply or persist',
    (tester) async {
      await open(tester);
      await tune(tester);
      final original = tester
          .widget<TextFormField>(field('打开角度下限（°）'))
          .controller!
          .text;
      await tester.enterText(field('打开角度下限（°）'), '160');
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tune(tester);
      expect(
        tester.widget<TextFormField>(field('打开角度下限（°）')).controller!.text,
        original,
      );
      await tester.enterText(field('打开角度下限（°）'), '181');
      await tester.tap(find.text('应用并重启评价'));
      await tester.pumpAndSettle();
      expect(find.textContaining('参数校验失败'), findsOneWidget);
      await tester.enterText(field('打开角度下限（°）'), '160');
      await tester.tap(find.text('导出规则 JSON'));
      await waitFor(tester, () => exportedRules != null);
      expect(exportedRules!['rules']['open_range']['threshold'], 160);
      expect(exportedRules!['exercise'], 'pec_fly_handle');
      expect(exportedPath, endsWith('pec_fly_handle.rules.json'));
      expect(
        Directory('${directory.path}/fitness_overrides').existsSync(),
        isFalse,
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tune(tester);
      expect(
        tester.widget<TextFormField>(field('打开角度下限（°）')).controller!.text,
        original,
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'new sets reload overrides; applying restarts worker and logs actual config',
    (tester) async {
      await open(tester);
      await writeOverride(tester, 157);
      await start(tester);
      selectPerson(tester);
      await waitFor(
        tester,
        () => find.textContaining('暂不能评价').evaluate().isNotEmpty,
      );
      await writeOverride(tester, 158);
      await stop(tester);
      await start(tester);
      await tune(tester);
      await tester.enterText(field('打开角度下限（°）'), '181');
      await tester.tap(find.text('应用并重启评价'));
      await tester.pumpAndSettle();
      expect(find.textContaining('参数校验失败'), findsOneWidget);
      await tester.enterText(field('打开角度下限（°）'), '160');
      await tester.tap(find.text('应用并重启评价'));
      await tester.pumpAndSettle();
      await waitFor(
        tester,
        () =>
            find.byType(AlertDialog).evaluate().isEmpty &&
            find.text('结束本组').evaluate().isNotEmpty,
      );
      await stop(tester);
      await start(tester);
      await stop(tester);
      await tester.runAsync(() async {
        final logs =
            directory
                .listSync()
                .whereType<File>()
                .where((f) => f.path.endsWith('.jsonl'))
                .toList()
              ..sort((a, b) => a.path.compareTo(b.path));
        expect(logs, hasLength(4));
        final rows = [
          for (final file in logs)
            file.readAsLinesSync().map((l) => jsonDecode(l) as Map).toList(),
        ];
        expect(
          [
            for (final log in rows)
              log.first['config']['rules']['rules']['open_range']['threshold'],
          ],
          [157, 158, 160, 160],
        );
        expect(rows.every((r) => r.last['type'] == 'finish'), isTrue);
        expect(
          rows.first.any((r) => r['type'] == 'frame' && r['result'] != null),
          isTrue,
        );
        expect(rows[1].last['reason'], 'rules_changed');
        expect(rows.last.first['use_gpu_requested'], isTrue);
        final saved =
            jsonDecode(
                  await File(
                    '${directory.path}/fitness_overrides/pec_fly_handle.rules.json',
                  ).readAsString(),
                )
                as Map;
        expect(saved['rules']['open_range']['threshold'], 158);
      });
      await tester.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'portrait and landscape use compact translucent top information with bottom controls',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      for (final size in [const Size(360, 640), const Size(740, 360)]) {
        tester.view.physicalSize = size;
        await open(tester);
        final camera = tester.widget<YOLOView>(find.byType(YOLOView));
        expect(camera.useGpu, isTrue);
        expect(find.text('GPU'), findsNothing);
        final cameraRect = tester.getRect(find.byType(YOLOView));
        final infoRect = tester.getRect(find.byType(SingleChildScrollView));
        final startRect = tester.getRect(find.text('开始新一组'));
        expect(cameraRect.overlaps(infoRect), isTrue);
        expect(infoRect.top, closeTo(cameraRect.top + 12, .01));
        expect(infoRect.height, lessThanOrEqualTo(180));
        expect(infoRect.height, lessThanOrEqualTo(cameraRect.height * .4));
        expect(infoRect.width, lessThanOrEqualTo(480));
        final panel =
            tester
                    .widget<DecoratedBox>(
                      find
                          .ancestor(
                            of: find.byType(SingleChildScrollView),
                            matching: find.byType(DecoratedBox),
                          )
                          .first,
                    )
                    .decoration
                as BoxDecoration;
        expect(panel.color!.a, closeTo(.45, .01));
        expect(startRect.top, greaterThanOrEqualTo(cameraRect.bottom));
        expect(
          tester.getRect(find.byTooltip('切换摄像头')).center.dx,
          greaterThan(size.width * .8),
        );
        await tester.tap(find.byTooltip('切换摄像头'));
        await tester.pump();
        expect(
          tester.widget<YOLOView>(find.byType(YOLOView)).lensFacing,
          LensFacing.back,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}

void _crashWhenFinishing(SendPort output) {
  final input = ReceivePort();
  output.send(input.sendPort);
  input.listen((raw) {
    final request = raw as Map;
    if (request['type'] == 'finish') throw StateError('finish failure');
    output.send({
      'id': request['id'],
      'data': {'ready': true},
    });
  });
}
