import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/models/dict_item.dart';
import 'package:flutter_lina/models/user_questionnaire.dart';
import 'package:flutter_lina/pages/mine/questionnaire_detail_page.dart';
import 'package:flutter_lina/pages/mine/user_preferences_page.dart';

void main() {
  testWidgets('用户问卷列表展示后台记录，点击进入只读详情', (tester) async {
    _useDesignSize(tester);

    final records = [
      UserQuestionnaire(
        id: 2,
        goalCode: 'fat_loss',
        trainPartCodes: const ['chest', 'shoulder'],
        currentWeightKg: 66,
        targetWeightKg: 55,
        bodyTypeCode: 'normal_15_20',
        targetBodyTypeCode: 'defined_15_18',
        statusCodes: const ['sedentary'],
        conditionCode: 'tired',
        courseLevelCode: 'entry',
        injuryCodes: const ['none'],
        activityCode: 'moderate',
        scheduleWeekdays: const [1, 3, 5],
        preferredTime: '19:30:00',
        durationeachworkout: 30,
        createTime: DateTime(2026, 11, 6, 10, 30),
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: UserPreferencesPage(
          questionnaireLoader: () async => records,
          dictLoader: _fakeDict,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('用户偏好'), findsOneWidget);
    expect(find.text('问卷记录'), findsOneWidget);
    expect(find.text('共 1 份'), findsOneWidget);
    expect(find.text('减脂减重'), findsOneWidget);
    expect(find.text('初级入门课程 · 胸部、肩部'), findsOneWidget);
    expect(find.text('66 kg → 55 kg'), findsOneWidget);
    expect(find.text('周一、周三、周五 · 19:30'), findsOneWidget);

    await tester.tap(find.text('减脂减重'));
    await tester.pumpAndSettle();

    expect(find.byType(QuestionnaireDetailPage), findsOneWidget);
    expect(find.text('问卷详情'), findsOneWidget);
    expect(find.text('胸部、肩部'), findsOneWidget);
    expect(find.text('正常 15%~20%'), findsOneWidget);
    expect(find.text('线条清晰（15%~18%）'), findsOneWidget);
    expect(find.text('久坐'), findsOneWidget);
    expect(find.text('没有精神，容易疲惫'), findsOneWidget);
    expect(find.text('30 分钟'), findsOneWidget);
    expect(find.text('修改'), findsNothing);
    expect(find.text('删除'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有问卷记录时展示空状态', (tester) async {
    _useDesignSize(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: UserPreferencesPage(
          questionnaireLoader: () async => const [],
          dictLoader: _fakeDict,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('还没有问卷记录'), findsOneWidget);
    expect(find.text('完成注册问卷后会显示在这里'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

Future<List<DictItem>> _fakeDict(
  String dictType, {
  bool refresh = false,
}) async {
  switch (dictType) {
    case 'training_goal':
      return const [
        DictItem(label: '减脂减重', value: 'fat_loss'),
        DictItem(label: '增肌塑形', value: 'muscle_gain'),
        DictItem(label: '保持健康', value: 'health_maintain'),
      ];
    case 'muscle_group_classification':
      return const [
        DictItem(label: '胸部', value: 'chest'),
        DictItem(label: '肩部', value: 'shoulder'),
        DictItem(label: '背部', value: 'back'),
      ];
    case 'current_body_type':
      return const [
        DictItem(label: '体脂率 <15%', value: 'under_15'),
        DictItem(label: '正常 15%~20%', value: 'normal_15_20'),
      ];
    case 'target_body_type':
      return const [DictItem(label: '线条清晰（15%~18%）', value: 'defined_15_18')];
    case 'course_level':
      return const [
        DictItem(label: '零基础', value: 'beginner'),
        DictItem(label: '初级入门课程', value: 'entry'),
      ];
    case 'exercise_frequency':
      return const [DictItem(label: '适度运动', value: 'moderate')];
    case 'current_state':
      return const [DictItem(label: '久坐', value: 'sedentary')];
    case 'health_status':
      return const [DictItem(label: '没有精神，容易疲惫', value: 'tired')];
    case 'injury_history':
      return const [DictItem(label: '无', value: 'none')];
    default:
      return const <DictItem>[];
  }
}

/// 设计稿是 390 × 844，按 3 倍屏换算成物理像素。
void _useDesignSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}
