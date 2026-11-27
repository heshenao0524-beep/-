import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/api/business/exercise_api.dart';
import 'package:flutter_lina/models/dict_item.dart';
import 'package:flutter_lina/models/exercise.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_lina/pages/home/exercise_library_page.dart';

void main() {
  test('动作库接口按 total 自动翻页拉全', () async {
    final client = _PagedClient();
    final exercises = await ExerciseApi(client).listAllLibrary(pageSize: 2);

    expect(client.pages, [1, 2]);
    expect(exercises.map((exercise) => exercise.name), ['A', 'B', 'C']);
  });

  testWidgets('动作库拉取接口和字典数据，并在本地完成分类 / 器械 / 搜索', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final api = _FakeExerciseApi(_exercises);
    await tester.pumpWidget(
      MaterialApp(
        home: ExerciseLibraryPage(api: api, dictLoader: _fakeDict),
      ),
    );
    await tester.pumpAndSettle();

    expect(api.loadCount, 1);
    expect(find.text('找到适合你的动作'), findsOneWidget);
    expect(find.text('胸部'), findsNWidgets(2)); // 字典分类 + 列表标题
    expect(find.text('跪姿俯卧撑'), findsOneWidget);
    expect(find.text('哑铃卧推'), findsOneWidget);
    expect(find.text('2 个动作'), findsOneWidget);
    // 接口返回的是 dict_value，列表要按字典翻译成中文。
    expect(find.text('自重 · 入门'), findsOneWidget);
    expect(find.text('哑铃 · 基础'), findsOneWidget);
    expect(find.text('AI 指导试点'), findsOneWidget);
    // 全局 InputDecorationTheme 是白底填充，搜索框必须显式关掉，
    // 否则会在灰底里套一个白色输入框。
    final searchField = tester.widget<TextField>(find.byType(TextField));
    expect(searchField.decoration?.filled, isFalse);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('背部'));
    await tester.pumpAndSettle();
    expect(find.text('高位下拉'), findsOneWidget);
    expect(find.text('跪姿俯卧撑'), findsNothing);
    expect(find.text('2 个动作'), findsOneWidget);

    await tester.tap(find.text('哑铃'));
    await tester.pumpAndSettle();
    expect(find.text('单臂哑铃划船'), findsOneWidget);
    expect(find.text('高位下拉'), findsNothing);
    expect(find.text('1 个动作'), findsOneWidget);

    await tester.tap(find.text('全部器械'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '平板');
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('搜索结果'), findsOneWidget);
    expect(find.text('平板支撑'), findsOneWidget);
    expect(find.text('1 个动作'), findsOneWidget);

    await tester.tap(find.text('核心'));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('平板支撑'), findsOneWidget);
    expect(find.text('搜索结果'), findsNothing);
    // 分类 / 器械 / 搜索都是本地过滤，不重新请求接口。
    expect(api.loadCount, 1);
    expect(tester.takeException(), isNull);
  });
}

class _FakeExerciseApi extends ExerciseApi {
  _FakeExerciseApi(this.exercises)
    : super(LiNaApiClient(baseUrl: 'http://localhost'));

  final List<Exercise> exercises;
  int loadCount = 0;

  @override
  Future<List<Exercise>> listAllLibrary({int pageSize = 200}) async {
    loadCount++;
    return exercises;
  }
}

/// 只用来验证 [ExerciseApi.listAllLibrary] 的翻页逻辑，不发真实请求。
class _PagedClient extends LiNaApiClient {
  _PagedClient() : super(baseUrl: 'http://localhost');

  final List<int> pages = [];

  @override
  Future<Map<String, dynamic>> get(
    String path, {
    Map<String, Object?>? queryParameters,
    bool useToken = true,
    Duration? timeout,
  }) async {
    final page = int.tryParse('${queryParameters?['pageNum']}') ?? 1;
    pages.add(page);
    if (page == 1) {
      return {
        'total': 3,
        'rows': [
          {'id': 1, 'code': 'a', 'name': 'A'},
          {'id': 2, 'code': 'b', 'name': 'B'},
        ],
      };
    }
    return {
      'total': 3,
      'rows': [
        {'id': 3, 'code': 'c', 'name': 'C'},
      ],
    };
  }
}

Future<List<DictItem>> _fakeDict(
  String dictType, {
  bool refresh = false,
}) async {
  switch (dictType) {
    case 'muscle_group_classification':
      return const [
        DictItem(label: '胸部', value: 'chest'),
        DictItem(label: '背部', value: 'back'),
        DictItem(label: '核心', value: 'core'),
      ];
    case 'exercise_equipment':
      return const [
        DictItem(label: '自重', value: 'bodyweight'),
        DictItem(label: '哑铃', value: 'dumbbell'),
        DictItem(label: '固定器械', value: 'machine'),
      ];
    case 'exercise_difficulty':
      return const [
        DictItem(label: '入门', value: 'beginner'),
        DictItem(label: '基础', value: 'basic'),
        DictItem(label: '进阶', value: 'advanced'),
      ];
    default:
      return const <DictItem>[];
  }
}

const _exercises = [
  Exercise(
    code: 'kneeling_pushup',
    name: '跪姿俯卧撑',
    primaryMuscle: 'chest',
    primaryMuscleName: '胸部',
    equipment: 'bodyweight',
    difficulty: 'beginner',
    aiCoaching: 1,
  ),
  Exercise(
    code: 'dumbbell_press',
    name: '哑铃卧推',
    primaryMuscle: 'chest',
    primaryMuscleName: '胸部',
    equipment: 'dumbbell',
    difficulty: 'basic',
  ),
  Exercise(
    code: 'lat_pulldown',
    name: '高位下拉',
    primaryMuscle: 'back',
    primaryMuscleName: '背部',
    equipment: 'machine',
    difficulty: 'basic',
  ),
  Exercise(
    code: 'dumbbell_row',
    name: '单臂哑铃划船',
    primaryMuscle: 'back',
    primaryMuscleName: '背部',
    equipment: 'dumbbell',
    difficulty: 'basic',
  ),
  Exercise(
    code: 'plank',
    name: '平板支撑',
    primaryMuscle: 'core',
    primaryMuscleName: '核心',
    equipment: 'bodyweight',
    difficulty: 'beginner',
    aiCoaching: 1,
  ),
];
