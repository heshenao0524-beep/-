// 视觉感知层改造验收测试：错误 severity 分级、有效重复计次开关
// （severe_error_no_count / confidence_min）、错误-关节映射与外部覆盖。
import 'dart:math' as math;

import 'package:pec_fly_sdk/pec_fly_sdk.dart';
import 'package:test/test.dart';

import 'chest_press_test.dart' show actionConfig, chestConfig, frame, lastComplete, runCycle;

const complete = 'complete_reversal_confirmed';

/// 用合成规则结果组装一帧快照，隔离测试错误事件的 severity 字段。
Map<String, dynamic> snapshot(
  Map<String, dynamic> config,
  Map<String, dynamic> checks,
) {
  final session = PecFlySession.createSession(config, view: 'front');
  final rep = {'rep_id': 1, 'status': complete, 'rules': checks};
  return session.debugSnapshot(
    {'timestamp_sec': 2.0, 'valid': true, 'phase': 'PUSHING'},
    [rep],
    lastRep: rep,
  );
}

/// 与 runCycle 相同的推-收运动轨迹，但可控制主关键点置信度：
/// [baseConf] 为全程置信度，[dipConf] 在推起中段制造一段低置信度窗口。
List<Map<String, dynamic>> confidenceReplay({
  required double baseConf,
  double? dipConf,
  Map<String, dynamic>? repCounting,
}) {
  final config = chestConfig();
  if (repCounting != null) config['rules']['rep_counting'] = repCounting;
  final session = PecFlySession.createSession(config, view: 'front');
  final rows = <Map<String, dynamic>>[];
  for (var i = 0; i <= 280; i++) {
    final t = i * .02;
    final local = t - 1.6;
    final distance = local < 0
        ? 70.0
        : local < 1
        ? 70 + 150 * local
        : t < 3.2
        ? 220.0
        : math.max(70.0, 220 - (t - 3.2) * 100);
    final input = frame(i, distance, distance, angle: 100 + 78 * (distance - 70) / 150);
    final visible = (input['people'][0]['keypoints'] as Map)['visible'] as List;
    // 低置信度窗口避开两端端点，且短于 maximum_observation_gap_sec，保证周期仍完整。
    final conf = (dipConf != null && t >= 2.0 && t < 2.16) ? dipConf : baseConf;
    for (final idx in const [5, 6, 9, 10]) {
      visible[idx] = conf;
    }
    rows.add(session.update(input));
  }
  return rows;
}

