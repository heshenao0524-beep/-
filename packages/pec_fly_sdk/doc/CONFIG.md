# 配置与迁移

## Schema
蝴蝶机配置是 `assets/fitness/` 下已提交的三件套：
- `actions/pec_fly_handle.json`——动作 id、名称、支持机位、feature_extractor、rep_segmenter、
  rules_file、default_profile、验证状态/范围。
- `profiles/pec_fly/front_session_scale.json`——标定：质量门控、滤波、几何、端点、侧别进度、归一化参照。
- `rules/pec_fly_handle.rules.json`——各规则 指标/运算符/阈值/窗口/门控/启用开关。

`schema_version` 沿用 **"1.0"**（与基线一致，不变）。SDK 在既有 schema 之上增加校验，不升级版本号。

## SDK 校验什么（并拒绝什么）
在 `createSession` 时，SDK/加载器检查——失败即抛异常，绝不悄悄用默认值：
- 动作 id 受支持，且标定与规则一致；
- 重复周期受支持；
- 滤波类型受支持；
- 单位水平轴、正的肩宽/跨度；
- tempo 相位估计边界；肩倾斜投票/置信度边界；肘高阈值与进度窗口；弯肘代偿相位/阈值配置；实时端点确认
  设置；
- 角度指标下：合法的肩肘展开角设置（阈值 ∈ (0,180]、上界 180、窗口 0.10s、样本/覆盖/跨度门控为正）。
- 不支持的指标 / 规则 / 版本 → SDK 入口明确抛出 `ConfigError`（`ArgumentError` 子类）；App 资产路径等加载格式错误另行报告。

### `sdkCompatibility`（新增）
可选 `action.sdkCompatibility` 采用精确版本字符串，提供时须等于 `PecFlySession.sdkVersion`（当前为 `0.1.0`）；不支持版本范围。缺省配置仍按 schema 与已实现能力校验。

`PecFlySession.validateConfig(config)` 与 `createSession` 共用 `PecFlyConfig.fromSession`，执行完整配置解析与既有数值检查。动作/标定 schema 必须为 `1.0`；旧规则文件未提供 schema 时继续接受，显式提供则须为 `1.0`。未知启用规则、指标、错误比较符和不一致的节奏定义在创建前抛 `ConfigError`（`ArgumentError` 的子类）。禁用占位规则可保留，但 enabled 必须为布尔值。Flutter 加载器复用同一入口。

展开角比较符固定为 `>=`，合拢指标为 `<=`；节奏的 `>`/`>=` 须与 `equal_is_pass` 一致，且必须排除停顿。阈值可在既有数值约束内调整，不能仅修改比较符而改变未实现的计算语义。

## 每组配置快照
会话在 `createSession` 时递归复制并冻结配置 Map/List，拒绝非有限数值及非 JSON 对象。外部修改不影响已有会话，reset 重用相同已解析配置；用更新后的配置创建新会话时才使用新阈值。

## 外部规则文件覆盖（方案 A）

首次需要安装包含本功能的 APK，此后更新阈值只替换规则文件并开始新一组，无需重装。
加载仍由 `lib/fitness/fitness_action.dart` 负责，SDK 不读取磁盘。

覆盖文件的完整位置：

```text
<getApplicationDocumentsDirectory()>/fitness_overrides/pec_fly_handle.rules.json
```

Android 当前包名为 `com.example.flutter_lina`，该目录通常对应：

```text
/data/user/0/com.example.flutter_lina/app_flutter/fitness_overrides/pec_fly_handle.rules.json
```

这是应用私有目录，不是手机“下载”目录。程序只探测文件，不自动创建 `fitness_overrides`。
只允许覆盖内置动作目录已登记且路径为 `assets/fitness/rules/<id>.rules.json` 的规则文件；动作目录、动作定义和标定仍使用内置资源，原路径越界校验保留。
文件必须是完整 rules JSON（包含 `exercise` 和 `rules`），不能只放修改字段或数值。
例如修改 `rules.open_range.threshold` 为 `160.0`，再保存完整文件。

加载顺序：

1. 尝试读取覆盖文件；不存在、不可读、解析失败或不是 JSON 对象时使用内置规则。
2. 覆盖配置与内置配置都调用同一个 `PecFlySession.validateConfig()`。
3. 覆盖内容虽然解析成功，但 SDK 校验失败时，重新加载完整内置配置（`assetOnly: true`）；内置配置本身错误仍向调用方报告。
4. 未使用内存试验参数时，“开始新一组”会重新调用 `FitnessAction.load()`，无需退出 App。正在进行的本组不更改阈值。
5. 删除覆盖文件后，下一组恢复 APK 内置规则；本地保留的有效文件可离线使用。

