# 算法 SDK 增量迁移设计（待确认）

> 历史迁移设计：其后用户已批准彻底移除push_extension，当前行为以[退休规则设计](2026-11-11-remove-push-extension.md)为准；下文保留当时审批与验证背景，不再要求该规则占位或兼容其启用配置。

初版：2026-11-10；修订：2026-11-11。状态：用户已要求按截图修订后迁移；设计据此批准进入正式计划阶段，业务代码尚未修改。

设计可实施性独立审阅已完成，未发现需要补充的重要问题。提交设计前再次核对对比清单中的 91 个现存文件，内容校验值均未变化；目标 HEAD、未提交文件清单及训练页校验值与下述基线一致。

## 1. 目标、边界与方案

来源只读目录：`D:/Keep/work/pec-fly-sdk0.1-chest-press/`。

目标项目：`D:/Keep/work/1/fullter_-li-na/`。

目标是把来源**当前**的通用指标/规则能力及必要接入更新迁入已有 SDK，不重复集成、不复制来源 App。

比较的方案：

| 方案                         | 结果与取舍                                                            |
| -------------------------- | ---------------------------------------------------------------- |
| 整包覆盖 SDK、配置和页面             | 不采用；不符合用户约束，会损失目标测试路径适配，并威胁目标业务页面和未提交的选人修正                       |
| 只加 metrics/metric_rule 两文件 | 不完整；缺配置解析、逐帧数据、结果组装与配置启停，应用无法真正用上                                |
| **按功能增量合并（建议）**            | 迁入 2 个新增库文件及 5 个已有库文件的必要差异，更新 4 份动作/规则 JSON，适配既有调参和结果显示，保留目标业务链路 |

保留既有 `PecFlySession` API、单 worker、周期状态机、计数口径、锁人、相机模型、后台动作编码、界面布局、参数覆盖机制及日志。来源未标定的纠错不擅自启用。

不做：更换 YOLO、增加新动作/相机机位选择器、搬入云端教练/语音、改登录/后台、删除旧引擎文件、全面重构评价器、复制历史回放大目录或构建缓存。库支持斜机位不等于本次 App 增加斜机位操作入口。

## 2. 当前核对结果与证据

目标当前分支 `master`，HEAD：`6412ce9e8c1fbe498f604ce8451fa1f1f0baced4`。仅发现一处未提交文件，暂无已暂存修改：

`D:/Keep/work/1/fullter_-li-na/lib/pages/counter/exercise_counter_screen.dart`

其原有修改为：候选人连续三帧稳定后，持续更新同一人的最新框，仅换人时刷新提示，避免训练开始时使用旧框匹配失败。差异为 18 行增加、10 行删除。本阶段没有修改它。

当前文件 SHA-256：
`ee42f49af9d30be83730afcc29993021b2ab3a70556fea3afa905807bfb1b410`

精确补丁、状态和对比清单已保存在本设计同目录：

- `user-existing-counter-change.patch`：用户既有修改，仅备份，不应用或提交。
- `target-before.json`：HEAD、状态、文件及补丁校验值。
- `comparison.json`：库、测试、配置、文档逐文件 SHA-256 与内容差异。
- `source-vs-target.diff`：目标到来源的内容差异，**不能直接整体应用**。
- `read_only_probes.dart` / `read_only_probe_results.json`：项目外纯计算诊断及结果。

两边没有新发现更深层的 AGENTS.md；来源根目录有 AGENTS.md，目标与已检查父目录没有。来源规范不自动变成目标业务要求，例如不因来源 PR 规定而擅自推送目标。

## 3. 源码差异与合并责任表

以下 S 代表 `D:/Keep/work/pec-fly-sdk0.1-chest-press`，T 代表 `D:/Keep/work/1/fullter_-li-na`。这是表格路径缩写，不是要求建立新目录。

