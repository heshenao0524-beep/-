# 回放报告 — 行为等价（新 SDK vs 基线）

## 方法
行为保持型重构以**回放对拍**验证：同一组录制的帧序列分别跑过 SDK 并与金样本逐字段比较，浮点容差
`abs 1e-8 / rel 1e-9`，bool/字符串/null/结构要求精确一致。唯一被容忍的差异是新增的附加键 `successes`
（冻结金样本中没有）。

### Oracle 选择（重要）
经核实，committed 的 `validation/reference/pec_fly.py` 以及 `*.python.jsonl` / `*.dart.jsonl` 为
**陈旧版本**——与出厂基线源码不对应（已验证：基线 Dart 与两者都有偏差；例如尺度窗口淘汰的
`len > minimum_samples` 门，以及打开指标是较新的 `shoulder_elbow_open_angle_deg` 而非这些语料所用的旧
`opening_shortfall_ratio`）。因此 **oracle 取交付 Dart 评价器本身**（已由 SHA-256 核实与基线 APK 源码
逐字节相同，且可运行）。此处使用的金样本由该交付 Dart 自建。

## 语料（11 个线上指标场景）
线上 150° 角度场景（本任务按单测几何、用当前配置新造）：`angle_normal`、`angle_open_fail_both`、
`angle_open_fail_one`、`angle_shoulder_tilt`、`angle_low_fps`、`angle_sparse_5fps`、`angle_gap_restart`、
`angle_scale_change`、`angle_closing_elbow`、`angle_never_move`、`angle_prep_motion`。

这些覆盖：切分阶段转换、计数与截断、参照/标定状态、各规则结果与原因、侧别、证据/输出时刻、数值指标、
提前反馈、间隔/重启、尺度突变、稀疏采样，以及线上打开角路径。

## 结果
```
ALL_MATCH = true
场景数 = 11
记录数 = 2405
比较字段 = 484,025
overall_max_delta = 0.0
```
每个比较字段都与基线一致（最大绝对数值差 0.0）。复现：`_parity/verify_typed.py`（驱动
`packages/pec_fly_sdk/tool/replay.dart`，即公开的 `PecFlySession`）。

## 不再回放的 9 个旧指标场景
基线仓库自带的 9 个录制场景（`low_fps`、`manual_reference`、`missing_and_restart`、`opening_height_live`、
`real_reference`、`right_censored`、`sparse_15fps`、`synthetic_full`、`unknown_view`）的配置里，打开不足规则用的是
已废弃的 `opening_shortfall_ratio` 指标。线上版本（及本 SDK）使用 `shoulder_elbow_open_angle_deg`，基线 App 的
`FitnessAction.load` 同样会拒绝旧指标。所以 SDK 在 `createSession` 时对旧指标抛 `ArgumentError`，这 9 个场景
不再能被回放。

核对结果：对这 8 个仍能被旧路径解析的场景，类型化实现与基线的全部差异都落在 `open_range` /
`opening_shortfall_ratio` 相关字段上，计数、阶段、其余规则的状态均无差异（`unknown_view` 在去掉该指标独有的
`opening_angles_deg` 行字段后为 0 差异）。这是一个删除功能的取舍，不是行为保持，已单独列出。

## 新旧行为差异
线上指标范围内未引入差异。回放过程中发现并按交付 Dart 对齐的、与陈旧 Python 参考不一致之处：
尺度窗口淘汰门（`len > minimum_samples`）、tempo 的 `>` 与 `equal_is_pass=false` 判定、`_reset` 无条件清空
上一次动作结果、端点持有生成时刻的行快照。这些在回放不一致时才暴露，已写入对应代码注释。

## 回放不能证明什么
回放证明的是"相同选定关键点上的规则一致性"。它**不**证明模型准确率、动作标签准确率或真人纠错效果
（见 `LIMITATIONS.md`）。历史数据只支持一致性回归，不构成独立的商用效果验证。
