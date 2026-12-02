import 'dart:convert';

import '../app/app_session.dart';
import '../memory/memory_store.dart';
import '../memory/prefs_key_value_store.dart';
import '../models/v1/training_report.dart';

/// 训练记录的本机保存：训练结束时写一份，报告接口拿不到（没上线 / 断网）时
/// 训练档案页用它顶上。按用户 id 隔离，最多留 [maxReports] 条。
class LocalReportStore {
  LocalReportStore([KeyValueStore Function()? kv, String Function()? userId])
    : _kv = kv ?? PrefsKeyValueStore.new,
      _userId = userId ?? (() => AppSession.current?.id ?? '');

  static final instance = LocalReportStore();

  static const maxReports = 200;

  // 每次操作现取：SharedPreferences 的实例在取失败一次后不会自己恢复。
  final KeyValueStore Function() _kv;
  final String Function() _userId;

  static String _key(String userId) => 'lina_training_reports_v1_$userId';

  /// 加入一条记录；同一 id 再写是覆盖（服务端补回来的那条和本机的同 id）。
  Future<void> add(TrainingReport report) async {
    final userId = _userId();
    if (userId.isEmpty || report.id.isEmpty) return;
    try {
      final rest = (await list()).where((r) => r.id != report.id);
      final next = [report, ...rest].take(maxReports).toList();
      await _kv().write(
        _key(userId),
        jsonEncode([for (final r in next) {...r.toJson(), 'local_video_archive': ?r.localVideoArchiveId}]),
      );
    } catch (_) {
      // 本机都存不下就算了，不影响训练收尾。
    }
  }

  Future<List<TrainingReport>> list() async {
    final userId = _userId();
    if (userId.isEmpty) return const [];
    try {
      final raw = await _kv().read(_key(userId));
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final item in decoded)
          if (item is Map)
            TrainingReport.fromJson(Map<String, Object?>.from(item), localVideoArchiveId: item['local_video_archive'] as String?),
      ];
    } catch (_) {
      return const [];
    }
  }
}
