import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/models/dict_item.dart';
import 'package:flutter_lina/models/generated_plan.dart';
import 'package:flutter_lina/models/plan_template.dart';
import 'package:flutter_lina/pages/onboarding/onboarding_page.dart';

final _fakeDicts = <String, List<DictItem>>{
  'training_goal': const [
    DictItem(label: '减脂减重', value: 'fat_loss'),
    DictItem(label: '增肌塑形', value: 'muscle_gain'),
    DictItem(label: '核心强化', value: 'core_strengthen'),
    DictItem(label: '形态改善', value: 'shape_improve'),
    DictItem(label: '保持健康', value: 'health_maintain'),
  ],
  'muscle_group_classification': const [
    DictItem(label: '胸部', value: 'chest'),
    DictItem(label: '背部', value: 'back'),
    DictItem(label: '肩部', value: 'shoulder'),
    DictItem(label: '手臂', value: 'arm'),
    DictItem(label: '臀腿', value: 'glute_leg'),
    DictItem(label: '小腿', value: 'calf'),
  ],
  'current_body_type': const [
    DictItem(label: '体脂率 <15%', value: 'under_15'),
    DictItem(label: '正常 15%~20%', value: 'normal_15_20'),
    DictItem(label: '偏胖 >25%', value: 'over_25'),
  ],
  'target_body_type': const [
    DictItem(label: '均匀有型（18%~20%）', value: 'balanced_18_20'),
    DictItem(label: '线条清晰（15%~18%）', value: 'defined_15_18'),
    DictItem(label: '肌肉健硕（15%~18%）', value: 'muscular_15_18'),
  ],
  'course_level': const [
    DictItem(label: '零基础', value: 'beginner'),
    DictItem(label: '初级入门课程', value: 'entry'),
    DictItem(label: '中高级进阶', value: 'intermediate_advanced'),
  ],
  'exercise_frequency': const [
    DictItem(label: '不怎么运动', value: 'rarely'),
    DictItem(label: '适度运动', value: 'moderate'),
    DictItem(label: '坚持运动', value: 'regularly'),
  ],
  'current_state': const [
    DictItem(label: '久坐', value: 'sedentary'),
    DictItem(label: '经常熬夜', value: 'stay_up_late'),
    DictItem(label: '偶尔失眠', value: 'occasional_insomnia'),
    DictItem(label: '其他', value: 'other'),
  ],
  'health_status': const [
    DictItem(label: '身体健康，火力满满', value: 'energetic'),
    DictItem(label: '没有精神，容易疲惫', value: 'tired'),
    DictItem(label: '免疫力下降，工作/生活有压力', value: 'low_immunity'),
    DictItem(label: '身体有点偏紧', value: 'stiff'),
    DictItem(label: '肠胃不适', value: 'digestive'),
  ],
  'injury_history': const [
    DictItem(label: '无', value: 'none'),
    DictItem(label: '脚踝', value: 'ankle'),
    DictItem(label: '膝盖', value: 'knee'),
    DictItem(label: '手腕', value: 'wrist'),
    DictItem(label: '腿', value: 'leg'),
    DictItem(label: '背', value: 'back'),
  ],
};

Future<List<DictItem>> _fakeDictLoader(
  String type, {
  bool refresh = false,
}) async {
  return _fakeDicts[type] ?? const <DictItem>[];
}