开发设备可使用以下 Python 命令通过 ADB 写入调试 APK 的私有目录；先连接设备并允许 USB 调试。
命令通过临时文件完成写入后再替换，执行成功后在 App 结束当前组并“开始新一组”。此代码是操作示例，无需保存为项目脚本。

```python
from pathlib import Path
import subprocess

rules = Path(r"D:\Keep\work\1\fullter_-li-na\assets\fitness\rules\pec_fly_handle.rules.json")
subprocess.run([
    "adb", "shell", "-T",
    "run-as com.example.flutter_lina sh -c '"
    "mkdir -p app_flutter/fitness_overrides && "
    "cat > app_flutter/fitness_overrides/pec_fly_handle.rules.json.tmp && "
    "mv app_flutter/fitness_overrides/pec_fly_handle.rules.json.tmp "
    "app_flutter/fitness_overrides/pec_fly_handle.rules.json'",
], input=rules.read_bytes(), check=True)
```

`run-as` 适用于 debuggable APK；普通 release APK 不允许该命令写入私有目录。
release 中的覆盖读取同样有效，但文件须由有权访问该目录的部署渠道写入；本次按图片方案未增加文件选择导入或远程下载。
不能直接用 `adb push` 向普通 release APK 的私有目录写文件。
可选的 manifest/SHA-256 清单未启用；文件的解析、路径和 SDK 参数校验始终执行。

## 应用内现场调参（方案 C，历史阈值功能）

仅 debug 构建的动作评价页面右上角显示调参按钮（滑杆图标），profile/release 不显示。
面板提供打开角度、合拢中心/容差、节奏允许短缺、肩倾斜两档角度/持续时间，以及耸肩左右触发/恢复和持续时间。
只展示当前配置实际启用规则的数值字段；禁用或缺失的规则不展示、不自动启用。通用规则的阈值/恢复值为无量纲比例，持续时间为秒，不误标成角度或像素；试验项明确标注“未标定/仅观察”，调参不会打开feedback_enabled。

- 编辑基于 rules 的深拷贝；取消不会修改当前配置或会话。
- “应用并重启评价”先调用同一 SDK 校验；失败保留当前会话并显示原因。
- 校验通过后复用 `_stop()` 与 `_start()`，结束旧组、重新创建 worker/session，并重新采集参照。
- 原本正在评价且画面只有一人时自动重新开始；其他情况保留试验参数，选定训练者后点击“开始新一组”。
- 试验参数保留在当前页面内存中，后续新一组继续试验；重新选择动作、退出页面或重启 App 后恢复文件/内置加载。
- “导出规则 JSON”复用现有系统分享能力导出完整 `pec_fly_handle.rules.json`；导出先校验，不自动应用、不写入覆盖目录。
- 试值确认后，把导出的完整 JSON 写入方案 A 的位置，即成为后续会话使用的配置。

集成沿用 SDK 指标公式、相位切分和接口；App 使用 share_plus 分享规则与训练日志。
训练日志中的 session.config 继续保存本组实际使用的完整配置，便于核对阈值和回放。

集成回归用例位于 test/fitness/fitness_action_test.dart 和 test/counter/fitness_tuning_test.dart，覆盖规则加载、回退、取消、校验拒绝、导出与 worker 重启。
真机私有目录写入、系统分享面板与实际相机推理需要在连接的 Android 设备上验证。

## 本机路径元数据字段
profile/rules 里带有指向原始作者机器的 Windows 绝对路径（`source_csv`、`validation_report`、
`reference_measurements` 等）。这些是**可选溯源元数据**；SDK 计算时忽略它们。保留或删除均安全。

## 原抽取版本迁移（历史）
原抽取版本交付无需格式迁移——SDK 原样消费既有的 1.0 配置。`migration/MIGRATION.md` 作为占位，当前描述为
**空操作**：没有更旧的磁盘格式需要转换。若未来升级 schema，再提供迁移工具并保持已确认的规则语义；不要长期
保留多层旧格式兼容逻辑。


## 耸肩扩展

详见 [耸肩规则与新增动作规范](SHOULDER_SHRUG.md)。支持 `phase_windows` 与 `full_rep`；默认夹胸合拢、展开均为 30%～70%，左右 1.5 px 触发、0.5 px 恢复，持续时间均为 0.12 秒。像素阈值不能直接跨分辨率复用。