| 来源文件（S 下）                                                                      | 目标文件（T 下）                                           | 当前变化                                                | 合并方式/保留项                                         |
| ------------------------------------------------------------------------------ | --------------------------------------------------- | --------------------------------------------------- | ------------------------------------------------ |
| packages/pec_fly_sdk/lib/src/evaluator/metrics.dart                            | 同路径，新建                                              | 5 类无量纲指标、躯干尺度                                       | 迁入当前实现，不增依赖，不宣称跨机位通用准确率                          |
| packages/pec_fly_sdk/lib/src/evaluator/metric_rule.dart                        | 同路径，新建                                              | metric_threshold 校验、按阶段聚合、覆盖率/连续性、视角、持续时间、侧别结果      | 迁入当前实现与当前修正语义，验证反馈关闭有效                           |
| packages/pec_fly_sdk/lib/src/evaluator/config.dart                             | 同路径，修改                                              | supported_views、通用规则校验/解析与传统规则共存                    | 只合并功能差异，保留旧配置可接受路径                               |
| packages/pec_fly_sdk/lib/src/evaluator/models.dart                             | 同路径，修改                                              | HistoryRow.metricValues                             | 增量添加，不更改公开输出顶层协议                                 |
| packages/pec_fly_sdk/lib/src/evaluator/typed_evaluator.dart                    | 同路径，修改                                              | 躯干尺度、准备基线、逐帧采样、周期内通用规则汇总；unknown 不再自动替成 front       | 迁入当前实现，保留同一周期状态机；unknown 行为变化单列验收                |
| packages/pec_fly_sdk/lib/src/evaluator/shoulder_shrug.dart                     | 同路径，修改                                              | 按配置 supported_views 门控                              | 迁入配置化支持；不等于启用跨机位像素阈值                             |
| packages/pec_fly_sdk/lib/src/session/typed_session.dart                        | 同路径，修改                                              | 通用规则反馈开关；肩倾斜字段清单复用                                  | 保持当前帧/冻结端点的两个数据来源，不能把快照改为实时引用                    |
| packages/pec_fly_sdk/test/metric_rule_test.dart                                | 同路径，新建                                              | 指标、规则解析和集成测试                                        | 迁入并补迁移高风险断言，使用目标 fixture                         |
| packages/pec_fly_sdk/test/chest_press_test.dart                                | 同路径，修改                                              | 新默认配置与传统规则兼容测试                                      | 合并断言，不复制来源 ../../example/assets 硬编码；旧规则测试显式启用旧规则 |
| packages/pec_fly_sdk/test/support/fixtures.dart                                | 同路径，保留                                              | 目标已增加 assetsDir/readAsset 与 ../../assets/fitness 路径 | 保留目标实现；无需为了来源一致而覆盖                               |
| example/assets/fitness/actions/seated_chest_press.json                         | assets/fitness/actions/seated_chest_press.json      | 增加 front/left_oblique/right_oblique 声明              | 同步来源当前声明，不新增 App 机位 UI                           |
| example/assets/fitness/actions/incline_chest_press.json                        | assets/fitness/actions/incline_chest_press.json     | 同上                                                  | 同上                                               |
| example/assets/fitness/rules/seated_chest_press.rules.json                     | assets/fitness/rules/seated_chest_press.rules.json  | 关闭部分旧规则、新增 3 条静默规则、拓展部分 supported_views、纠正机位声明      | 同步当前来源启停，不能只把旧肘角 170 改为 175                      |
| example/assets/fitness/rules/incline_chest_press.rules.json                    | assets/fitness/rules/incline_chest_press.rules.json | 关闭旧像素耸肩/肘高，新增 3 条静默规则                               | 同步当前来源启停                                         |
| 无直接复制                                                                          | lib/pages/counter/exercise_counter_screen.dart      | 新规则名称与静默规则展示策略                                      | 在目标现有 _information/_ruleChip 处最小适配，绝不覆盖整页/选人逻辑   |
| 无直接复制                                                                          | lib/pages/counter/rule_tuning_dialog.dart           | 当前只按数值存在展示，仍列出失效旧参数                                 | 基于实际启用规则筛选，并加入新指标阈值；保留现有分享、深拷贝、重启逻辑              |
| 无直接复制                                                                          | test/fitness/fitness_action_test.dart               | 现有测试期待旧坐姿 170°与回退                                   | 分开验证新默认配置与显式启用旧规则的合法/非法配置                        |
| 无直接复制                                                                          | test/fitness/pose_frame_test.dart                   | 采集时间戳、分析帧号及坐标适配回归                                   | 优先复用现有断言；仅在元数据协议存在未覆盖的迁移风险时补最小测试，不因整包同步而修改       |
| 无直接复制                                                                          | test/counter/fitness_counter_test.dart              | 已有 worker/页面生命周期接入测试                                | 保留现有断言，增加新规则静默显示、四动作接入、保护选人行为的最小必要测试             |
| 无直接复制                                                                          | test/counter/fitness_tuning_test.dart               | 已有取消、应用、重启、导出测试                                     | 更新有效字段，验证禁用字段隐藏、新字段生效、不打开反馈                      |
| packages/pec_fly_sdk/doc/{ADDING_ACTIONS,API,BOUNDARIES,CONFIG,LIMITATIONS}.md | 对应文档                                                | 当前有差异，部分来源描述仍陈旧                                     | 只同步本次功能/契约段落，保留目标路径，不能照抄历史“已通过”数字                |

