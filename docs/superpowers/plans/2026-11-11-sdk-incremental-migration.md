# 算法 SDK 增量迁移 Implementation Plan

> 后续变更：用户已批准彻底移除push_extension，见[独立移除计划](2026-11-11-remove-push-extension.md)。本计划中保留旧占位/兼容启用旧规则的要求属于此前迁移基线，不代表退休后的现行行为。

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. 本任务已约定当前会话逐项执行，不使用逐任务实施子代理。

**Goal:** 在目标现有结构内迁入通用指标能力，完整保留用户选人修改、计数口径及合法旧配置覆盖。

**Architecture:** 7 个库文件与4份动作/规则 JSON 是不可拆分的算法验证与交付单元。应用只在既有训练页、调参对话框内适配；不复制来源 App，不创建第二套 worker 或计数器。只在隔离工作区实施，不自动合并、推送或覆盖原目录。

**Tech Stack:** 既有 Flutter/Dart、纯 Dart pec_fly_sdk、现有 ultralytics_yolo、本地 COCO-17 数据协议；不新增依赖。

**Spec:** `C:/Users/ASUS/Documents/ChatGPT/Keep/sdk-migration-design-2026-11-10/增量迁移设计-待确认.md`（2026-11-11 修订）。

## 工作区与状态

执行记录：用户已确认实施计划。实际 W：`C:/Users/ASUS/.codex/worktrees/sdk-incremental-migration/fullter_-li-na`；分支：`codex/sdk-incremental-migration`。原生创建操作 0455763e-0dd5-4c0b-9d31-fb986319fc08 已完成，未使用手工后备创建。下面原发布记录作为历史保留。

发布记录（2026-11-11）：本轮原生隔离工作区创建请求未返回完成结果，已停止等待；再次查询尚无附加工作区，Git worktree 清单也仍只有原目标。未使用手工创建作为绕过。计划暂存于 E 供用户审阅；执行前先核对是否有迟到的创建结果，复用正确工作区或重新创建，填入 W 的绝对路径，再将设计与本计划保存到该工作区的 `docs/superpowers/specs/2026-11-11-sdk-incremental-migration-design.md` 和 `docs/superpowers/plans/2026-11-11-sdk-incremental-migration.md`。隔离和计划确认未满足前，不执行任务0至任务3。

- 来源 S：`D:/Keep/work/pec-fly-sdk0.1-chest-press`，只读。
- 原目标 T：`D:/Keep/work/1/fullter_-li-na`，不修改。
- 隔离实施工作区 W：由原目标 HEAD `6412ce9e8c1fbe498f604ce8451fa1f1f0baced4` 创建，实际绝对路径和 `codex/` 分支名写在本计划发布记录中。下文 W 下的文件必须解析到该实际绝对路径，不能在 T 执行修改或验收。
- 证据目录 E：`C:/Users/ASUS/Documents/ChatGPT/Keep/sdk-migration-design-2026-11-10`。计划批准前只修订文档和准备隔离工作区，不执行以下业务步骤。
- Flutter：`D:/Keep/work/1/flutter/bin/flutter.bat`；Dart：`D:/Keep/work/1/flutter/bin/dart.bat`。命令中的 `flutter` / `dart` 均指这两个程序。
- 计划按顺序执行：任务0基线 → 任务1原子算法组 → 任务2应用适配 → 任务3综合验收。任务1内部可以先写测试再放入实现，但中间失败状态不得发布或交付。

## Global Constraints

