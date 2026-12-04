import '../../api/v1/user_v1_api.dart';
import '../../app/app_session.dart';
import '../../memory/local_first_record.dart';
import '../../models/v1/training_profile.dart';

/// 训练档案本机优先：读先给本机存的，后端有记录时以后端为准；写先落本机，
/// 再推 `PUT /api/v1/user/profile`。后端接口没上线、断网时照常可填可改。
class TrainingProfileStore {
  TrainingProfileStore._();

  // 接口实例惰性取：没有后端配置的环境取不到就只用本机。
  static final _record = LocalFirstRecord<TrainingProfile>(
    key: () => 'lina_training_profile_v1_${AppSession.current?.id ?? ''}',
    fromJson: TrainingProfile.fromJson,
    toJson: (p) => p.toJson(),
    fetch: () => UserV1Api.instance.fetchRecordedProfile(),
    push: (p) => UserV1Api.instance.updateProfile(p),
    tag: 'profile',
  );

  /// 本机和后端都没有时给一份空档案，页面照常可填。
  static Future<TrainingProfile> load() async =>
      await _record.load() ?? const TrainingProfile();

  /// Unlike the editor, the coach must not present a default profile as user input.
  static Future<TrainingProfile?> loadRecorded() => _record.load(requireSource: true);

  /// 仅读本机缓存的训练档案，不触发网络。
  static Future<TrainingProfile?> loadLocal() => _record.loadLocal();

  static Future<void> save(TrainingProfile profile) => _record.save(profile);
}
