// 动作错误分级与错误-关节映射。
//
// 分级依据现有规则语义（不新增规则）：
//   - high：安全相关 / 严重代偿。本引擎现有的代偿类规则为躯干侧倾（shoulder_tilt）、
//     耸肩代偿（shoulder_shrug 及同语义的 shoulder_elevation_over_torso 通用指标）、
//     肘部屈曲借力代偿（elbow_flexion_compensation）。
//   - medium：一般幅度 / 节奏问题（open_range / close_range / return_range / tempo /
//     bilateral_sync，以及幅度类通用 metric_threshold 规则）。未知错误码一律默认 medium，
//     保证旧调用方 / 旧配置向后兼容。
//   - low：轻微提示（如 setup 坐姿准备提示）。
//
// 关节映射使用 COCO-17 关键点命名，供复盘回放高亮错误关节；支持外部覆盖
// （后续可来自后端 config/rules），覆盖优先于内置映射。

/// 错误严重度分级。序列化时使用 [name]（'high' / 'medium' / 'low'）。
enum ErrorSeverity { high, medium, low }

/// 按错误码（规则 ID）查询严重度；[metric] 为该规则的指标名，用于通用
/// metric_threshold 规则按指标语义分级。未收录的错误码默认 [ErrorSeverity.medium]。
ErrorSeverity severityForErrorCode(String code, {String? metric}) {
  // 通用指标规则的错误码是业务自定义名称，按指标语义判定：
  // 肩抬升比例即耸肩代偿，与内置 shoulder_shrug 同语义。
  if (metric == 'shoulder_elevation_over_torso') return ErrorSeverity.high;
  return switch (code) {
    // 代偿类：躯干侧倾 / 耸肩 / 肘部屈曲借力，涉及动作安全，标 high。
    'shoulder_tilt' || 'shoulder_shrug' || 'elbow_flexion_compensation' => ErrorSeverity.high,
    // 轻微提示：坐姿准备等一次性引导。
    'setup' => ErrorSeverity.low,
    // 幅度 / 节奏 / 同步及其余未知错误：默认 medium（向后兼容）。
    _ => ErrorSeverity.medium,
  };
}

const _shoulders = ['left_shoulder', 'right_shoulder'];
const _elbows = ['left_elbow', 'right_elbow'];
const _wrists = ['left_wrist', 'right_wrist'];
const _hips = ['left_hip', 'right_hip'];
const _ears = ['left_ear', 'right_ear'];

/// 内置错误-关节映射：键为规则 ID（前段）或通用指标名（后段），值为该规则
/// 实际参与测量的 COCO-17 关键点。依据各规则的几何定义整理，未编造新规则。
const Map<String, List<String>> errorJointMap = {
  // 开合幅度：肩-肘-腕开角 / 腕间距。
  'open_range': [..._shoulders, ..._elbows, ..._wrists],
  'return_range': [..._shoulders, ..._elbows, ..._wrists],
  'close_range': [..._wrists],
  // 节奏与双侧同步：腕部投影运动。
  'tempo': [..._wrists],
  'bilateral_sync': [..._wrists],
  // 躯干侧倾：双肩相对髋中心的连线。
  'shoulder_tilt': [..._shoulders, ..._hips],
  // 耸肩代偿：肩相对髋的抬升，耳-肩间距为证据。
  'shoulder_shrug': [..._shoulders, ..._hips, ..._ears],
  // 肘高度：肘相对肩线的法向偏移。
  'elbow_height_open': [..._shoulders, ..._elbows],
  // 肘屈曲代偿：肩-肘-腕夹角变化。
  'elbow_flexion_compensation': [..._shoulders, ..._elbows, ..._wrists],
  // 坐姿准备提示：肩髋对位。
  'setup': [..._shoulders, ..._hips],
  // 通用 metric_threshold 指标（按指标名查询）。
  'arm_straightness': [..._shoulders, ..._elbows, ..._wrists],
  'wrist_rise_over_torso': [..._shoulders, ..._wrists, ..._hips],
  'elbow_rise_over_torso': [..._shoulders, ..._elbows, ..._hips],
  'wrist_gap_over_shoulder_width': [..._shoulders, ..._wrists],
  'upper_arm_over_shoulder_width': [..._shoulders, ..._elbows],
  'shoulder_elevation_over_torso': [..._shoulders, ..._hips],
};

/// 按错误码查询关联关节；通用 metric_threshold 规则可传 [metric] 按指标名回退查询。
/// [overrides] 为外部覆盖映射（错误码或指标名 -> 关节列表），命中时优先返回；
/// 未收录且无覆盖时返回空列表（不臆造关节）。
List<String> jointsForError(
  String code, {
  String? metric,
  Map<String, List<String>>? overrides,
}) {
  final override = overrides?[code];
  if (override != null) return List.unmodifiable(override);
  final builtin = errorJointMap[code];
  if (builtin != null) return builtin;
  if (metric != null) {
    final metricOverride = overrides?[metric];
    if (metricOverride != null) return List.unmodifiable(metricOverride);
    final metricJoints = errorJointMap[metric];
    if (metricJoints != null) return metricJoints;
  }
  return const [];
}