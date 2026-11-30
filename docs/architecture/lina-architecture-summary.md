# Lina 架构图阅读说明

## 交付物

- 当前模块/边界图源：`docs/architecture/lina-current-architecture.dot`
- 目标架构图源：`docs/architecture/lina-target-architecture.dot`
- 训练流程差距图源：`docs/architecture/lina-training-flow-gap.dot`
- 证据索引：`docs/architecture/lina-architecture-evidence.md`
- 可视化报告：Canvas artifact `lina-architecture.canvas.tsx`（本目录外的 Qoder Canvas artifact 目录）

## 最新三份附件说明（2026-11-30，第三版，当前权威）

用户最新提供三份文档：工程开发文档 v1.2、Prompt 最终整合版、后端配合清单（详细版）。核心目标（8 状态、官方 AEC、附件 Prompt、/api/v1 契约、视频复盘、安全隔离）不变。相对上一版的变化：

- **§11 升级为「配置热更新机制」**：不再只是"可后续考虑"，而是带明确要求的章节——配置带 version；启动、进入训练前、建立语音会话前拉取；失败继续用旧缓存、不阻塞用户；新字段向后兼容；优先热更规则阈值/Prompt/动作配置；YOLO 模型本体与客户端核心逻辑不热更。示例配置含 `force_pause_errors=6 / warning_errors=4 / confidence_min=0.6`。
- **新增第三份《后端配合清单》**：补充 `DELETE /api/v1/memory/{item_id}`（工程文档 §5 未列）；plan/today 返回 suggested_weight/weight_range/reason/note；config/rules 含错误-关节映射（对应复盘骨骼线高亮）；主动电话由后端定时调度、记录呼叫结果、配合推送（当前客户端为本地通知调度）。
- Prompt 与上一版完全一致，无变化。
- 文档瑕疵：两个 §12；交付标准子节仍编号 10.1-10.4；§11 热更新已写成机制要求，但 §12 表格仍标"非当前必须"——**热更新是否本期必做需用户确认**。
- 明确不做复杂多级降级策略；观测监控、端侧模型版本管理仍为非必须。

## 阅读顺序

1. 先看当前模块图：入口 → 训练编排 → 感知 / 语音 → 数据 / 提醒 → 外部后端与 Qwen。
2. 再看训练流程差距图：左侧当前主路径，右侧文档目标 8 状态，中间菱形为关键缺口。
3. 对照证据索引确认每个节点/边的 sourceRefs 与置信度。

## 关键结论

- 当前正式链路是 Flutter 端侧识别 + Dart WebSocket 千问实时语音 + 本地优先记忆 + 本地通知提醒电话。
- 与两份附件相比，主要差距集中在：8 状态机、附件 Prompt、工具名/集合、4/6 连续错误阈值、官方 SDK AEC、`/api/v1/**` 契约、会话快照恢复、视频上传/复盘。
- 记忆后端同步客户端已就绪但默认关闭；训练档案只读；无训练录像/上传/回放。
- 骨骼线控制需真机确认：App 未显式关闭 overlays，Android 原生默认 true。
- 当前 Prompt 仍含“戴着耳机”，与附件禁止项冲突。

## 过滤与不确定性

- 图中只画正式路由和有调用证据的模块；PoseVoicePage、离线唤醒/ASR、TrainingSpeech、未接线的 compareBuilder 单独标为未接线/示例。
- 虚线表示默认关闭、未接线、文档目标或待确认；不表示已验证运行时行为。
- 未运行测试、未真机验证、未安装 Graphviz；详见证据索引第 4 节。