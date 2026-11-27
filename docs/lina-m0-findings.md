# M0 摸底结论（进行中）

状态：代码映射已完成大半；千问双工能力验证未完成（见第 3 节）。

## 1. 现有代码与方案模块的对应

| 方案模块 | 现有代码 | 结论 |
| --- | --- | --- |
| 感知模块 | `packages/pec_fly_sdk`（纯 Dart 算法）、`lib/fitness/*`、`packages/ultralytics_yolo`（姿态）、`lib/fitness/wrist_*`（塌腕） | 已有。SDK 每帧返回 `completed_reps` 和 `events`，一次动作完成后才给出最终纠错（`feedback_stage == 'final'`） |
| 纠错输出 | `lib/fitness/rep_feedback.dart` 的 `RepCorrection(summary, details, wrist)` | 只在动作完成后产出，没有顶点（peak）事件。方案要求“顶点提前触发”，需确认 SDK 能否给出顶点相位，否则只能在动作结束时触发 |
| 训练页 | `lib/pages/counter/exercise_counter_screen.dart`（1134 行），由 `exercise_detail_page.dart` 打开 | 只有 idle / preparing / running 这类简单阶段，没有方案的状态机、复盘页、演示页和机位页流程 |
| 训练页语音 | `lib/voice/training_speech.dart`（系统 TTS，5 秒冷却，忙时丢弃）；counter 页内没有搜到对它的调用 | 现在训练页基本没有语音。系统 TTS 需移除，方案要求全部走千问 |
| 双工语音模块 | `lib/voice/qwen_realtime_client.dart`（292 行） | 见第 2 节，是改造重点 |
| 凭证 | `lib/api/business/qwen_realtime_api.dart`，`POST /app/qwen/realtime/credential`，临时 Key 最长 30 分钟 | 训练超过 30 分钟必须做会话轮换或续凭证 |
| 唤醒词与语音识别 | `lib/voice/wake_word_service.dart`、`asr_service.dart`（sherpa_onnx 离线） | 可作为意图识别兜底或安全关键词识别，M0 后决定 |
| AI 教练对话页 | `lib/pages/coach/ai_coach_page.dart`，由 `main_shell.dart` 内嵌 | 目前用 `QwenRealtimeClient.askText` 走文字；按住说话录音；失败时回退到 `_localReply` 本地回复；回复用 FlutterTts 朗读。需加电话按钮，去掉本地 TTS |
| 计划、动作库、报告 | `lib/api/business/schedule_api.dart`、`exercise_api.dart`、`plan_template_api.dart`、`workout_session_report_api.dart`，`lib/pages/plan/training_plan_page.dart` | 数据层已有，字段需在 M5 前逐一核对 |
| 用户偏好 | `user_preferences_api.dart`、`models/user_preferences.dart` | 可作为统一记忆里“偏好”的起点，需确认能否存身体近况和摘要 |
| 通话页、提醒来电 | 没有找到 | M7 新建 |
| 状态中心、编排器 | 没有 | M2 新建 |

## 2. 现有 QwenRealtimeClient 的问题

模型名为 `qwen-audio-3.1-realtime-plus`（来自凭证注释，未实测）。

1. **不是流式播放**：`speakPrompt` 把所有 `response.audio.delta` 攒进缓冲，等 `response.done` 才一次性返回整段 PCM。首包延迟等于整句生成时间。这很可能就是“错误识别后五六秒才播报”的原因之一，需在 M1 用延迟日志确认。
2. **没有取消**：没有发 `response.cancel`，也没有清空播放缓冲。
3. **没有工具调用**：`session.update` 里没有 tools，也没有处理工具调用事件。
4. **一次一个请求**：`_pending` / `_audioPending` 是单个 Completer，新请求会覆盖旧请求，不支持方案要求的“先取消再说”。
5. **按住说话**：`turn_detection: null`，录音整段上传后再 commit，没有实时双工收音。
6. **提示词写死在客户端**：`_instructions` 是固定字符串，没有填入统一记忆。
7. **不记录任何延迟**。
8. 音频播放：没有看到 PCM 流式播放依赖（pubspec 里只有 `record`、`flutter_tts`）。M1 需要选一个支持流式 PCM 和清空缓冲的播放方案。

## 3. 千问双工能力验证（未完成）

实测脚本：`tool/qwen_probe.dart`。连接地址 `wss://cn-beijing.maas.qianwenaiapi.com/api-ws/v1/realtime?model=qwen-audio-3.1-realtime-flash`，用永久 Key 直连。一次运行的结果如下。样本很小，延迟只能当参考，不是 P90。

| 事项 | 实测结果 | 结论 |
| --- | --- | --- |
| 连接与 tools | `session.update` 带 `tools`（`type: function`）被接受，返回 `session.created`、`session.updated`，无 error | 通过 |
| 工具调用 | 模型发出 `response.function_call_arguments.delta` 和 `.done`，`.done` 带 `name`、`call_id`、`arguments`（字符串）。用 `conversation.item.create` + `function_call_output` 回传后，再 `response.create`，模型继续生成语音 | 通过，**主方案**。桥接层解析 `.done` 的写法与实测一致。注意回传后必须再发 `response.create` 才会说话 |
| 取消回复 | `response.cancel` 有效：取消后 3 秒内 0 个音频包漏出。服务端用 `response.done`（`status: cancelled`，`reason: client_cancelled`）确认，没有单独的 cancel 事件 | 通过。桥接层已有的 `response.done` 处理会走结束流程，需要区分“被取消”和“正常结束” |
| 取消后立刻重发 | 取消后马上 `response.create`，首包 821 ms | 参考值 |
| 显式 `response.create` 到首包 | 5 个样本：739、747、1044、1146、1170 ms，中位 1044 | **已经贴近 1200 ms 预算，还没算蓝牙、AudioSink 重新初始化和感知到发观察的时间**，M1 延迟目标有风险 |
| 关闭 VAD 后收音 | `turn_detection: null` 下只推音频，0 个自动 response；commit 后有 `input_audio_buffer.committed` 和 `conversation.item.input_audio_transcription.completed`，也没有自动 response | 通过：可以只收转写不自动回复。静音没产生文字，真实语音需再测 |
| 目标模型 | flash 可以用永久 Key 连上。后台下发的临时凭证是否允许连 flash 仍未验证 | 待验证 |
| 单会话时长与上下文上限 | 没有测 | 未验证 |
| 千问文字模型工具调用 | 没有单独测；文字对话走同一个 realtime 通道，机制相同 | 推断可用，未单独验证 |

## 4. 对后续里程碑的影响（初步）

- M1 要重写 `QwenRealtimeClient`：流式接收和播放音频、取消、单一发声槽、延迟日志、工具调用、泄露检测。需新增流式 PCM 播放依赖。
- 感知模块目前只有动作完成后的最终纠错，没有顶点事件。若 SDK 无法提供，“顶点提前触发”改为“动作结束触发”，延迟预算要重算。
- 训练页现有流程比方案简单，M2 需要新增演示页、机位页、复盘页和状态机，并把 `TrainingSpeech`（系统 TTS）从训练和对话页移除。
- 凭证 30 分钟上限与“一次训练可能超过一小时”冲突，会话轮换需要同时处理凭证续期。

## 5. 不读系统内容（已写入方案）

当前客户端没有把日志送进会话，但也没有任何防护。方案第 7.2 节第 11 条和提示词已加入防泄露要求，M1 实现泄露检测。
