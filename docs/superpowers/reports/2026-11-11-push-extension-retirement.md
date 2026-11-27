# push_extension 彻底移除交付记录

## 范围与位置

用户已明确批准彻底移除传统推出肘角评价，不再采用该规则。

- 工作区：`C:/Users/ASUS/.codex/worktrees/sdk-incremental-migration/fullter_-li-na`。
- 分支：`codex/sdk-incremental-migration`。
- 原目标：`D:/Keep/work/1/fullter_-li-na`，未改动；来源项目始终只读。
- 功能提交：`6c7fdcc1d78c19b8b8aba56a739f89672e49ada2`，基于`b4c6e4ed0eb57a2272cb2546e7eb53041355dcbd`。
- 本轮证据E：`C:/Users/ASUS/Documents/ChatGPT/Keep/sdk-migration-design-2026-11-10/push-extension-removal-2026-11-11`。

## 已移除与保留

移除三种推胸内置JSON中的push_extension对象、专用175°校验/几何采样/端点评价/确认等待、HistoryRow.extensionAnglesDeg、row.extension_angles_deg、专用UI标签和调参入口。启用旧规则明确抛ConfigError，App沿用原加载器回退完整内置配置，不自动改写覆盖文件，不把旧规则偷偷转换成push_short；同名metric_threshold亦不能绕过拒绝。

保留push_short及其静默状态、其他规则、计数口径及原状态机。共享elbowAngles、openingAngleSummary和蝴蝶机opening_angles_deg保留；geometry.dart、四份action/profile、蝴蝶机rules、worker、锁文件均无修改。仅平板rules删除退休占位，平板仍仅计数。

## 明确记录的输出变化

1. 默认规则结果不再含push_extension的DISABLED条目。
2. 推胸row不再输出extension_angles_deg；row.close_range_ready保留键，值为false。
3. normalization.amplitude_rules_ready不再有push_extension键。
4. 其他字段、events、errors、successes、completed_reps不应变化，不因新规则FAIL扣减计数。

## 验证

先观察删除契约RED：原实现仍接受启用旧规则；旧覆盖改同步阈值后实际加载.123，而期望拒绝回退.3。修复后新契约及相关全链路GREEN。

| 验证 | 实际结果 |
|---|---|
| SDK聚焦：chest_press、opening_angle、metric_rule | 101通过 |
| App聚焦：fitness_action、fitness_tuning | 21通过 |
| 完整Flutter analyze/test | 无问题；36通过，exit0 |
| 完整SDK analyze/test（实际工作区） | 无问题；134通过/原有3项缺历史资料失败，真实exit1 |
| 当前SDK项目外副本精确补18份历史资料 | 137全部通过，exit0；静态检查无问题 |
| 固定输入移除前后对照 | 300组，0项非预期差异 |
| 原文件保护 | 91项原来源/目标文件哈希不变，原目标HEAD/status/U不变 |

SDK原有失败仍是geometry_differential_test.dart的两项历史几何对照及scale_estimator_differential_test.dart的一项历史尺度对照；未跳过或删除测试，未把_parity迁入实际工作区。项目外副本使用当前SDK及目标资产，锁文件内容不变，不访问假example目录。

完整测试实际使用既有运行时：`D:/Keep/work/1/flutter/bin/flutter.bat analyze --no-pub`、`test --no-pub --reporter expanded`；SDK目录使用`D:/Keep/work/1/flutter/bin/cache/dart-sdk/bin/dart.exe analyze`及`test --reporter expanded`。PEC_FLY_ASSETS在验证时清除。完整执行脚本为E的verify-all.ps1，日志包括flutter-analyze/test、sdk-analyze/test、history-analyze/test、replay.log。

回放用移除前冻结SDK/资产与当前SDK/资产分别读取同一120份输入（10/15/30fps、正常/静止/单侧/短缺失/长间断/指标缺失/截断/重启/重复与倒退时间戳），四动作共300次比较。只在期望基线上按上述退休输出变化转换，且断言被删除规则只能DISABLED、extension字段只能null；不删除errors或其他业务字段。蝴蝶机无任何转换。

## 执行裁定

- **禁用历史占位**：沿用未知禁用条目策略，enabled=false的旧占位可读取、仅DISABLED，不执行任何旧算法；其他合法旧覆盖仍完整替换。代价：旧文件日志可能仍列出这个禁用名称，不代表功能保留。启用该名称一律拒绝。
- **退休元数据**：专用字段及amplitude_rules_ready旧键随功能移除，close_range_ready明确false。代价：依赖旧字段/旧键的外部消费者需要适配，不能声称整个协议字节完全不变。

## 独立审查

审查者`/root/review_push_extension_retirement`以全新上下文只读审查`b4c6e4e..6c7fdcc`，包括实现/调用方/测试、用户U隔离、设计裁定及回放证据。结论：**无Critical、Important或Minor问题，Ready to merge: Yes**；这不授权自动合并。审查者未重新运行会写缓存的测试，检查时最后一轮Flutter日志仍在写入，因此未冒充确认该轮完成；之后作者task-done完整复测已结束，结果如上。

审查暂不判断的行为由作者逐一裁定：

1. **10fps准备限制**：保留来源现状，不因退休扩大算法改动。代价：相关躯干比例在均匀10fps下仍可能持续UNKNOWN，不能据此次通过宣布可用。
2. **向W导入历史资料**：继续遵守用户此前接受3项失败的决定，不补入工作区，只在外部副本验证。代价：实际SDK完整命令仍exit1，不能称工作区全绿。
3. **APK/设备相机/release设备/真人准确率**：仍不纳入本次交付。代价：桌面测试不证明这些平台与实际纠错表现。
4. **用户U的独立正确性**：只保护其内容、排除提交，并通过既有真实页面回归，不把U当此次新实现或另作全面审查。代价：U需用户另行提交/评审，HEAD本身不包含该修正。
5. **绕过公开配置入口的内部调用**：只承诺PecFlySession.createSession/validateConfig入口执行退休拒绝；内部实现类型不作为支持契约扩展。代价：内部直调方需自行适配并改用公开入口，不能依赖旧内部能力。

没有延后Minor问题，也没有新增算法修复。所有裁定与完整命令结果另存E的execution-ledger.md。

## 用户修改与回滚

原目标训练页SHA256仍为`ee42f49af9d30be83730afcc29993021b2ab3a70556fea3afa905807bfb1b410`；W的用户选人修正U保持未提交。本轮提交该页面仅删除一行退休规则标签，剩余U的全部补丁hunk与原目标相同；没有提交U。

只保留隔离分支交付，不自动推送、合并、覆盖回原目标或删除工作区/证据。E的removal-only.patch和rollback-removal-only.patch分别为本轮前向/反向任务补丁，不含U。未来回滚可在核对当时修改后revert功能提交，或先git apply --check反向补丁，再由用户决定应用；不执行reset/clean，不自动回滚。

## 未测与未改

未构建APK/iOS、未做真机相机/模型/准确率或release设备验证。来源均匀10fps躯干尺度准备限制未修复，此次移除不等于确认该限制可以接受；此前迁移的待确认事项仍独立保留。不做无关重构或其他规则启停调整。