- 保留 `flutter_ruoyi`、`PecFlySession` 公开 API/结果顶层字段；计数只取 `completed_reps`，错误提示只消费 SDK `errors` 并沿用 eventId 去重。
- 保留单 worker、采集时间戳、COCO-17、坐标系、锁人、背压/丢帧、后台动作编码、训练页布局与日志导出。
- 不读取或输出 `.env`，不更换 `assets/models/yolo26n-pose-320.tflite`，不改登录/网络/语音、不复制来源插件、模型、入口或缓存。
- 蝴蝶机展开阈值仍160°；平板仅计数；这两动作的 action/rules 与四份 profile 不修改。
- 坐姿旧 `push_extension`、两动作旧像素耸肩和旧肘高按来源停用；新 `push_short`、`elbow_rise`、`shrug_ratio` 为 `enabled=true, feedback_enabled=false`；同步/节奏/肩倾斜继续反馈。
- 保留 `return_range`、`push_extension` 以及其他已停用规则对象与原因，不删除校验器要求的条目。
- 外部覆盖只替换完整 rules；action/profile 始终内置。合法旧覆盖继续生效，不自动补齐新规则、改写或删除用户文件。
- 保留目标 `test/support/fixtures.dart` 的 `assetsDir/readAsset`；正式目标测试不依赖来源路径，不建立假的 example 目录。
- 用户原训练页 SHA256 为 `ee42f49af9d30be83730afcc29993021b2ab3a70556fea3afa905807bfb1b410`；不 reset、clean、自动 stash、整页替换或误提交用户修改。
- 采用来源当前 unknown、连续性、未完成动作与 `phase_median` 语义，不另加 `endpoint_median` 兼容别名，不顺带修正其他算法行为。
- 不升级 Flutter/Dart 或无关依赖。不复制来源锁文件；如现有依赖需要解析，先检查锁文件差异并解释。
- 默认不含 APK、iOS、真机准确率交付；桌面测试不能证明真人纠错准确率。

## Review Focus

1. 旧 rules 完整覆盖新默认规则时，不能偷偷补齐新条目，也不能把覆盖生效误判为迁移失败；由任务1覆盖兼容测试约束。
2. SDK 静默 FAIL 出现在 active_rules 时，普通 UI 不能显示“需调整”，debug 也只能表示观察；由任务2显示回归约束。
3. 更新持续时间参数但 recovery 不合法时，SDK 应拒绝，取消/导出不能污染原对象或启用反馈；由任务2调参测试约束。
4. 同人靠近相机后框持续更新，不依赖迁移代码重新实现选人；由任务0基线及任务2真实页面输入回归约束。
5. 连续视频但某指标关键点缺失时，不能用其他指标的有效帧跨过 max_interval_sec；由任务1公开会话回归约束。

---

### Task 0: 安全基线与可重复对照输入

**Files:**
- Read only: T 的 HEAD、staged/unstaged diff、worktree 状态；S/T 的 SDK 与 fitness 资产。
- Evidence: E 下 `target-before.json`、`comparison.json`、`user-existing-counter-change.patch`；新增本轮基线日志与输入清单，不覆盖旧证据。
- Test/reuse: W 下 `test/counter/fitness_tuning_test.dart`、`test/fitness/pose_frame_test.dart`、SDK `test/chest_press_test.dart` 和现有姿态构造器。

**Interfaces:**
- Consumes: 已批准设计、T 当前 HEAD 和用户补丁 U。
- Produces: 实际 W 路径、用户状态 U、来源冻结快照 R、目标基线 B（HEAD+U）、测试现状、带 SHA256 的确定性输入集合；任务1/3使用这些同一份证据。

- [ ] **Step 1: 复核保护基线。** 运行 `git status --porcelain=v1`、`git diff`、`git diff --cached`、`git rev-parse HEAD` 和训练页 SHA256；与上列值及 E 原补丁核对。若用户后来修改，不应用旧补丁，先重新保存并对齐。原工作区 T 只读。
- [ ] **Step 2: 准备 W 的 U 基线。** 确认隔离工作区指向正确仓库与 HEAD，创建/使用 `codex/sdk-incremental-migration`（同名存在时核查，不强制重置）。以 `git apply --check` 检查 U，在 W 应用并校验训练页字节与 T 完全一致，保持 U 未暂存。保存 W 的 HEAD+U 文件快照到 E，建立本任务 progress.md，记录 U 与任务差异 M 的分界；不提交 U。
- [ ] **Step 3: 冻结对照源码。** 重新检查 comparison 清单；当前无变化，发现新变化则逐项评估，不盲用昨日 diff。把源码/资产哈希及版本写入本轮 manifest。项目外建立只用于验证的 S 快照 R：白名单复制纯 SDK `lib`、`test`、`pubspec.yaml`、存在的分析配置及其所需资源，并保留 `example/assets/fitness` 相对布局；不复制模型、缓存、.git、.env、旧锁文件。来源 S 本身不写入、不运行依赖解析。保留 T 的算法/资产基线 B 供任务3对照。
- [ ] **Step 4: 建立检查/测试基线。** 在 W 根运行 `flutter pub get --offline`（需要解析时；失败先记录原因，再在不升级依赖前提下解析），`flutter analyze`、`flutter test`；在 W 的 SDK 包目录运行 `dart pub get --offline`（需要时）、`dart analyze`、`dart test`。在 R 的 SDK 包目录解析依赖并运行 `dart analyze`、`dart test`，记录版本、实际命令、退出码、通过/失败数。锁文件变更逐项解释。**Expected:** 获得真实基线；既有失败不伪装成新增回归，遇到失败先给出证据与处理建议并询问是否继续，不能修改测试掩盖它。
  当前另发现 SDK 的 `geometry_differential_test.dart`、`scale_estimator_differential_test.dart` 读取根目录 `_parity/inputs` 与 `_parity/baseline_golden`，而 T 目前没有该目录。完整测试是否因此失败须以运行结果为准；若缺资料，单列为基线前置条件，不复制来源大批历史输出、不跳过测试后宣称全绿。需要恢复历史夹具时先提出最小资料范围并获确认。`flutter test` 根目录与 SDK 包单独 `dart test` 都要跑，前者不能代替后者。

