# 职责边界 — 算法 / 移动端 / 前端 / 后端

## 算法 SDK（`pec_fly_sdk`，纯 Dart）
负责：配置解析与校验；几何/统计/滤波/观测质量；四动作特征提取、共用阶段切分、进度与计数；传统规则与metric_threshold判断、连续证据及UNKNOWN；
会话编排与结构化结果。

不得：依赖 Flutter / BuildContext / Widget / 平台通道 / rootBundle；访问相机、网络、文件系统、播放器、
语音或系统存储；包含 API 密钥、模型权重、设备日志或固定音频；通过全局可变状态共享训练数据；读系统时钟
决定运动结果。相同配置 + 相同帧序列 → 相同结果。

## 移动端适配层（Flutter App，本项目 `lib/fitness/`）
负责：相机与姿态推理接入；模型输出适配与坐标变换；人物选择/跟踪（`TrainerLock`）；配置资产读取
（`FitnessAction`、rootBundle）；承载 SDK 会话的长期 isolate（`FitnessWorker`）；界面、文案、语音与训练
记录。薄适配层 `fitness_session.dart` 把 SDK 结果桥接成 App 既有消费的 Map。最终反馈文案与语音优先级在
此决定，不在 SDK。

## 前端（UI / 教练）
负责：渲染骨架/叠加层；显示规则结果与计数；AI 教练上下文，它把 `active_rules`
（单位/指标/阈值/结果）当作数据消费——绝不接收原始关键点。事件去重用 SDK 的稳定 `eventId`。实时错误从 SDK errors 读取，不从 active_rules 推断；训练页只在动作完成后显示 SDK completed_rep_corrections，其中可以包含仅观察指标的最终 FAIL。仅观察项不生成实时提示、不触发语音。调参只编辑启用规则的有效参数，仍由SDK校验，不自动开启反馈。

## 后端
本 SDK 不引入任何后端。规则计算留在设备端。（App 既有的可选在线 AI / TTS 功能保持不变，不在本 SDK 范围。）

## 为什么这样切分
SDK 是确定性、可测试的判定核心；一切非确定性或平台相关的东西（采集、推理、isolate、资产、音频、UI）都留
在它之外。这正是 SDK 能在纯 Dart VM 中运行、可回放、可独立测试的原因。
