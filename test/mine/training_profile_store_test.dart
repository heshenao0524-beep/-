import 'package:flutter/material.dart';
import 'package:flutter_lina/app/app_session.dart';
import 'package:flutter_lina/models/v1/training_profile.dart';
import 'package:flutter_lina/pages/mine/training_profile_page.dart';
import 'package:flutter_lina/pages/mine/training_profile_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppSession.current = null;
  });

  test('a profile saved on this device loads without the server', () async {
    await TrainingProfileStore.save(const TrainingProfile(goal: '增肌'));
    expect((await TrainingProfileStore.load()).goal, '增肌');
  });

  test('nothing saved yet loads as an empty profile', () async {
    expect((await TrainingProfileStore.load()).goal, '');
  });

  test('each user keeps their own profile', () async {
    AppSession.current = AppSession()..id = 'u1';
    await TrainingProfileStore.save(const TrainingProfile(goal: '减脂'));
    AppSession.current = AppSession()..id = 'u2';
    expect((await TrainingProfileStore.load()).goal, '');
  });

  testWidgets('the page shows the form from this device when the server is down', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: TrainingProfilePage()),
    );
    await tester.pumpAndSettle();
    expect(find.text('训练资料加载失败'), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('保存'), findsOneWidget);
  });
}
