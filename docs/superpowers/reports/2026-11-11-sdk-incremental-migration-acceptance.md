# 算法 SDK 增量迁移验收记录

> 本文为迁移当时的验收记录。后续用户批准彻底移除push_extension，相关旧占位/175°/兼容描述由[退休规则设计](../specs/2026-11-11-remove-push-extension.md)取代；历史测试数字与本次移除验证分开记录。10fps限制仍未因此修复或裁定。

日期：2026-11-11。实施于隔离分支，不自动集成到原目录。代码迁移与审查修复已实施；最终验收仍待用户裁定下述10fps来源限制。

## 交付位置与保护

- 来源（只读）：`D:/Keep/work/pec-fly-sdk0.1-chest-press`。
- 原目标（未改）：`D:/Keep/work/1/fullter_-li-na`，HEAD仍为`6412ce9e8c1fbe498f604ce8451fa1f1f0baced4`。
- 实施工作区：`C:/Users/ASUS/.codex/worktrees/sdk-incremental-migration/fullter_-li-na`。
- 分支：`codex/sdk-incremental-migration`。
- 外部证据：`C:/Users/ASUS/Documents/ChatGPT/Keep/sdk-migration-design-2026-11-10/execution-2026-11-11`（下称E）。

原目标训练页SHA256仍为`ee42f49af9d30be83730afcc29993021b2ab3a70556fea3afa905807bfb1b410`。其“稳定后持续更新同人最新框”修改U保留于原目录，并带入隔离工作区作行为基线，未暂存、未提交；任务修改M独立提交。W的剩余未提交补丁与原目标U的全部hunk一致，仅全文件index标识因M不同。另以项目外重建index+U证明W内容完整。

未整包覆盖SDK/App，未改模型、插件、worker、业务编码、公开API、锁文件、蝴蝶机/平板配置或profiles。未自动推送、合并、覆盖回原目录、删除工作区或提交U。

## 提交与文件职责

- `dfa5d6c752e80c8d36ebd928cc25c62d5f2dc8c5`：SDK与配置原子迁移。
- `9bc4795fe775f5e1505375eff7bb7620c95c0076`：静默展示、有效调参及应用测试。
- `910fb23d1ef9c449e50c93b2c6b0c8f2055b38bc`：五份相关文档及已批准设计/计划。
- `eef316242d4b6926972c6307a5ccef30cf041cbe`：审查发现的有符号比例调参适配修复及RED→GREEN回归。
- 验收记录本身另行提交；所有任务提交均不含U。

| 文件组 | 实际行为 |
|---|---|
| `metrics.dart`、`metric_rule.dart`（新增） | 五种比例指标、阶段聚合、连续性/覆盖率证据、侧别、持续门控与UNKNOWN |
| `config.dart`、`models.dart`、`typed_evaluator.dart` | 规则校验、逐帧指标、躯干尺度/准备基线、周期内汇总；unknown保持未确认 |
| `shoulder_shrug.dart`、`typed_session.dart` | 支持机位门控、通用反馈开关、肩倾斜序列化复用；当前帧/冻结端点仍用不同数据源 |
| 坐姿/上斜2 action及2 rules JSON | 迁入来源当前默认启停；不修改其他动作或profile |
| `exercise_counter_screen.dart` | 新名称；普通UI隐藏静默规则，debug仅中性观察；沿用errors/eventId与SDK计数 |
| `rule_tuning_dialog.dart` | 隐藏disabled字段；新阈值/恢复比例、持续秒数；保持取消、导出、校验与重启行为，不启用反馈 |
| SDK及App必要测试 | 来源新增断言适配目标readAsset；旧覆盖、四动作worker、选人U、静默FAIL与参数全链路 |
| 五份SDK相关文档 | 修正175°启用、上斜仅计数、unknown替代front、旧覆盖一律无效等过时说法；历史验证明确标为历史 |

路径均相对于上述实施工作区；逐文件清单以`git diff --name-status 6412ce9 HEAD`和E中的`migration-only.patch`为准。

## 规则启停与已批准差异