### 3.1 必须同批迁入的原子组（硬依赖）

以下文件互相依赖，必须在同一个验证单元里整体放入，否则坐姿/上斜会话可能创建失败，或静默规则被当作正式纠错：

| 组成 | 原因 |
|---|---|
| `metrics.dart`、`metric_rule.dart`（2 个新增库文件） | `config.dart` 调用 `MetricRule.parse`；`metric_rule.dart` 依赖 `metrics.dart` |
| `config.dart`（修改） | 读取 `action.supported_views`、解析通用规则，并要求通用规则支持的视角是动作声明的子集；旧校验器拒绝 `push_short` 等新启用规则 |
| `models.dart`、`typed_evaluator.dart`（修改） | 逐帧 `metricValues`、躯干尺度/准备基线与周期内汇总；评价器依赖配置中的 `metricRules` 和 `MetricScales` |
| `typed_session.dart`（修改） | 对 `metric_threshold` 规则严格执行 `feedback_enabled != true` 时不产生对应 `errors`；缺少此门控会使试验规则变为正式纠错 |
| `shoulder_shrug.dart`（修改） | 按配置 `supported_views` 门控，与配置声明同步 |
| 2 份 action JSON、2 份 rules JSON | 目标坐姿/上斜 action 原先没有 `supported_views`；新通用规则依赖它通过校验，同时启停与静默配置必须完整迁入 |

原子组共 **7 个库文件（2 新增、5 修改）+ 2 份 action JSON + 2 份 rules JSON**，不是只迁 `config.dart` 与四份 JSON。相关测试随该组验证。只迁其中一部分可能导致会话创建抛 `ConfigError`、编译失败，或把新静默规则升级为用户纠错。

功能迁移只能拆为“SDK 库 + 动作配置”和“应用适配”两段；基线、综合验收是前后验证阶段，不是可拆开的算法发布单元。原子组必须整体完成后再验证和交付，不发布中间不完整状态。

### 3.2 迁入时必须保留的停用条目



- 坐姿、上斜 rules JSON 中的 `return_range` 与 `push_extension` 必须作为对象保留(`enabled: false` + `reason`),不得删除。目标校验器(`config.dart` 约 343–348 行)要求 effort-cycle 动作必须有这两个条目,与是否启用无关。
- 停用的 `shoulder_shrug`、`elbow_height_open` 也保留条目与 `reason`,与来源结构一致。

### 3.3 目标 UI 现状(已核对)

