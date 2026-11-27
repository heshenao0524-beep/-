import 'package:flutter_lina/api/business/questionnaire_api.dart';
import 'package:flutter_lina/api/business/user_preferences_api.dart';
import 'package:flutter_lina/memory/profile_loader.dart';
import 'package:flutter_lina/models/dict_item.dart';
import 'package:flutter_lina/models/user_preferences.dart';
import 'package:flutter_lina/models/user_questionnaire.dart';
import 'package:flutter_lina/network/lina_api_client.dart';
import 'package:flutter_test/flutter_test.dart';

class FakePrefs extends UserPreferencesApi {
  FakePrefs(this.value, {this.fail = false})
    : super(LiNaApiClient(baseUrl: 'http://localhost'));
  final UserPreferences value;
  final bool fail;

  @override
  Future<UserPreferences> getMine() async {
    if (fail) throw StateError('x');
    return value;
  }
}

class FakeQuestionnaire extends QuestionnaireApi {
  FakeQuestionnaire(this.rows, {this.fail = false})
    : super(LiNaApiClient(baseUrl: 'http://localhost'));
  final List<UserQuestionnaire> rows;
  final bool fail;

  @override
  Future<List<UserQuestionnaire>> listMine() async {
    if (fail) throw StateError('x');
    return rows;
  }
}

DictItem d(String value, String label) => DictItem(value: value, label: label);

Future<List<DictItem>> dict(String type) async => switch (type) {
  'training_goal' => [d('fat_loss', '减脂'), d('muscle', '增肌')],
  'injury_history' => [d('none', '无'), d('knee', '膝盖'), d('shoulder', '肩部')],
  _ => const [],
};

void main() {
  test('turns codes into Chinese and drops the "none" injury', () async {
    final p = await ProfileLoader(
      preferences: FakePrefs(
        const UserPreferences(
          nickName: '小雨',
          goalType: 'fat_loss',
          trainingExperience: '新手',
        ),
      ),
      questionnaire: FakeQuestionnaire([
        const UserQuestionnaire(injuryCodes: ['none', 'knee', 'shoulder']),
      ]),
      dict: dict,
    ).load();
    expect(p.nickname, '小雨');
    expect(p.goal, '减脂');
    expect(p.level, '新手');
    expect(p.injuries, ['膝盖', '肩部']);
  });

  test('uses the session name when the preferences have none', () async {
    final p = await ProfileLoader(
      preferences: FakePrefs(const UserPreferences()),
      questionnaire: FakeQuestionnaire(const []),
      dict: dict,
    ).load(fallbackNickname: '林一');
    expect(p.nickname, '林一');
  });

  test(
    'a code the dictionary does not know is never passed on as a word',
    () async {
      final p = await ProfileLoader(
        preferences: FakePrefs(
          const UserPreferences(goalType: 'weight_loss_x'),
        ),
        questionnaire: FakeQuestionnaire(const []),
        dict: dict,
      ).load();
      expect(p.goal, isNull);
    },
  );

  test('a Chinese value that is not in the dictionary is kept', () async {
    final p = await ProfileLoader(
      preferences: FakePrefs(const UserPreferences(goalType: '塑形')),
      questionnaire: FakeQuestionnaire(const []),
      dict: dict,
    ).load();
    expect(p.goal, '塑形');
  });

  test('the goal falls back to the questionnaire', () async {
    final p = await ProfileLoader(
      preferences: FakePrefs(const UserPreferences()),
      questionnaire: FakeQuestionnaire([
        const UserQuestionnaire(goalCode: 'muscle'),
      ]),
      dict: dict,
    ).load();
    expect(p.goal, '增肌');
  });

  test('the newest questionnaire wins', () async {
    final p = await ProfileLoader(
      preferences: FakePrefs(const UserPreferences()),
      questionnaire: FakeQuestionnaire([
        UserQuestionnaire(
          injuryCodes: const ['knee'],
          updateTime: DateTime(2026, 1, 1),
        ),
        UserQuestionnaire(
          injuryCodes: const ['shoulder'],
          updateTime: DateTime(2026, 11, 1),
        ),
      ]),
      dict: dict,
    ).load();
    expect(p.injuries, ['肩部']);
  });

  test('one failing source does not lose the other', () async {
    final p = await ProfileLoader(
      preferences: FakePrefs(const UserPreferences(), fail: true),
      questionnaire: FakeQuestionnaire([
        const UserQuestionnaire(goalCode: 'muscle', injuryCodes: ['knee']),
      ]),
      dict: dict,
    ).load(fallbackNickname: '林一');
    expect(p.nickname, '林一');
    expect(p.goal, '增肌');
    expect(p.injuries, ['膝盖']);
  });

  test(
    'both sources failing gives an empty profile, not an exception',
    () async {
      final p = await ProfileLoader(
        preferences: FakePrefs(const UserPreferences(), fail: true),
        questionnaire: FakeQuestionnaire(const [], fail: true),
        dict: dict,
      ).load();
      expect(p.nickname, isNull);
      expect(p.goal, isNull);
      expect(p.injuries, isEmpty);
    },
  );

  test(
    'a failing dictionary falls back to keeping Chinese, dropping codes',
    () async {
      final p = await ProfileLoader(
        preferences: FakePrefs(const UserPreferences(goalType: 'fat_loss')),
        questionnaire: FakeQuestionnaire(const []),
        dict: (_) async => throw StateError('x'),
      ).load();
      expect(p.goal, isNull);
    },
  );
}
