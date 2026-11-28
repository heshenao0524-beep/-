import 'package:flutter/services.dart';
import 'package:flutter_lina/coach/sdk_perception_adapter.dart';
import 'package:flutter_lina/fitness/fitness_action.dart';
import 'package:flutter_test/flutter_test.dart';

/// 用动作库里真实登记的每一个动作（assets/fitness/actions/index.json）检查：
/// 配置能加载，Lina 能认出它的相位名。认不出的动作，换到它时教练会整段不开口。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // 读文档目录的覆盖文件不是这里要测的，直接当作没有覆盖。
  setUpAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => '/nonexistent-for-test',
        );
  });

  const expectedPhases = {
    'pec_fly_handle': ['CLOSING', 'OPENING'],
    'seated_chest_press': ['PUSHING', 'RETURNING'],
    'flat_chest_press': ['PUSHING', 'RETURNING'],
    'incline_chest_press': ['PUSHING', 'RETURNING'],
    'dumbbell_lateral_raise': ['RAISING', 'LOWERING'],
    'seated_shoulder_press': ['PUSHING', 'RETURNING'],
    'rear_delt_fly': ['OPENING', 'CLOSING'],
  };

  test('the registered actions are exactly the ones this test knows', () async {
    final listed = [
      for (final a in await FitnessAction.list()) a['action_id'] as String,
    ];
    expect(listed.toSet(), expectedPhases.keys.toSet());
  });

  for (final entry in expectedPhases.entries) {
    test('${entry.key}: loads, and Lina recognises its phases', () async {
      expect(await FitnessAction.idForExerciseCode(entry.key), entry.key);
      final action = await FitnessAction.load(entry.key, assetOnly: true);
      final adapter = SdkPerceptionAdapter.fromAction(action.action);
      expect(adapter, isNotNull, reason: '${entry.key} has no usable phases');
      expect([adapter!.effortPhase, adapter.returnPhase], entry.value);
    });
  }

  test(
    'the old backend codes for the butterfly machine still resolve',
    () async {
      expect(await FitnessAction.idForExerciseCode('001'), 'pec_fly_handle');
      expect(
        await FitnessAction.idForExerciseCode('pec_fly'),
        'pec_fly_handle',
      );
    },
  );

  test(
    'an exercise that is not in the library is reported as unsupported',
    () async {
      expect(await FitnessAction.idForExerciseCode('bodyweight_squat'), isNull);
    },
  );
}