- `exercise_counter_screen.dart` 约 776–781 行的规则名称映射只含旧规则,需新增 `push_short`、`elbow_rise`、`shrug_ratio` 三个键,否则这三条会显示原始英文键名。
- `rule_tuning_dialog.dart` 约 20–37 行的 `_parameters` 是固定列表,只按"值是否为数字"展示,不判断规则是否启用,必须改。
- 目标 SDK 测试创建会话基本都显式传 `view: 'front'`;仅 `opening_angle_test.dart` 第 236、250 行不传,且只断言抛错或不抛错,预计不受影响,验收中点名复核。

已核对一致、默认不修改：

- 两边 SDK 公开入口、PecFlySession、几何、尺度估计、数值工具。
- 蝴蝶机/平板 action 与 rules、4 份 profile、动作目录 index。
- 目标已有其他算法单测，不为整齐而复制一遍。
- `T/lib/fitness/{fitness_action,fitness_session,fitness_worker,pose_frame}.dart` 继续复用，除后续测试发现必要协议问题外不改。
- `T/pubspec.yaml` 已声明本地 SDK/YOLO 与所需资产目录，当前无需新增依赖/资产；不复制来源 pubspec 或 lock。

## 4. 规则启停与用户可见变化（按用户迁移要求执行）

以下描述是**内置配置**变化；合法外部覆盖配置仍可选择传统规则。

| 动作/规则                                    | 目标当前                      | 建议迁移后                                                                    | 用户可见影响                   |
| ---------------------------------------- | ------------------------- | ------------------------------------------------------------------------ | ------------------------ |
| 蝴蝶机全部规则                                  | 展开、合拢、节奏、肩倾斜、肘高、弯肘代偿、像素耸肩 | 启停与阈值不变，展开阈值仍 160°                                                       | 正面显式机位的原功能保持             |
| 平板                                       | 仅计数                       | 仅计数                                                                      | 不引入新纠错                   |
| 坐姿 push_extension                        | 启用，170°，有反馈               | 关闭；来源保留的 175°不参与默认判定                                                     | 默认不再报旧肘角推出不足；不能宣传为“阈值优化” |
| 坐姿 shoulder_shrug                        | 启用像素阈值耸肩                  | 关闭                                                                       | 不再报旧像素耸肩                 |
| 坐姿 elbow_height_open                     | 启用旧肘高                     | 关闭                                                                       | 不再报旧肘高                   |
| 坐姿 push_short                            | 无                         | 启用 arm_straightness，max，>=0.95，反馈关闭                                      | 只计算/记录，普通界面不判“需调整”       |
| 上斜 push_extension                        | 关闭                        | 保持关闭                                                                     | 不启用旧肘角                   |
| 上斜 shoulder_shrug / elbow_height_open    | 均启用                       | 均关闭                                                                      | 不再报这两条旧纠错                |
| 上斜 push_short                            | 无                         | 启用 wrist_rise_over_torso，max，>=0.15，反馈关闭                                 | 只计算/记录；与坐姿同名但指标、单位解释不同   |
| 坐姿/上斜 elbow_rise                         | 无                         | 启用 elbow_rise_over_torso，max，<=0.5，反馈关闭                                  | 只计算/记录                   |
| 坐姿/上斜 shrug_ratio                        | 无                         | 启用 shoulder_elevation_over_torso，full_rep、准备基线、持续0.3秒、触发0.12/恢复0.06，反馈关闭 | 只计算/记录                   |
| 坐姿/上斜 bilateral_sync、tempo、shoulder_tilt | 启用并反馈                     | 仍启用并反馈                                                                   | 保留这三类纠错，参数/支持机位以合并后的配置为准 |

重要：本轮目标是迁移当前能力，不是增加已上线纠错数量。确认本设计即确认默认纠错会有所收敛，而不是继续同时运行新旧纠错。

### 显示与调参设计

