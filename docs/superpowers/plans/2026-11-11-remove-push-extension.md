# Remove push_extension Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking. 用户已批准上述明确移除方案并要求执行，沿用当前会话直接实施。

**Goal:** 完整移除传统推出肘角功能，保留计数及其他规则，拒绝重新启用的旧覆盖。
**Architecture:** 在现有配置/评价器/序列化/训练页移除专用逻辑，不新建框架。三份推胸JSON与SDK同批变更；旧覆盖由既有加载器回退。
**Tech Stack:** 既有Flutter/Dart，无依赖变化。
**Spec:** `C:/Users/ASUS/.codex/worktrees/sdk-incremental-migration/fullter_-li-na/docs/superpowers/specs/2026-11-11-remove-push-extension.md`

## Global Constraints
- 工作区W=`C:/Users/ASUS/.codex/worktrees/sdk-incremental-migration/fullter_-li-na`，原目录T及来源只读。
- Base=b4c6e4e；用户U保持未提交，只提交本轮训练页标签删除，不能混入U。
- 保留push_short静默状态、周期参数、几何共享函数、蝴蝶机/平板既有计数。仅平板rules删除旧占位，其余配置不变。
- 旧启用push_extension含通用规则伪装必须拒绝；旧disabled占位不计算，其他旧规则仍可覆盖。
- 不补资料到W，不改10fps算法、不改锁文件、不自动集成/删除工作区。

## Review Focus
1. 缺旧占位仍可创建四动作，推胸不能误用push_short为range计数门槛。
2. 旧覆盖启用规则（含metric_threshold伪装）拒绝，用户文件不改写，回退三条静默新规则。
3. 合法旧覆盖仅启用传统肩部/同步仍生效，不自动补新规则；disabled旧占位不能执行。
4. 蝴蝶机打开角度边界及独立侧别证据保留；不误删共享几何。
5. 专用row字段/活动规则删除不改变计数、errors、其他字段；U不误提交。

### Task 1: 原子移除及全链路回归

**Files:** SDK `lib/src/evaluator/{config,models,typed_evaluator}.dart`、`lib/src/session/typed_session.dart`；三推胸rules JSON；训练页label及调参入口；`test/chest_press_test.dart`、App `test/fitness/fitness_action_test.dart`、`test/counter/fitness_tuning_test.dart`；相关SDK doc/CONFIG、ADDING_ACTIONS、API、PROTOCOL及LIMITATIONS必要说明。

**Interfaces:** Consumes当前SDK/配置、既有FitnessAction加载器及用户U；Produces无传统推出角度功能的相同会话API，旧启用规则ConfigError，其他结果行为保留。

- [x] 写SDK删除契约测试：四配置去掉push_extension仍可创建；enabled旧对象及同名metric_threshold都拒绝；默认资产无对象；无extension_angles_deg；同步计数仍成立。App测试覆盖旧启用文件回退/文件字节不变、合法肩部旧覆盖、UI无角度入口。
- [x] 跑RED：`dart test test/chest_press_test.dart`及`flutter test --no-pub test/fitness/fitness_action_test.dart test/counter/fitness_tuning_test.dart`。Expected新契约失败（旧逻辑仍接受/缺占位拒绝），不得把编译失败当RED。
- [x] 按spec移除专用逻辑、三JSON、UI标签；保留共享打开角度算法，旧启用名在通用解析前拒绝。更新旧专用测试与当前文档，历史报告标明已被后续退休变更取代。
- [x] 跑GREEN同上；额外`dart test test/opening_angle_test.dart test/geometry_differential_test.dart`缺资料失败保持记录。用项目外固定120输入比较移除前后300次对照，仅显式允许删除字段/禁用占位及ready变化，不删除errors/successes计数。
- [x] 完整验证：`flutter analyze --no-pub`、`flutter test --no-pub`；SDK `dart analyze`、`dart test --reporter expanded`。Expected App全绿，SDK只有原3资料失败；外部18资料副本完整SDK全绿。检查git diff --check、锁、原目录及U哈希。
- [x] 独立提交（不含U）；完整任务验证命令使用本轮外部verify-all.ps1，明确报告3既有失败而非全绿。
- [x] 新鲜独立审查base..HEAD；Important以RED→GREEN修复，Minor登记，交付真实测试/回滚/未测范围，不自动集成。
