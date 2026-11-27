# pec_fly_sdk — 输入 / 输出数据协议

所有数据以 JSON 兼容的 map 跨越接口。本文钉死移动端适配层、UI、教练、语音所依赖的契约。当前结果形状
除明确记录的功能更新外沿用出厂基线（历史回放见 `REPLAY_REPORT.md`）。传统push_extension退休后，专用row.extension_angles_deg及默认规则结果中的push_extension条目不再输出；推胸row.close_range_ready为false，其他输出和计数不因此改变。蝴蝶机打开角度字段及共用几何保留。

## 输入：一帧（`update` 的参数）

```jsonc
{
  "frame_index": 42,            // int ≥ 0；分析输入帧序号（不是传感器序列号）
  "timestamp_sec": 1.4,         // double；相对本组首帧的采集时间；有限且严格递增
  "image_shape": [720, 1280],   // [高, 宽]，正立分析图像像素
  "people": [                   // 0 或 1 个——适配层选定的那一个训练者
    {
      "track_id": 1,
      "confidence": 0.99,       // 人体置信度 0..1
      "box": {"x1":250,"y1":200,"x2":1030,"y2":700},
      "keypoints": {            // COCO-17 顺序，见下
        "x": [ ... 17 ... ],    // 像素，原点左上，x 向右
        "y": [ ... 17 ... ],    // 像素，y 向下
        "visible": [ ... 17 ... ] // 每点置信度 0..1（不当作正确性概率）
      }
    }
  ]
}
```

### 约定
- **坐标系**：正立分析图像像素，原点左上，x→右，y→下，不镜像。旋转/镜像必须由适配层在调用 SDK 前解决。
  COCO 解剖学左右。
- **COCO-17 顺序**：nose、left_eye、right_eye、left_ear、right_ear、left_shoulder(5)、
  right_shoulder(6)、left_elbow(7)、right_elbow(8)、left_wrist(9)、right_wrist(10)、left_hip(11)、
  right_hip(12)、left_knee、right_knee、left_ankle、right_ankle。
- **缺失人物**：`people: []`。**缺失/低置信度关键点**：保留该项但 `visible` 给低值；各规则按自身
  `confidence_min` 门控。
- **协议错误 vs 观测不足**：`timestamp_sec` 非有限或非递增抛 `ArgumentError`（协议错误）。遮挡、低置信度、
  预热、缺失人物**不是**错误——它们产生 `row.valid == false` 并带 `reason`。
- 重复/倒退时间戳抛异常。超过 `max_gap_sec`（默认 0.25s）的长间隔会把被打断的循环自动以
  `observation_gap` 结束并重置该片段；本组继续。

## 输出：逐帧结果（`update` 返回值）

顶层键：`row`、`events`、`completed_reps`、`normalization`、`open_reference`、`baseline_reference_ids`、
`active_rules`、`errors`、`successes`。

### `row` — 当前帧特征快照（是状态，不是事件）
部分字段（完整列表与基线一致、稳定）：
- 核心：`frame_index`、`timestamp_sec`、`track_id`、`valid`、`reason`、`phase`
  （`SEEK`/`OPENING`/`CLOSING`/`UNKNOWN`）、`seen`、`good`。
- 归一化：`scale_status`（`ESTIMATING`/`UNSTABLE`/`LOCKED`）、`body_scale_px`、`scale_samples`、
  `normalization_mode`、`amplitude_thresholds_ready`、`open_range_ready`、`close_range_ready`、
  `observation_view`。
- 进度/几何：`D_raw`、`D_filtered`、`q`、`q_left`、`q_right`、`opening_pose`、
  `opening_angles_deg`（按侧，角度指标用）。
- 参照：`open_reference_captured`、`open_reference_frame`、`open_reference_source`、
  `open_reference_scope`、`automatic_reference_status`。
- 各规则实时字段：`shoulder_tilt_*`（角度、方向、进度、结果、原因、setup 提示）、
  `elbow_height_open_*`（按侧 d/方向/结果、消息）、`elbow_angle_*`、`elbow_compensation_*`、
  `elbow_flexion_progress`、`elbow_height_geometry`。

### `events` — 新产生的动作次数事件（不是逐帧状态）
每个事件有稳定的 `rep_id`、一个 `status`
（`complete_reversal_confirmed`、`complete_settled_return`、`observation_gap`、`right_censored`、
`phase_in_progress`、`left_censored`）、端点 `start`/`open`/`close`/`end`、指标
（`q_open`、`q_close`、`normalized_gap_open/close`、`opening_angle_deg` 等）、`observation_coverage`，
以及 `rules`——各规则判定 map。

### `active_rules` — 当前次规则快照（供显示/教练）
每条启用规则：`result`、`reason`、`value`、`metric`、`unit`、`threshold`、`message`、`direction`、
`interval_result`（只含该规则填充的键）。`close_range` 通过时带通过文案。

### `errors` / `successes` — 去重后的反馈事件（供语音）
`errors`：`{code, side, phase, message, repId, emittedAtSec, evidenceTimeSec, eventId}`。`eventId`
稳定，移动端据此去重——每帧 FAIL 不会变成一次新语音事件。`successes`：
`{code: 'close_range_pass', repId, eventId, message}`。SDK 输出判定事实；最终文案与优先级由移动端负责。

## 结果状态（每种判定如何表示）
- **通过** — `result: "PASS"`。
- **错误** — `result: "FAIL"`，带 `message`，必要时带 `direction`。
- **证据不足 / 无法评价** — `result: "UNKNOWN"`，带具体 `reason`
  （如 `insufficient_opening_angle_observation`、`incomplete_opening_angle_window`、
  `insufficient_observation_coverage`、`near_threshold_tolerance`）。
- **不在评价范围 / 规则未启用** — `result: "DISABLED"`，或 `reason:
  "unsupported_or_unconfirmed_view"` / `outside_active_motion`。

窗口外或观测不足的帧**绝不**报成 PASS。

## `finish` 返回
`{ event, completed_reps, normalization }`——`event` 是对进行中尝试的最终（可能为空）事件汇总；流边界
绝不被当作确认端点。


## 耸肩扩展

详见 [耸肩规则与新增动作规范](SHOULDER_SHRUG.md)。支持 `phase_windows` 与 `full_rep`；默认夹胸合拢、展开均为 30%～70%，左右 1.5 px 触发、0.5 px 恢复，持续时间均为 0.12 秒。像素阈值不能直接跨分辨率复用。

## 统一投影周期

投影动作使用return_effort_return，row.phase取action.motion_feature.phase_labels；内置推胸输出PUSHING/RETURNING。D_raw/D_filtered为左右平均有符号轴投影/B0，q/q_left/q_right为各自标定进度，发力时增加。原蝴蝶机D字段和阶段含义保留。open/close仍是回位/发力端的兼容字段，push/retracted别名保留；用rep_cycle解释周期语义，completed_reps只在完整回位确认后增加。参数及接入见[ADDING_ACTIONS.md](ADDING_ACTIONS.md)。