- 计数只读取 completed_reps，错误提示只读取 errors 并沿用 eventId 去重。
- 普通构建不显示启用但关闭反馈的 metric_threshold 规则为“通过/需调整”；日志继续保存其完整事实结果。
- debug 构建可在现有规则区域显示中文名称及“试验·仅观察”，不将静默 FAIL 升级成普通纠错提示；不增加新面板。
- 中文名称：push_short=推出幅度，elbow_rise=肘部高度（比例），shrug_ratio=耸肩（比例）。具体参数标签根据 metric 区分坐姿手臂直线度与上斜腕部抬升比例，不显示成同一个角度。
- 调参只展示 enabled=true 的对应字段；对新通用规则增加 threshold，duration_over 再增加 recovery、min_duration_sec。比例标“无量纲”，持续时间标“秒”，不错误标成 px/°，也不强加比例<=1的无依据限制。
- 试验字段明确“未标定/仅观察”；只调整数值不自动修改 enabled、feedback_enabled、supported_views。
- SDK 继续承担跨字段校验，例如当前 <= 耸肩规则恢复阈值应小于触发阈值；UI 不重复维护一套规则引擎。
- 取消不改原数据，应用结束旧组后重建 worker，导出完整 JSON；不写外部覆盖目录。

## 5. 旧配置、机位与路径冲突

### 5.1 旧覆盖配置

保留 `T/lib/fitness/fitness_action.dart` 的现有机制：完整规则覆盖文件可读且 SDK 校验通过则使用，否则重新加载完整内置配置。路径白名单与 schema 校验保留，不删除、不改写用户文件。

本次直接调用当前来源校验器，将**目标旧坐姿 rules 与来源新 action/profile 配对，校验通过**。因此旧覆盖文件可能继续启用170°肘角/旧像素耸肩/旧肘高，而不使用新静默规则；这属于明确兼容，不是迁移失败。

分别验证：无覆盖→新内置配置；有效旧覆盖→保留旧选择；有效新覆盖→新选择；非法覆盖→新内置完整回退；assetOnly→忽略覆盖；创建后修改文件→已有会话不变，下一组生效。

不做自动 schema 升级、不补齐覆盖文件缺失的新规则，不引入第二份动作白名单。必要说明放在现有文档和日志，不为本次迁移增加新的配置来源服务。

覆盖文件只替换 rules，action 和 profile 始终来自 App 内置资产，不存在迁移后“新 rules 配旧 action”的组合。有效旧 rules 与新内置 action 的兼容需保留并验证；非法覆盖只回退 rules 的读取来源，重新加载的仍是当前 App 内置整套配置，不会回退到旧版本 action。

### 5.2 机位

来源当前已经保留 `view='unknown'`，目标仍把它替成 front。建议迁入来源当前行为：直接 SDK 调用未知机位不当作正面确认。

目标 worker 目前显式传 front，本次保留这一现有产品假设，不通过摄像头前后镜头来猜测 front/oblique，也不悄悄加斜机位 UI。培训/验收需说明训练页要求正面摆放，SDK 不自动识别机位。

源码声明 front/left_oblique/right_oblique 只是允许创建相应会话，**不代表共享 profile 和阈值已经完成跨机位标定**。App 当前仍使用320模型、已有分析分辨率；不因为新增无量纲规则调整分辨率或沿用来源不同机型参数。

### 5.3 测试资产路径

来源 chest_press_test 依赖 ../../example/assets/fitness，目标已修正为 fixture 的 readAsset/ assetsDir，默认 ../../assets/fitness。只迁入测试内容，保留目标路径。

迁移后测试不得依赖来源绝对路径，也不在目标建立假的 example 目录。对照测试可在外部验证目录显式引用两边，但正式目标测试必须只用目标资产。

## 6. 历史缺陷重新核验：当前来源已经改变

本阶段没有运行 pub get、构建或完整单测；为核验设计，使用项目外脚本直接调用纯 Dart 算法，既不修改两边代码，也不解析/升级依赖。