- [ ] **Step 5: 固定验收输入。** 复用现有合成姿态/周期函数，在 E 保存一套确定性输入 JSONL 与配置/机位清单：10/15/30fps完整与部分周期、静止/单侧静止、缺点/短缺失/长中断、截断/重启、重复或倒退时间戳。使用原有选人 widget 测试补充“三帧稳定后同人框更新、靠近后开始使用最新框”基线，记录是否已覆盖；无覆盖则先补基线测试，预期在 HEAD+U 上通过。重复运行同一输入输出一致，不访问源项目的运行缓存。
- [ ] **Step 6: 记录检查点。** 只保存证据和必要测试基线；产品代码应仍为 HEAD+U。U 必须仍未暂存；未完成步骤不标记完成。

### Task 1: 同批迁入 SDK 与动作配置（原子）

**Files (W 下):**
- Create: `packages/pec_fly_sdk/lib/src/evaluator/metrics.dart`、`metric_rule.dart`。
- Modify: 同目录 `config.dart`、`models.dart`、`typed_evaluator.dart`、`shoulder_shrug.dart`；`packages/pec_fly_sdk/lib/src/session/typed_session.dart`。
- Modify: `assets/fitness/actions/seated_chest_press.json`、`incline_chest_press.json`；`assets/fitness/rules/seated_chest_press.rules.json`、`incline_chest_press.rules.json`。
- Create: `packages/pec_fly_sdk/test/metric_rule_test.dart`。
- Modify: `packages/pec_fly_sdk/test/chest_press_test.dart`、`test/fitness/fitness_action_test.dart`。
- Preserve/reuse: `packages/pec_fly_sdk/test/support/fixtures.dart`。

**Interfaces:**
- Consumes: 来源冻结快照 R；目标 fixture `readAsset(String relative)` 与现有会话 API。
- Produces: `PecFlySession.validateConfig(Map<String,dynamic>) -> void`、`createSession(config, {String view='unknown'}) -> PecFlySession` 保持签名；`update(Map<String,dynamic>)`、`finish(String reason)` 仍返回既有顶层结果，新增指标只进入原有规则/诊断结构。

