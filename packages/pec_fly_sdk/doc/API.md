# pec_fly_sdk — 公开 API 与生命周期

用于蝴蝶机夹胸及坐姿/平板/上斜推胸的纯 Dart 逐帧因果评价 SDK。不依赖 Flutter、相机、网络、文件系统、模型
权重、音频或全局可变状态。相同的配置和帧序列产生相同的结果。

## 公开接口

对外只导出一个类型 `PecFlySession`。其中 `debugOpeningAngleAt`、`debugSnapshot` 两个方法**仅供测试**，不属于生产契约。

```dart
import 'package:pec_fly_sdk/pec_fly_sdk.dart';

final session = PecFlySession.createSession(config, view: 'front');
final result  = session.update(frame);   // 每一帧
final summary = session.finish('right_censored');
session.reset();                          // 用同一份冻结配置开始新的一组
```

### `PecFlySession.createSession(Map<String,dynamic> config, {String view = 'unknown'})`

创建一个已配置的会话。`config` 为解析后的三件套：

```dart
{ 'action': <actions/pec_fly_handle.json>,
  'profile': <profiles/pec_fly/front_session_scale.json>,
  'rules':  <rules/pec_fly_handle.rules.json> }
```

这三份 JSON 由移动端适配层从资产读取（SDK 不读文件系统）。`view` 是已确认的机位；unknown保持未确认，相关规则返回 `UNKNOWN`，不替换成front。投影动作的显式view若不在action.supported_views中则拒绝创建；允许的机位不代表已完成该机位标定。

遇到配置问题会抛异常——这些问题被明确报告，绝不悄悄转成"无法评价"：
- `ArgumentError`——动作不支持/不匹配、重复周期不支持、tempo / 肩倾斜 / 肘高 / 弯肘代偿 / 实时反馈
  参数非法、标定轴非单位向量、宽度/跨度非正，或（角度指标下）肩肘展开角设置非法。
- `ConfigError`（`ArgumentError` 子类）——SDK 入口不支持的 schema、特征/切分标识、规则/指标/比较符或不一致的节奏定义。`validateConfig` 执行与创建会话相同的解析和检查。

配置在创建时递归复制为只读 Map/List。一组训练固定使用这组阈值，外部改动不影响已有会话及其 reset；更新阈值后创建新会话生效。

### `Map<String,dynamic> update(Map<String,dynamic> frame)`

评价一帧并返回结构化逐帧结果（见 `PROTOCOL.md`）。`frame`：

```dart
{ 'frame_index': int,          // 分析输入帧序号（不是传感器序列号）
  'timestamp_sec': double,     // 相对本组首帧的采集时间；有限且严格递增
  'image_shape': [h, w],       // 正立分析图像像素
  'people': [ { 'track_id', 'confidence', 'box', 'keypoints' } ] }  // 0 或 1 个已选训练者
```

遇到**协议**错误（`timestamp_sec` 非有限或非严格递增）抛 `ArgumentError`。普通的观测不足（遮挡、低
置信度、预热）是结果里的一种状态（`row.valid == false` 并带 `reason`），不是异常。

### `Map<String,dynamic> captureReference()`

若尚未捕获，则冻结一个可观测的打开姿态作为本组的固定参照。返回捕获证据或拒绝原因。通常由自动捕获处理。

### `Map<String,dynamic> finish(String reason)`

结束一次未完成的尝试（`'right_censored'`、`'observation_gap'`、`'target_lost'` 等）。流边界绝不被当作
确认端点。返回最终事件（可能为空事件）加 `completed_reps` 与 `normalization`。

### `void reset()`

丢弃全部进行中的状态，用同一份冻结配置重建。用于换人、换动作或显式重新开始。阈值不变。

## 生命周期与非法调用处理

```
createSession ──▶ update* ──▶ finish ──▶（可选）reset ──▶ update* ...
```

- 没有会话对象就无法 `update`（createSession 之前不存在）。
- 乱序/缺帧：SDK 不要求 `frame_index` 连续，但一组内 `timestamp_sec` 必须有限且严格递增；超过配置
  `max_gap_sec`（默认 0.25s）的长间隔会把被打断的循环自动以 `observation_gap` 结束并重置该片段（本组
  继续，重新捕获参照后恢复计数）。
- 重复或倒退的时间戳抛 `ArgumentError`——调用方不得重放同一帧。
- `finish` 可随时调用；`finish` 之后再 `update` 会继续同一组（除非调用了 `reset`）——评价器把 `finish`
  视为对进行中尝试的汇总，而非关闭会话对象。

## 可复现与隔离

- 不读系统时钟；运动结果只用传入的采集时间戳。
- 多个会话相互独立——不共享任何全局状态。
- 后台 worker 的创建、线程与生命周期由移动端适配层负责；SDK 核心按约定是同步、单线程的。

## 实现说明

评价核心是强类型原生 Dart：`PecFlySession` → `TypedFitnessSession`（结果序列化为兼容 Map）→
`TypedPecFlyEvaluator`（唯一的状态维护者）。配置由 `PecFlyConfig.fromSession` 冻结并校验后交给既有解析器，reset 复用已解析配置。公开结果仍为 JSON 兼容 Map。

不支持的配置会在 `createSession` 时以 `ArgumentError` 明确拒绝，例如旧的 `opening_shortfall_ratio` 打开指标。

通用metric_threshold复用现有active_rules、events与completed_reps协议，不增加第二套计数。反馈关闭时保留规则结果，不生成对应errors；调用方不能把active_rules中的静默FAIL自行升级成确定纠错。当前帧字段与冻结端点快照仍使用各自数据源。配置与证据语义见[CONFIG.md](CONFIG.md)。

传统push_extension已退休：启用的旧配置明确拒绝（ConfigError），无自动改名为push_short。专用row.extension_angles_deg不再输出，推胸row.close_range_ready保留为false；其他公开入口和计数口径不变。蝴蝶机opening_angles_deg及共用几何保留。
