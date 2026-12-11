import 'dart:convert';

import 'reminder_planner.dart';
import '../coach/coach_identity.dart';

/// 提醒来电变成系统通知时的内容与标识。纯逻辑，不依赖通知插件，所以能完整测试。
class ReminderNotification {
  const ReminderNotification._();

  /// 通知渠道（安卓）。渠道的重要性和铃声创建后用户才能在系统设置里调，
  /// 所以 id 一旦发布就不能随便改。
  /// 渠道的铃声建好后系统不让改，所以换铃声要换渠道 id。
  /// v1（`lina_reminder_call`）用的是通知提示音，真机上听起来像没响，已废弃。
  static const channelId = 'lina_reminder_call_v2';
  static const oldChannelIds = ['lina_reminder_call'];
  static const channelName = '训练提醒来电';
  static const channelDescription = '训练前 $coachDisplayName 打来的提醒电话';

  /// 点击通知时带回来的负载类型。
  static const payloadType = 'reminder_call';

  /// 系统通知需要 int 类型的 id。把提醒的字符串 id 稳定地映射成 int：
  /// 同一个提醒永远得到同一个 int，才能取消和覆盖。
  ///
  /// 用 FNV-1a 32 位，并限制在正的 31 位范围内（安卓通知 id 是 32 位有符号整数）。
  static int notificationId(String reminderId) {
    var h = 0x811c9dc5;
    for (final unit in reminderId.codeUnits) {
      h ^= unit;
      h = (h * 0x01000193) & 0xFFFFFFFF;
    }
    return h & 0x7FFFFFFF;
  }

  static String title() => '$coachDisplayName 来电';

  /// 通知正文：只写事实（几点的训练），不写成教练的话。
  static String body(PlannedReminder r) => r.isCallback
      ? '你约的训练提醒来电到了'
      : '${_hm(r.trainingAt)} 的训练快开始了，接听让 $coachDisplayName 提醒你';

  /// 点击通知带回来的数据。
  static String payload(PlannedReminder r) => jsonEncode({
    't': payloadType,
    'id': r.id,
    'train': r.trainingAt.toUtc().toIso8601String(),
    'fire': r.fireAt.toUtc().toIso8601String(),
  });

  /// 解析点击通知带回来的负载。不是提醒来电或数据坏了返回 null。
  static TappedReminder? parsePayload(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final d = jsonDecode(raw);
      if (d is! Map || d['t'] != payloadType) return null;
      final id = '${d['id'] ?? ''}';
      final train = DateTime.tryParse('${d['train']}')?.toLocal();
      final fire = DateTime.tryParse('${d['fire']}')?.toLocal();
      if (id.isEmpty || train == null || fire == null) return null;
      return TappedReminder(id: id, trainingAt: train, fireAt: fire);
    } catch (_) {
      return null;
    }
  }

  static String hm(DateTime d) => _hm(d);

  static String _hm(DateTime d) =>
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

/// 用户点了系统通知。
class TappedReminder {
  const TappedReminder({
    required this.id,
    required this.trainingAt,
    required this.fireAt,
  });

  final String id;
  final DateTime trainingAt;
  final DateTime fireAt;
}

/// 点开通知时这个来电还能不能接。
///
/// 通知可能在锁屏上放了很久：太久以后再点，训练早就开始或结束了，这时再“来电”
/// 没有意义，应当当作未接来电。
enum TapDecision {
  /// 现在接，打开通话页。
  answer,

  /// 太晚了：记一条未接来电，不打开通话。
  missed,
}

TapDecision decideTap(
  TappedReminder t, {
  required DateTime now,
  Duration lateTolerance = const Duration(minutes: 5),
}) {
  // 训练已经开始超过容忍时间，提醒就没意义了。
  return now.isAfter(t.trainingAt.add(lateTolerance))
      ? TapDecision.missed
      : TapDecision.answer;
}