| 项目 | 坐姿/上斜默认行为 |
|---|---|
| 传统push_extension | 坐姿由启用改为禁用，175°仅保留参数；上斜保持禁用 |
| 传统shoulder_shrug、elbow_height_open | 禁用，不再输出原像素耸肩/旧肘高纠错 |
| push_short | 两动作计算但不反馈；坐姿arm_straightness>=.95，上斜wrist_rise_over_torso>=.15 |
| elbow_rise | 两动作计算但不反馈；最大肘高比例<=.5 |
| shrug_ratio | 两动作计算但不反馈；基线扣除后>.12持续.3秒判错，.06恢复 |
| 不同步、节奏、肩倾斜 | 继续反馈 |

feedback_enabled=false时，FAIL仍保留于active_rules/日志，不生成对应errors；不能将日志FAIL误当成普通UI纠错。合法旧rules覆盖仍完整替换，不自动补齐新增规则，不改写用户文件。action/profile始终使用内置资源。

迁入的是来源当前已存在的unknown、指标有效样本连续性、未完成持续规则UNKNOWN/已确认FAIL、phase_median语义，不是本轮另行改变来源算法；不提供endpoint_median别名。公开计数仍只有completed_reps，共用原周期状态机。

## 验证方法与结果

正式目标测试清除了PEC_FLY_ASSETS，不使用来源资产路径；SDK fixtures仍读取目标`assets/fitness`，没有新建example或引入历史_parity资料。

| 检查 | 修改前 | 迁移后 |
|---|---|---|
| 目标Flutter analyze | 无问题 | 无问题，exit0 |
| 目标Flutter test | 29通过 | 35通过，exit0（含审查新增负值调参回归） |
| 目标SDK analyze | 无问题 | 无问题，exit0 |
| 目标SDK test | 93通过/3失败 | 131通过/相同3失败，真实exit1 |
| 来源外部冻结副本SDK | 补齐只读历史资料路径后127通过 | 不在来源项目执行依赖解析或测试 |
| 确定性SDK对照 | 固定120份原始输入 | 300组比较，0差异，未删除业务字段 |
| 文件保护 | 已保存HEAD/status/补丁/哈希 | 91项原文件哈希、原目标HEAD/status/U均未变化；锁文件无差异 |

来源最初124通过/3失败是外部副本未包含历史资料的验证环境问题，不应称为来源原有失败。补充只读路径后127项通过，18份实际使用历史文件的哈希前后相同；目标的3项则是原本缺历史资料，按用户确认保留。

实际命令（在对应工作区执行，均使用既有运行时，不升级依赖）：

```powershell
# 工作目录：上述实施工作区
$env:PEC_FLY_ASSETS=$null
& D:/Keep/work/1/flutter/bin/flutter.bat analyze --no-pub
& D:/Keep/work/1/flutter/bin/flutter.bat test --no-pub --reporter expanded

# 工作目录：上述实施工作区/packages/pec_fly_sdk
& D:/Keep/work/1/flutter/bin/cache/dart-sdk/bin/dart.exe analyze
& D:/Keep/work/1/flutter/bin/cache/dart-sdk/bin/dart.exe test --reporter expanded
```

完整日志：E的`final-flutter-analyze.log`、`final-flutter-test.log`、`sdk-latest-analyze.log`、`sdk-latest-test.log`。`verify-sdk-baseline.ps1`只在实际失败名称恰为用户接受的3项时接受结果；它不把SDK真实exit1改称全绿。

保留的3项失败：

1. `geometry_differential_test.dart`：typed opening-angle geometry reproduces baseline opening_angles_deg。
2. 同文件：typed elbow-height geometry reproduces baseline elbow_height_geometry。
3. `scale_estimator_differential_test.dart`：typed ScaleEstimator reproduces baseline scale status/width across cases。

缺失`../../_parity/inputs/angle_normal.jsonl`、`real_reference.jsonl`等历史资料，未跳过/删除测试、未补入历史大目录。

确定性对照使用E的`replay_compare.dart`：蝴蝶机/平板与原目标冻结基线在front比较；坐姿/上斜与来源冻结副本在front、left_oblique、right_oblique、unknown比较。10/15/30fps，正常、静止、单侧静止、短缺失、长间断、截断、指标缺失、重复/倒退时间戳、重启均覆盖。保留所有SDK输出字段，仅排序Map键；异常比较类型/消息，不当正常结果。结果见`replay-results.json`与`replay-compare.log`。这证明与对应基线一致，不证明每项规则均可观测或准确。

