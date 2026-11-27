import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_lina/models/body_metrics.dart';
import 'package:flutter_lina/pages/mine/body_metrics_page.dart';

void main() {
  testWidgets('身体数据页展示当前数据、趋势和历史记录', (tester) async {
    _useDesignSize(tester);
    final records = [
      BodyMetrics(
        id: 1,
        recordDate: DateTime(2026, 11, 7),
        weightKg: 69.4,
        bodyFatPct: 14.0,
      ),
      BodyMetrics(
        id: 2,
        recordDate: DateTime(2026, 11, 8),
        weightKg: 69.1,
        bodyFatPct: 13.8,
      ),
      BodyMetrics(
        id: 3,
        recordDate: DateTime(2026, 11, 9),
        weightKg: 69.0,
        bodyFatPct: 13.7,
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(home: BodyMetricsPage(loader: () async => records)),
    );
    await tester.pumpAndSettle();

    expect(find.text('身体数据'), findsOneWidget);
    expect(find.text('当前体重'), findsOneWidget);
    expect(find.text('69.0'), findsOneWidget);
    expect(find.text('当前体脂率'), findsOneWidget);
    expect(find.text('13.7'), findsOneWidget);
    expect(find.text('近 30 天下降 0.4 kg'), findsOneWidget);
    expect(find.text('近 30 天下降 0.3%'), findsOneWidget);
    expect(find.text('变化趋势'), findsOneWidget);
    expect(find.text('历史记录'), findsOneWidget);
    expect(find.text('共 3 条'), findsOneWidget);
    // 页面只在记录日期等于今天时才加「· 今天」；测试里的日期是固定的，所以只断言日期本身。
    expect(find.text('11月9日'), findsOneWidget);
    expect(find.text('体脂 13.7%'), findsOneWidget);

    await tester.tap(find.text('体脂率'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('记录今日身体数据保存后刷新列表', (tester) async {
    _useDesignSize(tester);
    var records = [
      BodyMetrics(
        id: 1,
        recordDate: DateTime.now().subtract(const Duration(days: 1)),
        weightKg: 69.4,
        bodyFatPct: 14.0,
      ),
    ];
    double? savedWeight;
    double? savedFat;

    await tester.pumpWidget(
      MaterialApp(
        home: BodyMetricsPage(
          loader: () async => records,
          saver: (weight, fat) async {
            savedWeight = weight;
            savedFat = fat;
            records = [
              ...records,
              BodyMetrics(
                id: 2,
                recordDate: DateTime.now(),
                weightKg: weight,
                bodyFatPct: fat,
              ),
            ];
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('record-body-metrics')));
    await tester.pumpAndSettle();
    expect(find.text('记录今日身体数据'), findsWidgets);

    await tester.enterText(find.byKey(const Key('body-weight-field')), '68.5');
    await tester.enterText(find.byKey(const Key('body-fat-field')), '13.2');
    await tester.tap(find.byKey(const Key('save-body-metrics')));
    await tester.pumpAndSettle();

    expect(savedWeight, 68.5);
    expect(savedFat, 13.2);
    expect(find.text('68.5'), findsOneWidget);
    expect(find.text('13.2'), findsOneWidget);
    // 今天的记录要带「· 今天」；其他日期不带（第一个测试里是固定的旧日期）。
    final today = DateTime.now();
    expect(find.text('${today.month}月${today.day}日 · 今天'), findsOneWidget);
    expect(find.text('今日身体数据已保存'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有身体数据时展示空状态', (tester) async {
    _useDesignSize(tester);
    await tester.pumpWidget(
      MaterialApp(home: BodyMetricsPage(loader: () async => const [])),
    );
    await tester.pumpAndSettle();

    expect(find.text('还没有身体数据'), findsOneWidget);
    expect(find.text('记录体重和体脂率后会在这里展示趋势'), findsOneWidget);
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