- [ ] **Step 1: 先迁入测试并观察失败。** 来源 `metric_rule_test.dart` 的指标/聚合/集成测试内容放入目标，所有配置读取用目标 `readAsset`，不保留来源路径。新增/补足以下命名断言（可并入已有同义测试）：
  - `atomic configs validate all actions and preserve disabled entries`：四动作创建不抛错；坐姿/上斜缺 `return_range` 或 `push_extension` 对象分别抛 ArgumentError；新三规则反馈均为 false，旧规则为 disabled。
  - `unknown stays unknown`：不传 view 的会话输出 `row['observation_view'] == 'unknown'`，而不是 front；显式 front 正常。
  - `metric gaps obey valid sample continuity`：0.2秒有效间隔、0.1秒门限，结果 UNKNOWN/reason=`insufficient_sample_continuity`；公开会话下连续输入但仅指标关键点缺失，不能被肩腕等其他有效观测桥接。
  - `unfinished duration is not pass`：未完成且无确认错误为 UNKNOWN/`phase_in_progress`，已确认持续0.35秒错误可保留 FAIL；finish right_censored 不生成虚构完整周期。
  - `phase median has explicit name`：phase_median 对固定样本得0.8；endpoint_median 解析拒绝。
  - `silent metrics never create feedback errors`：使用现有 debugSnapshot 或真实周期构造通用 FAIL，断言 errors 不含该三条规则；显式 feedback_enabled=true 时才产生相应反馈，events 的稳定去重仍生效。
  - `old complete rules override stays complete`：在测试中明确构造旧坐姿规则（170°、旧纠错开启、无三条通用规则），通过临时覆盖文件加载后仍完全采用旧规则，不补齐新条目；覆盖前后文件字节不变。非法 rules 回退新内置配置，assetOnly 忽略覆盖，已有 session 冻结，新建 session 才生效。
- [ ] **Step 2: 运行红灯测试。** 在 SDK 包目录 `dart test test/metric_rule_test.dart test/chest_press_test.dart`；W 根 `flutter test test/fitness/fitness_action_test.dart`。**Expected:** 新通用测试因缺库/新配置等明确迁移差异失败；记录实际失败原因，不把无关依赖错误当红灯。

  关键纯算法断言直接复用已核验的探针输入，测试代码必须包含等价检查（`rule/evaluate` 为测试内沿用现有构造器，不能新增产品测试接口）：

  ```dart
  expect(evaluate(rule('max'), sparseSamples)['reason'],
      'insufficient_sample_continuity'); // 间隔 .2 秒，上限 .1 秒
  expect(evaluate(durationRule, safeSamples, complete: false)['reason'],
      'phase_in_progress');
  expect(evaluate(durationRule, breachSamples, complete: false)['result'], 'FAIL');
  expect(evaluate(rule('phase_median'), medianSamples)['value'], .8);
  expect(() => MetricRule.parse('probe', rule('endpoint_median')),
      throwsArgumentError);
  ```
- [ ] **Step 3: 整体放入原子实现。** 逐文件合并第3.1节7库文件及4份 JSON，使用本轮 R，而非整包覆盖；无目标定制的新增库文件可完整迁入，已有文件按行为差异合并。保留当前帧/冻结端点肩倾斜字段的数据源区别。计数状态机与公开入口不重写，不新建兼容层。保留来源启停、unsupported view、证据门控与 placeholder 状态。
- [ ] **Step 4: 适配旧测试期待。** `chest_press_test.dart` 保留目标资产读取，旧推出/肘高/像素耸肩专项测试显式启用相应旧规则，不能改断言让失效测试假通过。应用 action 测试区分新默认静默规则和旧覆盖170°；在非法旧规则案例中显式启用传统规则后测试其校验，不把已禁用规则中存储的175°当活动阈值。
- [ ] **Step 5: 运行绿灯验证。** SDK包 `dart analyze`、`dart test`；W根 `flutter test test/fitness/fitness_action_test.dart test/fitness/pose_frame_test.dart test/counter/fitness_counter_test.dart`。点名运行 `dart test test/opening_angle_test.dart` 核对默认 unknown 的原测试。**Expected:** 新断言通过、基线绿色测试无新增失败；四动作均无 ConfigError，旧覆盖文件未改写。
- [ ] **Step 6: 原子提交。** 只显式暂存本任务的7库文件、4 JSON及测试；不暂存用户训练页 U、无关锁文件或缓存。核对 staged 清单和差异后提交 `feat: migrate metric rules and chest press configs atomically`。记录提交、实际命令结果；任务1不完成则不能开始任务2或发布算法包。

### Task 2: 在既有页面与调参中适配静默指标

**Files (W 下):**
- Modify: `lib/pages/counter/exercise_counter_screen.dart`、`lib/pages/counter/rule_tuning_dialog.dart`。
- Modify: `test/counter/fitness_tuning_test.dart`、`test/counter/fitness_counter_test.dart`；尽量在现有 helper 中增加覆盖，不建平行测试框架。
- Reuse only: `lib/fitness/fitness_action.dart`、`fitness_session.dart`、`fitness_worker.dart`、`pose_frame.dart`。