| 历史问题                     | 当前源码/直接调用结果                                                                                                               | 本设计建议                                     |
| ------------------------ | ------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------- |
| unknown 自动当 front        | 来源输出 unknown；目标输出 front                                                                                                   | 作为当前来源行为迁入，加入回归；不是本轮额外创造的新修正              |
| max/min 未检查采样间隔          | 来源传入0.2秒间隔、上限0.1秒，返回 UNKNOWN/insufficient_sample_continuity                                                               | 迁入当前门控；后续以缺肘但肩腕持续的公开接口案例再次验收              |
| duration_over 未完成却 PASS  | 来源 complete=false、未触发时 UNKNOWN/phase_in_progress，已确认持续错误时保留 FAIL                                                          | 迁入当前语义；后续覆盖 right_censored 与实时预览路径        |
| endpoint_median 其实全阶段中位数 | 当前只接受 phase_median;endpoint_median 解析拒绝。目标现有 4 份规则 JSON 都不含 metric_threshold,不会有内置配置用到该聚合;用户手写的覆盖文件未核查,若有会在校验时被拒绝并回退内置配置。 | 迁入明确命名，不新增兼容别名或端点窗口。目标尚无此通用聚合，不造成目标既有配置退化 |
| arm_straightness 被称投影不变量 | 当前 metrics.dart 和坐姿配置已纠正为“随视角变化、需分别标定”                                                                                    | 同步当前表述，不宣称数学问题已通过调阈值解决，不开启反馈              |

结论：本次无需再按旧审查报告另写一遍上述修复。用户批准设计时，确认采用**当前来源语义**即可。迁移中若发现新的缺陷或范围外行为变化，先给复现与最小修正建议，再决定是否并入，不能默默修改来源行为。

部分来源文档仍描述175°推出纠错、上斜仅计数等旧状态，应按实际配置更新目标相关段落；保留历史报告的历史身份，不把它改写成当前测试结果。

## 7. 工作区与用户修改保护

当前仅保存补丁和校验值到项目外，没有创建目标分支、worktree 或提交。

实施获准后：

1. 重新检查 HEAD/status/两份 staged/unstaged diff 与本次校验值；出现变化先对齐，不使用过期补丁。
2. 从核对的目标 HEAD 建立隔离 worktree 与 codex/ 前缀分支，来源始终只读。
3. 当前训练页用户改动参与行为基线。若为后续修改需要在隔离工作区带入，应逐文件复制/应用已验证补丁，且与任务改动分开记录；原工作区不动，不自动 stash/reset/clean。
4. 差异验证分两层：HEAD→用户既有改动U；HEAD+U→本任务改动M。最终不能把U误报为迁移成果。
5. 若提交难以与同文件用户改动安全分离，先不提交该文件，提供基于用户当前版本的精确任务补丁和独立验证结果，请用户决定集成方式；不自动提交用户原改动。
6. 不自动覆盖回原目录、不推送、不合并。交付用户所需的独立迁移变更及回滚办法。

保存设计/计划时也遵守该保护。当前设计放在项目外；设计确认后 writing-plans 的正式计划再按用户约定放入安全工作区的 docs/superpowers/plans/，不先在原目标工作区创建文档或做提交。

## 8. 后续阶段划分（设计级，实施步骤见正式计划）

| 阶段 | 主要交付 | 关键边界 |
|---|---|---|
| 0 基线 | 来源/目标静态检查和测试现状、选人修正行为基线、资产与源文件快照 | 现有失败单列，不改测试掩盖失败 |
| 1 SDK + 动作配置（原子） | 7 个库文件、2 action + 2 rules、通用指标单测、旧覆盖兼容测试 | 必须同批验证，见 3.1；不动计数口径、不加依赖；蝴蝶机/平板/profile 不改 |
| 2 应用适配 | 页面标签/静默显示、调参有效字段与新参数、必要 widget/worker 测试 | 保留用户修正、页面布局、消息与日志机制 |
| 3 综合验收 | SDK/应用全测试、确定性回放对照、文档、人工审查和风险清单 | 已批准变化与非预期回归分开；没有证据不宣称构建/真机通过 |

