import 'package:flutter_lina/api/business/exercise_api.dart';
import 'package:flutter_lina/coach/session_loader.dart';
import 'package:flutter_lina/models/exercise.dart';
import 'package:flutter_lina/models/exercise_point.dart';
import 'package:flutter_lina/models/plan_template.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeApi extends ExerciseApi {
  FakeApi({
    this.library = const {},
    this.failLibrary = const {},
    this.failPoints = false,
  }) : super(LiNaApiClient(baseUrl: 'http://localhost'));

  /// code -> 动作库实体
  final Map<String, Exercise> library;
  final Set<String> failLibrary;
  final bool failPoints;
  final lookups = <String>[];

  @override
  Future<Exercise?> getLibraryExercise({int? id, String? code}) async {
    lookups.add(code ?? '$id');
    if (failLibrary.contains(code)) throw StateError('network');
    return library[code];
  }

  @override
  Future<ExercisePoints> getExercisePoints(int exerciseId) async {
    if (failPoints) throw StateError('network');
    return ExercisePoints(
      exerciseId: exerciseId,
      keyPoints: const [
        ExercisePoint(
          id: 1,
          exerciseId: 1,
          pointType: ExercisePoint.typeKeyPoint,
          title: '起始姿势',
          content: '收紧核心。',
        ),
      ],
    );
  }
}

PlanTemplateItem item(
  String code, {
  String? name,
  String mode = 'ai_coaching',
  int? sets,
  int? reps,
  String? type,
  int? seconds,
}) => PlanTemplateItem(
  exerciseId: 1,
  exerciseCode: code,
  exerciseName: name ?? code,
  recordMode: mode,
  targetSets: sets,
  targetReps: reps,
  targetType: type,
  targetSeconds: seconds,
);

Exercise ex(String code, String name) =>
    Exercise(id: 1, code: code, name: name, aiCoaching: 1);

Future<String?> known(String code) async =>
    const {'seated_chest_press', 'flat_chest_press'}.contains(code)
    ? code
    : null;

void main() {
  test('keeps plan order and fills sets, reps and key points', () async {
    final loader = SessionLoader(
      api: FakeApi(
        library: {
          'seated_chest_press': ex('seated_chest_press', '坐姿推胸'),
          'flat_chest_press': ex('flat_chest_press', '平板卧推'),
        },
      ),
      resolveAction: known,
    );
    final r = await loader.load([
      item('seated_chest_press', sets: 3, reps: 10),
      item('flat_chest_press', sets: 2, reps: 8),
    ]);
    expect(r.entries.map((e) => e.planned.name), ['坐姿推胸', '平板卧推']);
    expect(r.entries[0].planned.sets, 3);
    expect(r.entries[0].planned.reps, 10);
    expect(r.entries[1].planned.sets, 2);
    expect(r.entries[0].planned.keyPoints.single.title, '起始姿势');
    expect(r.skipped, isEmpty);
  });

  test('missing sets and reps fall back to defaults', () async {
    final loader = SessionLoader(
      api: FakeApi(
        library: {'seated_chest_press': ex('seated_chest_press', '坐姿推胸')},
      ),
      resolveAction: known,
    );
    final r = await loader.load([item('seated_chest_press')]);
    expect(r.entries.single.planned.sets, 3);
    expect(r.entries.single.planned.reps, 12);
  });

  test(
    'actions that are not AI coaching are left out without a warning',
    () async {
      final api = FakeApi(
        library: {'seated_chest_press': ex('seated_chest_press', '坐姿推胸')},
      );
      final r = await SessionLoader(
        api: api,
        resolveAction: known,
      ).load([item('seated_chest_press'), item('plank', mode: 'manual')]);
      expect(r.entries, hasLength(1));
      expect(r.skipped, isEmpty);
      expect(api.lookups, ['seated_chest_press'], reason: '非 AI 动作不去请求');
    },
  );

  test(
    'an action with no evaluation config is skipped with a reason',
    () async {
      final r = await SessionLoader(
        api: FakeApi(library: {'squat': ex('squat', '徒手深蹲')}),
        resolveAction: known,
      ).load([item('squat', name: '徒手深蹲')]);
      expect(r.entries, isEmpty);
      expect(r.skipped.single.name, '徒手深蹲');
      expect(r.skipped.single.reason, '暂不支持此动作的评价');
    },
  );

  test(
    'timed actions are skipped because counting by seconds is not supported',
    () async {
      final r =
          await SessionLoader(
            api: FakeApi(
              library: {'seated_chest_press': ex('seated_chest_press', 'x')},
            ),
            resolveAction: known,
          ).load([
            item(
              'seated_chest_press',
              name: '平板支撑',
              type: 'duration',
              seconds: 30,
            ),
          ]);
      expect(r.entries, isEmpty);
      expect(r.skipped.single.reason, contains('计时类'));
    },
  );

  test('no targetType but only seconds is treated as a timed action', () async {
    final r = await SessionLoader(
      api: FakeApi(
        library: {'seated_chest_press': ex('seated_chest_press', 'x')},
      ),
      resolveAction: known,
    ).load([item('seated_chest_press', name: '坐姿推胸', seconds: 30)]);
    expect(r.entries, isEmpty);
    expect(r.skipped.single.reason, contains('计时类'));
  });

  test('a library lookup failure skips only that action', () async {
    final r =
        await SessionLoader(
          api: FakeApi(
            library: {'flat_chest_press': ex('flat_chest_press', '平板卧推')},
            failLibrary: {'seated_chest_press'},
          ),
          resolveAction: known,
        ).load([
          item('seated_chest_press', name: '坐姿推胸'),
          item('flat_chest_press'),
        ]);
    expect(r.entries.single.planned.name, '平板卧推');
    expect(r.skipped.single.name, '坐姿推胸');
    expect(r.skipped.single.reason, '动作资料加载失败');
  });

  test('an action missing from the library is reported', () async {
    final r = await SessionLoader(
      api: FakeApi(),
      resolveAction: known,
    ).load([item('seated_chest_press', name: '坐姿推胸')]);
    expect(r.skipped.single.reason, '动作资料不存在');
  });

  test('a key points failure does not drop the action', () async {
    final r = await SessionLoader(
      api: FakeApi(
        library: {'seated_chest_press': ex('seated_chest_press', '坐姿推胸')},
        failPoints: true,
      ),
      resolveAction: known,
    ).load([item('seated_chest_press')]);
    expect(r.entries.single.planned.keyPoints, isEmpty);
    expect(r.skipped, isEmpty);
  });

  test('nothing to do gives an empty result', () async {
    final r = await SessionLoader(
      api: FakeApi(),
      resolveAction: known,
    ).load([]);
    expect(r.isEmpty, isTrue);
  });
}