**Interfaces:**
- Consumes: `FitnessAction.rules['rules']` 里的 enabled/type/feedback_enabled/metric/aggregate；原 `active_rules`、`errors`、`eventId`、`completed_reps`。
- Produces: 原 `RuleTuningDialog({required FitnessAction action})` 返回候选 `FitnessAction` 或取消 null；训练页 `_information()` / `_ruleChip` 保留现有调用布局，允许仅增加必要的静默展示参数，不新增公共产品 API。

- [ ] **Step 1: 写最小失败用例。** 在现有 widget 测试通过真实输入或现有 SDK debugSnapshot 构造检查数据，不暴露新增测试专用产品接口。断言：
  - 坐姿调参不展示“推出肘角下限（°）”和旧像素耸肩字段；展示“手臂直线度下限（无量纲，未标定/仅观察）”默认0.95、“肘部抬升上限（无量纲，未标定/仅观察）”默认0.5、耸肩触发0.12/恢复0.06/持续0.3秒。上斜推出标签为“腕部抬升下限（无量纲，未标定/仅观察）”默认0.15。
  - 修改坐姿推出0.96、肘高0.55、耸肩触发0.14/恢复0.07/持续0.4，应用后下一组日志 config 使用这些值，三个反馈开关仍 false；取消不变，导出完整 JSON 且不修改覆盖文件或应用参数；恢复阈值高于触发阈值被 SDK 拒绝。
  - 有效旧覆盖重新启用旧规则后相应旧调参字段仍可见，不能硬编码按动作ID隐藏。
  - 三条静默 FAIL 不产生普通“需调整”或确定性纠错消息；debug 观察文本明确“试验·仅观察”，保留原始日志；名称为“推出幅度”“肘部高度（比例）”“耸肩（比例）”。release 构建的过滤分支须审查；若测试设施不能模拟 release，就只对 debug/SDK 做自动断言，并在报告明确 release 未直接运行，不能声称测过。
  - 任务0选人测试继续通过，同人三帧稳定后框更新，靠近后开始匹配使用最新框；旧 errors/eventId 去重和 completed_reps 计数断言仍保留。
- [ ] **Step 2: 运行红灯。** W根 `flutter test test/counter/fitness_tuning_test.dart test/counter/fitness_counter_test.dart`。**Expected:** 新字段/隐藏/观察策略断言在未适配UI时失败；若已有断言通过，保留它作为基线，不声称红灯。
- [ ] **Step 3: 修改现有负责人。** 训练页 `_information()` 按当前生效配置判断通用规则是否 enabled 且 feedback_enabled!=true；普通构建过滤，debug 在既有 chip 中以中性样式标观察，不显示“通过/需调整”。不改 `_errorMsgsVN` 与计数消息源。标签映射补三键。调参沿用静态列表与控制器，先检查对应 rule.enabled，再按 metric/aggregate 添加上述少量字段与标签；不新增通用表单引擎/启停开关，不强加比例<=1，延续 SDK 跨字段校验、深拷贝、取消、分享及应用后重启逻辑。
- [ ] **Step 4: 运行绿灯。** 同上两个文件加 `flutter test test/fitness`，并复跑 SDK `dart test`。**Expected:** 新UI断言、既有布局/生命周期/事件与选人回归通过；所有比例字段单位正确，日志保留完整事实输出。
- [ ] **Step 5: 分离 U 与 M 后提交。** 从任务0保存的 HEAD+U 页面与当前 U+M 页面生成只含 M 的补丁；仅当 `git apply --cached --check` 能在索引中的原页面干净应用且没有选人 hunk 时，才暂存 M。比较索引页面+U 与当前页面应逐字节一致，证明 U 仍未暂存；否则不提交该页面，保留精确 M 补丁与验证证据，请用户决定集成方式。其他文件显式暂存。不得 `git add .` 或整页暂存 U。提交 `feat: adapt silent metric display and effective tuning`，记录仍未提交的 U 与任何交付补丁。

### Task 3: 全面验收、相关文档与交付