## 执行决策记录

1. 来源基线仅在外部冻结副本通过只读路径访问历史资料，并哈希前后18份实际文件；不把这些资料迁入目标。若资料期间变化，来源基线失效须重跑。
2. 用户确认目标3项缺历史资料失败不补，本轮以精确匹配既有失败、无新增失败验收，SDK完整命令仍如实报告exit1。代价：这3项历史黄金回归未获当前验证。

## 最终审查

独立审查者`/root/final_migration_review`以全新上下文审查`6412ce9..910fb23`，只读检查代码、文档、证据及项目外探针；未修改工作区，也未冒充重新运行完整测试。结论为无Critical、1项Important、1项Minor；不做第二轮审查，以作者RED→GREEN及完整套件验证修复。

- **Important已修复**：新有符号比例参数误用传统非负校验。真实有效上斜覆盖可载入，但导出出现3个非负数错误，已观察RED；最小修复仅对metric_threshold的threshold/recovery允许有限负值并提供符号键盘，传统字段限制保留，持续时间仍由SDK校验。新页面回归GREEN，证明负值覆盖导出/取消/应用、worker实际参数、静默开关、原覆盖文件不变，0持续时间仍拒绝。修复后Flutter完整35项通过、SDK131通过/相同3既有失败、两侧静态分析干净。
- **Minor延后**：CONFIG.md通用证据段落把断档UNKNOWN泛化到了duration_over。准确语义为max/min/phase_median在有效样本断档时UNKNOWN；duration_over在断档处重置连续计时，完整周期仍可能PASS，已确认FAIL保留。本报告明确此例外，不据此改变来源算法；文档该段待后续修订。

审查暂不判断的项目逐一裁定：

1. **10fps来源限制待用户决定**：源码1秒窗口要求至少12份样本，均匀10fps最多11份，躯干尺度不能锁定。项目外`source-10fps-limitation.dart`使用固定两动作输入复现：均有2次完整计数，但肘高UNKNOWN(insufficient_visibility)、耸肩UNKNOWN(baseline_not_ready)，上斜推出同为UNKNOWN；15/30fps可出结果。来源与迁移代码一致，不属于接线回归，仍是实际功能限制；不能用300组一致声称10fps规则可用。已向用户询问本轮是否接受保留，确认前不改来源算法、不标记最终验收完成。代价：10fps下相关静默观察不可用；若要修复，应单独获准改变算法并补相应回归。
2. **duration_over断档后可能PASS**：保留来源现有策略、重置计时，不擅自统一改为UNKNOWN。代价：证据断档不是所有通用规则的统一拒绝条件，调参/解释时必须考虑该差别。
3. **真人/斜机位/构建/release设备**：遵守已批准范围，仅披露未测；代价：不得据桌面结果发布精度或设备可用性承诺。
4. **历史3项测试**：按用户明确确认不补历史资料；代价同前述决策记录第2项，不新增验收豁免。
5. **U单独提交**：按用户要求持续保留未提交，不为纯HEAD的选人测试而提交U。代价：本轮完整应用测试基于W的HEAD+U运行；未来脱离U集成时须另行保留该修正，不能宣称纯HEAD已包含U。

## 未测范围与回滚

- 未构建APK或iOS；未验证真机相机、模型准确率、移动端性能或系统分享面板。release普通UI过滤未在release设备执行；debug页面路径已有测试。
- 三条比例规则未标定，声明支持斜机位不证明跨机位精度，App仍用front；原profile不变。
- 均匀10fps的躯干比例观察存在上述来源限制，最终接受决定待用户回复。
- 本轮不包括改造计数器、全面清理旧代码、语音/云端接入等范围外工作。

E的`migration-only.patch`为base→最终HEAD（仅M及任务文档），`rollback-migration-only.patch`为反向补丁，不包含U。未来需要集成/回滚时，先核对目标当时HEAD/status及新增编辑，在独立分支执行`git apply --check`检查对应补丁，检查通过后再应用；若发生冲突须人工处理，不允许用reset/clean恢复。也可在已集成分支逐个revert迁移提交（由新到旧），不自动执行、不回退用户U。补丁本轮仅交付，未应用到原目标。