Future<GeneratedPlan> _fakePlan(Map<String, Object?> questionnaire) async {
  await Future<void>.delayed(const Duration(milliseconds: 300));
  return GeneratedPlan(
    planName: '4 周新手减脂启动计划',
    intro: '后台 AI 根据问卷生成的方案',
    weeks: 4,
    weeklyCount: 3,
    sessionMinutes: 30,
    days: [
      GeneratedPlanDay(
        dayName: '周一',
        weekNo: 1,
        time: '19:30',
        durationMinutes: 18,
        planName: '全身激活',
        items: [
          PlanTemplateItem(
            exerciseName: '深蹲',
            targetSets: 3,
            targetType: 'reps',
            targetReps: 12,
          ),
        ],
      ),
      GeneratedPlanDay(
        dayName: '周三',
        weekNo: 1,
        time: '19:30',
        durationMinutes: 20,
        planName: '下肢力量',
        items: [
          PlanTemplateItem(
            exerciseName: '弓步蹲',
            targetSets: 3,
            targetType: 'reps',
            targetReps: 10,
          ),
        ],
      ),
      GeneratedPlanDay(
        dayName: '周五',
        weekNo: 1,
        time: '19:30',
        durationMinutes: 22,
        planName: '核心与上肢',
        items: [
          PlanTemplateItem(
            exerciseName: '平板支撑',
            targetSets: 3,
            targetType: 'duration',
            targetSeconds: 30,
          ),
        ],
      ),
    ],
  );
}

void main() {
  testWidgets('问卷首屏展示注册带过来的基础资料', (tester) async {
    _useDesignSize(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: OnboardingPage(
          phone: '13800138000',
          initialNickname: '林一',
          initialHeightText: '175',
          initialWeightText: '66.0',
          initialGoal: '减脂塑形',
          initialExperience: '偶尔训练',
          dictLoader: _fakeDictLoader,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('基础资料'), findsOneWidget);
    expect(find.text('先认识一下你'), findsOneWidget);
    expect(find.text('1/5'), findsOneWidget);
    final fields = tester
        .widgetList<TextField>(find.byType(TextField))
        .toList();
    expect(fields[0].controller?.text, '林一');
    expect(fields[1].controller?.text, '175');
    expect(fields[2].controller?.text, '66.0');
    expect(find.text('请选择出生年月'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('问卷可滑动到训练时间并生成和确认 AI 方案', (tester) async {
    _useDesignSize(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: OnboardingPage(
          phone: '13800138000',
          initialNickname: '林一',
          initialHeightText: '175',
          initialWeightText: '66.0',
          initialGoal: '减脂塑形',
          initialExperience: '偶尔训练',
          dictLoader: _fakeDictLoader,
          planGenerator: _fakePlan,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final pageView = find.byType(PageView);
    await tester.drag(pageView, const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(find.text('你的训练目标'), findsOneWidget);
    expect(find.text('想练的部位（可多选）'), findsOneWidget);

    await tester.drag(find.byType(ListView).first, const Offset(0, -300));
    await tester.pumpAndSettle();
    await tester.tap(find.text('胸部'));
    await tester.pump();

    await tester.drag(pageView, const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(find.text('健康情况'), findsOneWidget);
    expect(find.text('当前状态（可多选）'), findsOneWidget);
    expect(find.text('受过伤的部位（可多选）'), findsOneWidget);
    expect(find.text('当前没有伤病'), findsOneWidget);

    await tester.drag(pageView, const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(find.text('训练时间'), findsOneWidget);
    expect(find.text('每周训练日（可多选）'), findsOneWidget);
    expect(find.text('未选择'), findsOneWidget);
    expect(find.text('每次运动时长'), findsOneWidget);
    expect(find.text('30 分钟'), findsOneWidget);

    await tester.tap(find.text('周一'));
    await tester.tap(find.text('周三'));
    await tester.tap(find.text('周五'));
    await tester.pumpAndSettle();
    expect(find.text('已选 3 天'), findsOneWidget);

    await tester.drag(find.byType(ListView).first, const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.text('方便训练的时间'), findsOneWidget);
    expect(find.text('选择时间 19:30'), findsOneWidget);
    expect(find.text('每周 3 天 · 每次 30 分钟'), findsOneWidget);

    await tester.tap(find.text('生成我的 AI 方案'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('你的专属方案'), findsOneWidget);
    expect(find.text('AI 正在生成你的方案…'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('4 周'), findsWidgets);
    expect(find.text('后台 AI 根据问卷生成的方案'), findsOneWidget);
    expect(find.text('第一周安排'), findsOneWidget);
    expect(find.text('确认方案，开始训练'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

/// 设计稿是 390 × 844，按 3 倍屏换算成物理像素。
void _useDesignSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}