**Files (W 下):**
- Modify relevant sections only: `packages/pec_fly_sdk/doc/ADDING_ACTIONS.md`、`API.md`、`BOUNDARIES.md`、`CONFIG.md`、`LIMITATIONS.md`。
- Evidence E: 基线/迁后输出、回放对照、命令日志、独立审查结果、交付摘要、回滚补丁；不把大量历史输出提交项目。

**Interfaces:**
- Consumes: R（来源当前）、B（目标原始算法与U）、W（迁移结果）、任务0固定输入。
- Produces: 已批准语义差异列表、可重放证据、完整检查结果、迁移提交/任务补丁与保留用户修改证明；无自动集成。

- [ ] **Step 1: 确定性回放。** 在 E 创建项目外小驱动，分别导入 R/B/W 的真实 `PecFlySession`，读取同一份配置/帧/机位清单。蝴蝶机/平板：B与W在相同旧配置、显式front下输出一致。坐姿/上斜：R与W在相同新配置/输入/view下输出一致。保留 row、active_rules、events、errors、successes、completed_reps；SDK纯输出不删除任何业务字段，经过worker对照时仅排除确实存在的 `processing_us`。对不合法时间戳比较异常类型/语义，不能当作正常输出；未知动作拒绝。对 unknown 不与旧 front 结果硬比，明确列为批准差异。**Expected:** 允许差异仅来自已批准的语义/配置变化，其余确定字段一致；出现新增差异先复现、分析，未授权不悄悄改来源算法。
- [ ] **Step 2: 更新五份相关文档。** 只同步本次 metric_threshold 字段、五指标、证据/phase_median/unknown、静默门控、调参单位及覆盖策略；纠正坐姿175°启用、上斜仅计数等旧说法。保留历史报告身份，不复制“已通过”数字，不宣称跨机位已标定或 App 已提供斜机位选择。必要时增加一个小例子说明三条规则仅观察。
- [ ] **Step 3: 最终完整验证。** 在实际 W 根运行 `flutter analyze`、`flutter test`；W SDK包运行 `dart analyze`、`dart test`。额外检查 `git diff --check`、变更清单和锁文件差异。所有输出重定向本轮日志并读取最终统计、退出码；与任务0比较。**Expected:** 全绿或完整列出用户已同意的基线问题且无新增失败；不因某个聚焦测试通过而声称全套通过。正式目标测试在清除 `PEC_FLY_ASSETS` 环境变量后重跑，确认不访问 S/R 资产，不设置来源路径来让测试通过。
- [ ] **Step 4: 独立全变更审查。** 按 requesting-code-review 将已批准设计、计划、基线、全分支差异和未提交 M（如有）、U排除说明及 Review Focus 提交给新审阅者。重点核查静默反馈、冻结快照、计数不变、旧覆盖、路径和用户修改隔离。重要问题先最小回归复现再修复并重跑完整相关测试；范围外算法行为变更先问用户。不能把作者自审说成独立审查。
- [ ] **Step 5: 交付而不自动集成。** 原目录 T 的 HEAD/status/训练页 SHA256 必须与任务0一致；如用户同期自己改动，说明差异，不覆盖恢复。报告实际 W绝对路径、分支、提交及 M补丁、逐文件行为摘要、真实命令与通过/失败数量、未解决问题、未测范围。给出基于当前迁移提交的 revert/反向补丁回滚方式，不触及 U；不自动执行回滚、不删除工作区、不推送/合并、不覆盖T。说明 Android/iOS/真机未验证；若后续需要APK另行确认范围。

## 计划自检与执行关口

- 原子依赖：任务1覆盖全部7库文件与4配置，没有分阶段单发配置的路径。
- 输入输出：任务2只消费任务1保留的公开结果与 FitnessAction，不引入第二协议；任务3使用任务0冻结输入与源码，不使用持续变化的来源做不可重复对照。
- 覆盖策略：只测试外部 rules 与当前内置 action/profile，不设计“回退旧action”的虚构机制。
- 用户修改：U不作为迁移成果提交；若不能安全分离，停止相关提交并询问，不重置用户页。
- 先前提示词要求“计划确认后实施”。本文件交用户审阅确认后，按 executing-plans 在隔离工作区连续执行；本轮未把“文档已保存”当作“算法迁移已完成”。