坐姿/上斜新默认启停、完整推出不同步口径和全周期肩部评价，见 [统一周期与新增动作规范](ADDING_ACTIONS.md)。传统push_extension及175°专用阈值已移除，不再作为配置或调参项。

## 统一周期配置更新

四个内置动作的周期数值现在位于规则文件顶层cycle_counting，动作特征位于action，机位参照位于profile。含cycle_counting时它是周期参数唯一来源，原realtime_feedback只保留启用和说明。完整字段和单位见[接入规范](ADDING_ACTIONS.md)。合法旧投影rules覆盖仍完整替换规则（可启用未退休旧规则且不含新规则），不会被自动升级或重写；只有校验失败的覆盖才回退内置规则，action/profile始终为内置版本。

SDK不读取文件；调用方可以传入新投影动作三件套。App仍加载内置动作目录/定义/profile，只支持规则数值的外部覆盖。更新周期参数后下一组创建新会话生效，正在进行的组与reset继续使用冻结快照。

## 通用比例规则（metric_threshold）

已有五指标：arm_straightness（肩腕距离/上臂与前臂长度之和）、wrist_rise_over_torso（腕高/躯干长度）、elbow_rise_over_torso（肘高/躯干长度）、wrist_gap_over_shoulder_width（双腕距离/肩宽）、shoulder_elevation_over_torso（肩髋竖直距离/躯干长度）。腕/肘高于肩为正；缺点或尺度未锁定返回缺失，不以0代替。无量纲不意味着跨机位不变或已经标定。

- type=metric_threshold，enabled为计算开关；feedback_enabled默认为false，关闭时结果仍进入active_rules/日志，但不生成对应的实时 errors。动作级反馈开启时，已完成动作中最终判为 FAIL 的观察项也进入 completed_rep_corrections，供界面事后显示；这不会开启实时提示或语音。
- 通用规则ID不能复用传统保留名：bilateral_sync、open_range、close_range、return_range、tempo、shoulder_tilt、shoulder_shrug、elbow_height_open、elbow_flexion_compensation，即使enabled=false也会抛ConfigError。已退休的push_extension仅允许enabled=false旧占位，不解析或执行其遗留字段。
- metric必须是上述已实现指标；phase为effort、return或full_rep；aggregate为max、min、phase_median或duration_over。phase_median是整个选定阶段的中位数，不是端点窗口；endpoint_median不接受。
- operator为>=、<=、>、<，描述通过条件；threshold为有限数值，不统一限制在[0,1]。sides支持any_fail或both_required，supported_views为非空且不重复的机位列表，confidence_min在[0,1]。
- evidence含min_samples（默认5）、min_coverage（默认.8）、max_interval_sec（默认.1秒）。指标有效样本须满足数量、覆盖和连续性；即使其他点仍可见，指标自身缺失造成的有效样本断档也返回UNKNOWN，但duration_over按下述方式重置持续计时。
- duration_over额外需要recovery及正的min_duration_sec；恢复值须在threshold的通过侧（<或<=规则恢复值更小，>或>=规则更大）。比较符描述通过条件，因此相等值在<或>规则中计入超限，在<=或>=规则中不计入超限。有效样本断档超过max_interval_sec会重置持续计时和锁存，不跨断档累计；数量和覆盖要求仍适用，断档前已确认的FAIL仍保留。可用baseline=setup_median扣准备期基线；其他聚合不接受这三个字段。未完成周期不能因尚未持续超限而PASS，证据已确认的FAIL仍保留。
- 可选view_offset为已支持机位的阈值修正（threshold加该值）；这不是自动机位识别。unknown保持未确认，不能用front代替。

坐姿的push_short、elbow_rise、shrug_ratio默认计算但静默；上斜的push_short、shrug_ratio和回程过快（tempo）仅观察，不再包含elbow_rise。App加载上斜旧规则覆盖时忽略elbow_rise，不改写原文件。阈值以动作规则JSON或有效覆盖为准。传统return_range条目即使禁用也须保留，push_extension已从三种推胸内置配置删除。任何enabled=true的同名旧规则（即使声明为metric_threshold）在创建会话前抛ConfigError，App沿用既有内置回退，不改写文件；enabled=false旧占位仅作为未知禁用条目保留DISABLED，不执行。其他合法旧覆盖仍完整替换，不自动补新规则。通用指标调参提供有效规则的threshold、recovery、min_duration_sec，不新增反馈开关或自动校准。
