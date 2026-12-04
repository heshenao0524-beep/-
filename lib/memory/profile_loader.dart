import '../api/business/questionnaire_api.dart';
import '../api/business/user_preferences_api.dart';
import '../api/system/dict/dict_service.dart';
import '../models/dict_item.dart';
import '../models/v1/training_profile.dart';
import '../pages/mine/training_profile_store.dart';
import '../utils/lina_log.dart';

/// 档案：问卷、偏好与训练资料里与教练有关的几项，已翻译成中文。拿不到的字段是 null 或空，
/// 不编造。
class UserProfile {
  const UserProfile({
    this.nickname,
    this.goal,
    this.level,
    this.injuries = const [],
    this.gender,
    this.periodTrackingEnabled,
  });

  final String? nickname;
  final String? goal;
  final String? level;

  /// 伤病史（中文），不含“无”。
  final List<String> injuries;

  /// 性别中文（“女” / “男”），未设置时为 null。
  final String? gender;

  /// 是否在训练资料中开启经期追踪；未保存过训练资料时为 null。
  final bool? periodTrackingEnabled;
}

typedef DictLoader = Future<List<DictItem>> Function(String type);

/// 从后端现有接口与训练资料拼出档案。任何一项失败都只是那一项为空，不影响训练。
class ProfileLoader {
  ProfileLoader({
    UserPreferencesApi? preferences,
    QuestionnaireApi? questionnaire,
    DictLoader? dict,
    Future<TrainingProfile?> Function()? trainingProfile,
  }) : _prefs = preferences ?? UserPreferencesApi.instance,
       _q = questionnaire ?? QuestionnaireApi.instance,
       _dict = dict ?? ((t) => DictService.instance.load(t)),
       _trainingProfile =
           trainingProfile ??
           (preferences == null && questionnaire == null
               ? TrainingProfileStore.loadLocal
               : null);

  final UserPreferencesApi _prefs;
  final QuestionnaireApi _q;
  final DictLoader _dict;
  final Future<TrainingProfile?> Function()? _trainingProfile;

  Future<UserProfile> load({String? fallbackNickname}) async {
    String? nickname = _text(fallbackNickname);
    String? goal;
    String? level;
    var injuries = const <String>[];
    String? gender;
    bool? periodTrackingEnabled;

    try {
      final p = await _prefs.getMine();
      nickname = _text(p.nickName) ?? nickname;
      goal = await _label('training_goal', p.goalType);
      level = _text(p.trainingExperience);
    } catch (e) {
      // 只记哪一步没取到和原因，不记内容。以前这里什么都不留，教练不认识他也没处查。
      linaLog('profile', '读偏好失败：${e.runtimeType}: $e');
    }

    try {
      final list = await _q.listMine();
      if (list.isNotEmpty) {
        // 最新一份问卷。
        final latest = list.reduce(
          (a, b) =>
              (a.updateTime ?? a.createTime ?? DateTime(0)).isAfter(
                b.updateTime ?? b.createTime ?? DateTime(0),
              )
              ? a
              : b,
        );
        goal ??= await _label('training_goal', latest.goalCode);
        final labels = <String>[];
        for (final code in latest.injuryCodes) {
          if (code == 'none') continue;
          final l = await _label('injury_history', code);
          if (l != null) labels.add(l);
        }
        injuries = labels;
      }
    } catch (e) {
      linaLog('profile', '读问卷失败：${e.runtimeType}: $e');
    }

    final tpLoader = _trainingProfile;
    if (tpLoader != null) {
      try {
        final tp = await tpLoader();
        if (tp != null) {
          gender = switch (tp.gender.trim()) {
            'female' || '女' => '女',
            'male' || '男' => '男',
            _ => null,
          };
          if (gender == '男') {
            periodTrackingEnabled = false;
          } else if (gender == '女' || tp.periodTrackingEnabled) {
            periodTrackingEnabled = tp.periodTrackingEnabled;
          }
          goal ??= _text(tp.goal);
          level ??= switch (tp.experienceLevel.trim()) {
            'beginner' => '零基础',
            'novice' => '新手',
            'intermediate' => '进阶',
            'experienced' => '熟练',
            _ => null,
          };
          if (injuries.isEmpty && tp.injuries.isNotEmpty) {
            injuries = [
              for (final item in tp.injuries)
                if (_text(item) != null && _text(item) != '无') _text(item)!,
            ];
          }
        }
      } catch (e) {
        linaLog('profile', '读训练资料失败：${e.runtimeType}: $e');
      }
    }

    linaLog(
      'profile',
      '档案：名字${nickname == null ? '没有' : '有'}，目标${goal == null ? '没有' : '有'}，'
          '经验${level == null ? '没有' : '有'}，性别${gender ?? '没有'}，伤病 ${injuries.length} 项',
    );
    return UserProfile(
      nickname: nickname,
      goal: goal,
      level: level,
      injuries: injuries,
      gender: gender,
      periodTrackingEnabled: periodTrackingEnabled,
    );
  }

  Future<String?> _label(String type, String? code) async {
    final value = _text(code);
    if (value == null) return null;
    try {
      for (final item in await _dict(type)) {
        if (item.value == value || item.label == value) return item.label;
      }
    } catch (_) {}
    // 字典里没有时，不把内部编码当成中文说出去。
    return RegExp(r'^[A-Za-z0-9_\-]+$').hasMatch(value) ? null : value;
  }

  static String? _text(String? v) {
    final t = v?.trim() ?? '';
    return t.isEmpty ? null : t;
  }
}