void main() {
  test('severity 分级：代偿类 high、幅度节奏 medium、提示 low、未知默认 medium', () {
    expect(severityForErrorCode('shoulder_tilt'), ErrorSeverity.high);
    expect(severityForErrorCode('shoulder_shrug'), ErrorSeverity.high);
    expect(severityForErrorCode('elbow_flexion_compensation'), ErrorSeverity.high);
    expect(
      severityForErrorCode('shrug_ratio', metric: 'shoulder_elevation_over_torso'),
      ErrorSeverity.high,
    );
    for (final code in ['open_range', 'close_range', 'return_range', 'tempo', 'bilateral_sync']) {
      expect(severityForErrorCode(code), ErrorSeverity.medium, reason: code);
    }
    expect(severityForErrorCode('setup'), ErrorSeverity.low);
    // 向后兼容：旧调用方 / 未收录错误码一律默认 medium。
    expect(severityForErrorCode('some_legacy_code'), ErrorSeverity.medium);
    expect(ErrorSeverity.medium.name, 'medium');
  });

  test('错误事件携带 severity 字段，通用指标规则按指标语义分级', () {
    final config = actionConfig('seated_chest_press');
    (config['rules']['rules']['shrug_ratio'] as Map)['feedback_enabled'] = true;
    final result = snapshot(config, {
      'shoulder_tilt': {'result': 'FAIL', 'message': '双肩放平'},
      'tempo': {'result': 'FAIL', 'message': '节奏偏快'},
      'bilateral_sync': {'result': 'FAIL', 'message': '双手同步'},
      'shrug_ratio': {'result': 'FAIL', 'message': '沉肩放松'},
      'custom_legacy': {'result': 'FAIL', 'message': '自定义提示'},
    });
    final severities = {
      for (final e in (result['errors'] as List)) e['code']: e['severity'],
    };
    expect(severities['shoulder_tilt'], 'high');
    expect(severities['tempo'], 'medium');
    expect(severities['bilateral_sync'], 'medium');
    expect(severities['shrug_ratio'], 'high');
    expect(severities['custom_legacy'], 'medium');
  });

  test('severeErrorNoCount 默认关闭：含 high 级错误的完整重复仍计次', () {
    final results = runCycle(configuration: chestConfig(), shoulderError: 'tilt');
    final event = lastComplete(results);
    expect(event['rules']['shoulder_tilt']['result'], 'FAIL');
    expect(event['completed_reps'], 1);
    expect(event['rep_count_suppressed_reason'], isNull);
  });

  test('severeErrorNoCount 开启：high 级错误不计次，medium 级与干净重复照常计次', () {
    Map<String, dynamic> configured() {
      final c = chestConfig();
      c['rules']['rep_counting'] = {'severe_error_no_count': true};
      return c;
    }

    // 躯干侧倾（high）：事件仍完整产出，但不计次，并给出抑制原因。
    final bad = runCycle(configuration: configured(), shoulderError: 'tilt');
    final event = lastComplete(bad);
    expect(event['rules']['shoulder_tilt']['result'], 'FAIL');
    expect(event['completed_reps'], 0);
    expect(event['rep_count_suppressed_reason'], 'severe_error');
    expect(bad.last['completed_reps'], 0);

    // 双侧不同步（medium）：不受开关影响。
    final lagged = runCycle(configuration: configured(), lag: .4);
    expect(lastComplete(lagged)['rules']['bilateral_sync']['result'], 'FAIL');
    expect(lagged.last['completed_reps'], 1);

    // 无错误重复：照常计次。
    final clean = runCycle(configuration: configured());
    expect(clean.last['completed_reps'], 1);
    expect(lastComplete(clean)['rep_count_suppressed_reason'], isNull);
  });

  test('confidenceMin 默认 0.6：低置信度重复不计次，阈值可调且无数据不抑制', () {
    // 主关键点全程 0.62、推起中段 8 帧跌到 0：区间均值约 0.59 < 0.6。
    final low = confidenceReplay(baseConf: .62, dipConf: 0);
    final event = lastComplete(low);
    expect(event['rep_count_suppressed_reason'], 'low_confidence');
    expect(event['rep_mean_keypoint_confidence'] as double, lessThan(.6));
    expect(low.last['completed_reps'], 0);

    // 显式调低阈值后同一轨迹恢复计次。
    final relaxed = confidenceReplay(baseConf: .62, dipConf: 0, repCounting: {'confidence_min': .5});
    expect(relaxed.last['completed_reps'], 1);
    expect(lastComplete(relaxed)['rep_count_suppressed_reason'], isNull);

    // 0 表示关闭置信度闸门。
    final off = confidenceReplay(baseConf: .62, dipConf: 0, repCounting: {'confidence_min': 0});
    expect(off.last['completed_reps'], 1);

    // 满置信度轨迹默认计次，且事件透出区间平均置信度。
    final full = confidenceReplay(baseConf: 1);
    expect(full.last['completed_reps'], 1);
    expect(lastComplete(full)['rep_mean_keypoint_confidence'] as double, closeTo(1, 1e-9));
  });

  test('rep_counting 配置校验：越界 / 非法类型拒绝，缺省保持旧行为', () {
    for (final bad in [1.5, -0.1, 'x']) {
      final c = chestConfig();
      c['rules']['rep_counting'] = {'confidence_min': bad};
      expect(() => PecFlySession.validateConfig(c), throwsArgumentError, reason: '$bad');
    }
    final c = chestConfig();
    c['rules']['rep_counting'] = {'severe_error_no_count': 'yes'};
    expect(() => PecFlySession.validateConfig(c), throwsArgumentError);
    // 不传 rep_counting 的旧配置照常创建会话。
    expect(() => PecFlySession.createSession(chestConfig(), view: 'front'), returnsNormally);
  });

  test('错误-关节映射：内置规则、通用指标回退与外部覆盖', () {
    expect(
      jointsForError('shoulder_tilt'),
      containsAll(['left_shoulder', 'right_shoulder', 'left_hip', 'right_hip']),
    );
    expect(jointsForError('close_range'), ['left_wrist', 'right_wrist']);
    expect(jointsForError('elbow_flexion_compensation'), contains('left_elbow'));
    // 通用 metric_threshold 规则按指标名回退查询。
    expect(
      jointsForError('shrug_ratio', metric: 'shoulder_elevation_over_torso'),
      containsAll(['left_shoulder', 'left_hip']),
    );
    expect(errorJointMap['arm_straightness'], contains('left_elbow'));
    // 外部覆盖优先（后续来自后端 config/rules）。
    expect(
      jointsForError('shoulder_tilt', overrides: {'shoulder_tilt': ['nose']}),
      ['nose'],
    );
    expect(
      jointsForError('shrug_ratio', metric: 'shoulder_elevation_over_torso', overrides: {
        'shoulder_elevation_over_torso': ['left_ear'],
      }),
      ['left_ear'],
    );
    // 未收录且无覆盖：返回空列表，不臆造关节。
    expect(jointsForError('totally_unknown'), isEmpty);
  });
}