正式计划展开实际步骤、具体断言、验证命令和停止点；按任务说明约定，计划须交用户确认后执行。2026-11-11 用户已要求按截图修正文档后迁移；本轮先完成修订和正式计划，不跳过计划审阅关口。

## 9. 验收标准

### 必须通过

- 在实际工作区记录并执行目标根目录 flutter analyze、flutter test；SDK 包目录 dart analyze、dart test。若环境已有失败，完整列出位置和修改前后结果，不宣称全部通过。
- 四动作均可从目标资产加载、创建 worker、处理帧、finish，不访问来源资产。
- 蝴蝶机/平板在显式front、相同配置/输入的结果与目标基线一致。未知机位行为是本次明确批准的来源语义变化，不伪称原样。
- 坐姿/上斜在相同配置/输入/view下与来源当前 SDK 对照，比较 row、events、active_rules、errors、successes、completed_reps。耗时字段排除，其余确定字段差异逐项解释，不主动删除 errors。
- 10/15/30fps、静止、单侧静止、短遮挡、长中断、截断、重启、多人与自动选人、重复/倒退时间戳、未知动作由既有覆盖和最小必要新增回归保障。
- unknown 保持未确认；通用聚合0.2秒有效间隔超过0.1秒门限返回UNKNOWN；未完成无错误不PASS，已确认错误可保留FAIL；phase_median接受、旧误导名称拒绝。
- 用户现有“同人最新框持续更新”行为保留，不发生新旧两套计数。
- 新规则feedback_enabled=false不会产生对应errors；普通UI不会从active_rules自行把静默FAIL升级为纠错；debug仅观察有明确标识。
- 调参隐藏disabled规则，试验比例与持续时间能修改并实际进入下一会话；取消不变，非法跨字段设置拒绝；应用不偷偷启用反馈；导出仍为完整JSON。
- 旧/新覆盖、非法回退、assetOnly、冻结快照测试通过，用户覆盖文件不被改写。
- 最终目标用户原文件内容/补丁在原工作区保持不变；迁移文件清单无无关业务和模型/缓存变化。
- 迁入后用目标自己的 4 份内置配置各创建一次会话,确认均不抛 `ConfigError`。
- 坐姿、上斜 rules 中 `return_range`、`push_extension` 条目仍在;删除任一项时校验应失败(反向验证)。

### 条件性验收，不冒充已测

- 本次默认不含APK交付。Android构建需在后续授权和环境满足时运行；如执行，明确配置/目标和实际结果。
- 相机、320模型、实际帧率、跟踪与纠错准确性需真机验证；桌面合成测试不证明真人准确率。
- iOS未打通的原生采集元数据/模型路径不属于本次增量迁移完成条件，不声称本次自动获得iOS支持。

## 10. 迁移设计决策与执行关口

按 2026-11-11 用户“修改后进行迁移”的要求，设计范围包括以下内容；正式计划仍需按先前约定确认：

1. 按当前来源增量合并SDK，包含已经存在于来源的unknown、连续性、截断与phase_median调整，不另加兼容别名。
2. 坐姿/上斜采用来源当前默认启停：旧推出肘角/像素耸肩/旧肘高按上表关闭，3条替代规则仅计算不对用户纠错；同步/节奏/肩倾斜继续反馈。
3. 普通界面不把静默试验规则当作动作正确性结论，debug/日志保留观察；调参只针对实际有效字段。
4. 有效旧覆盖继续生效，不自动升级或删除；App仍按现有front使用，不增加斜机位UI。
5. 本轮不包含额外算法重构、准确率标定、APK或iOS交付，现有未提交修改全程隔离保护。

设计已按截图修订，进入 writing-plans 编写正式计划。计划确认前不修改产品代码；执行时使用隔离工作区，不自动集成回原工作区。
