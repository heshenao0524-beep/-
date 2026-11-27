请对「聆悦」Flutter App 的 AI 教练 Lina 做一次端到端的全局只读验收。

背景：真机上反馈过两类问题：语音下达指令后工具没有被调用，实时语音有时卡住无法继续交互。两类故障是否同源尚不明确。请先复现和定位，再完成全局验收。

约束：
- 本轮不修改代码、Prompt、配置、依赖或测试，不新增关键词路由、固定话术、本地 TTS 兜底或埋点。
- 以实际可达的页面、调用链和运行证据为准。`docs/lina-realtime-coach-plan.md` 等设计文档只代表设计意图，不能当作已实现的证据。
- 无法复现或证据不足的，标为「待验证」，继续其余检查。
- 不记录原始音频、完整对话或记忆原文。不擅自清数据、卸载应用或改动真机账号数据。

## 0. 先建立事实清单（只读代码，不下结论）

请先核对并写出下列事实，后面的检查都基于它。

1. 入口与路由：从 `lib/app` 和 `lib/pages` 找出所有真实可达的教练相关页面，并标明从哪里能进入。重点：
   - `lib/pages/call/call_page.dart`（主动呼叫）
   - `lib/pages/call/reminder_host.dart`、`incoming_call_dialog.dart`（提醒来电）
   - `lib/pages/session/session_page.dart`（训练中的教练）
   - `lib/pages/coach/ai_coach_page.dart`（文字聊天）
   - `lib/pages/work/pose_voice_page.dart`、`lib/pages/counter/exercise_counter_screen.dart`、`lib/pages/session/demo_page.dart`：确认是否仍可达。不可达的标为遗留代码，不纳入验收，但要说明。
2. 模型与会话：各入口各自使用哪个客户端（`QwenRealtimeClient`、`QwenRealtimeBridge`、`CoachSession`、`CallSession` 等）、凭证从哪取（`/app/qwen/realtime/credential`，临时凭证最长 30 分钟）、Prompt 来源（`coach_prompts.dart`、`persona_prompts.dart`、`reminder_brief.dart`）。不要假定四个入口共用同一会话、Prompt 或工具集。
3. 工具注册表：逐入口列出实际注册给模型的工具。
   - 训练：`lib/coach/coach_tools.dart`（start_set、pause_training、resume_training、end_set、correct_rep_count、dispute_error、record_weight、start_review、set_rest_time、finish_training、save_preference、save_body_status）
   - 电话：`lib/call/call_tools.dart`（get_plan、postpone_training、change_preferred_time、save_preference、save_body_status、end_call）
   - 文字聊天：`memoryToolSchemas` 与 `chatPlanToolSchemas`（`lib/call/plan_tools.dart`）
   同名工具（如 save_preference、save_body_status）在不同入口的参数、校验和落库是否一致，要单独核对。
4. 语音出口：全工程所有能让用户听到声音的路径。包括实时模型音频（`pcm_player_sink.dart`、`audio_sink.dart`）、`flutter_tts`（`lib/voice/training_speech.dart`、`asr_service.dart`）、铃声（`ringer.dart`）、本地通知。确认 `TrainingSpeech` 是否被任何页面实际引用。
5. 麦克风与播放的占用：`voice_slot.dart`、`speech_gate.dart`、`connection_supervisor.dart`、`wake_word_service.dart`（sherpa-onnx 离线唤醒）、`record` 与 `flutter_pcm_sound`（本地修改版，含回声消除）之间谁占用谁、何时释放。

## 1. 优先排查真机故障

### A. 工具无法通过语音调用
- 每个案例记录：入口、训练状态（准备、倒计时、组中、休息、复盘、暂停）、用户原话、预期工具、实际结果。同一入口同一状态下，找一个能成功的工具作对照；同一意图换几种自然说法，不只测工具名或固定句式。
- 沿链路找第一处断点：麦克风采集和上行 → 模型处理 → 本会话实际注册的工具 → 模型发出调用 → `onToolCall` 收到并解析 → 参数、状态机、确认校验（`training_state_machine.dart`）→ 执行 → 按调用 ID 回传结果 → 模型继续回复。
- 区分以下类型：未注册、已注册但模型未调用、事件或参数解析失败、因训练状态被合理拒绝、执行失败或超时、结果未回传或 ID 关联错误、执行成功但后续语音没有出来。合理拒绝不算故障；模型口头说「好了」不算执行成功，要以计时器、计数、状态或存储的真实变化为准。
- 特别核对：`end_set` 与 `correct_rep_count` 在 `dispute_error` 之后的先后；`set_rest_time`（如「再给我半分钟」）是否真的延长了休息倒计时；`finish_training` 是否要求确认以及确认如何传递。

### B. 实时语音卡住
- 在三个语音入口（主动呼叫、提醒来电接听后、训练中）分别检查，并区分：教练听不到用户、用户听不到教练、界面一直等待、挂断后无法重新建立会话。
- 按同一时间线对照：麦克风采集、WebSocket 连接与心跳、说话开始和结束、模型回复、工具调用与结果、音频入队与播放结束、超时、挂断和资源释放。记录最后一个正常事件、应出现但没有出现的下一个事件，以及还能否打断、挂断、重连。
- 优先检查这些场景：
  1. 工具调用后：异常、取消、超时时是否缺少终态回传，导致模型一直等结果。
  2. 用户打断（barge-in）时：播放队列是否清空、是否回声自激。
  3. 挂断后立即重拨，以及接听提醒来电后挂断再拨。
  4. 临时凭证接近 30 分钟时：是否提前刷新，过期后是 UI 无反应还是能重连。
  5. 训练语音进行中触发提醒来电（`incoming_call_watcher.dart`、`reminder_host.dart`）：是否抢麦克风、叠加播报或串用上下文。
  6. App 切后台、锁屏、蓝牙耳机切换、来电或系统通话打断后的恢复。
  7. `leak_detector.dart` 或 `speech_gate.dart` 误拦截，导致教练该说的话被吞掉。
- 这些只是排查假设，不是预设结论。日志不足时，只列出最少需要补采的事件，本轮不擅自加埋点。

## 2. 分别追踪四个实际入口

不要假定入口之间共用模型、会话、Prompt、工具权限或上下文。每个入口走：触发 → 会话建立 → 麦克风 → 模型首句与后续 → 工具 → 音频播放 → 结束与资源释放。

1. 主动呼叫教练（`call_page.dart`、`call_controller.dart`、`call_session.dart`）。
2. 提醒电话：`reminder_planner`、`reminder_scheduler`、`flutter_local_notifications`（含 Android 精确闹钟、iOS 权限）→ 铃声或来电界面 → 接听、拒接、错过。区分「系统来电提示」与「教练会话」，核对每个分支是否建立会话、开启麦克风、播放教练语音。同时核对 `reminder_settings_page` 的设置是否真的影响调度，以及 `preferred_time` 接口与 `change_preferred_time` 的关系。
3. 训练中的教练：进入训练 → YOLO 姿态识别与 `pec_fly_sdk` 提供的组次、计数、动作错误 → `CoachOrchestrator` / `SpeechGate` 决定是否开口 → 模型选工具 → App 校验执行 → 结果回传 → 语音。本轮走通一条代表性场景：休息时说「再给我半分钟」，核对计时是否延长、教练反馈是否准确。另外核对：非组中状态不会把动作错误发给教练；演示、机位、复盘休息期间不说话；报数以系统数字为准。
4. 文字聊天（`ai_coach_page.dart`）：输入框 → 模型请求 → 工具调用与回传 → 消息渲染。核对哪些教练气泡来自模型，哪些由客户端直接插入（欢迎语、`ChatInbox` 里的提醒摘要、`_NoticeCard`、`_SuggestionButton` 点击后的预设问题）。

从实际音频出口和教练气泡的渲染点反查来源，覆盖正常、失败和降级路径。

## 3. 模型与 App 的职责边界

- 模型负责意图理解、追问、是否调用工具、自然表达。检查 `lib/coach` 与 `lib/call` 下的关键词、正则、本地意图匹配是否绕过模型、抢先执行或代替模型回复。
- 所有教练语音必须由实时模型直接输出音频，文字教练回复必须由模型生成。不允许本地 TTS、预录话术、固定回退播报，也不允许把 App 预写的台词交给模型照念。铃声、加载、离线、重试可以是系统提示或固定 UI 文案，但不能冒充教练回复。
- 重点核对 `lib/coach/safety_keywords.dart`（疼、痛、头晕等关键词兜底）：它触发后做了什么。设计允许它作为安全护栏，但要确认它只是触发「停止建议」与状态保护，还是直接播放了本地话术；对否定句（「不疼」「没受伤」）和口语（「痛快」）是否误触发。
- 核对 `flutter_tts` 与 `TrainingSpeech` 是否仍在任何路径上出声。若只是未引用的遗留代码，标为遗留并建议清理，不判为故障。
- 逐入口核对已有工具：定义 → 实际注册 → 校验与执行 → 回传 → 模型回复。特别检查失败、取消、等待确认时，教练是否会误报成功。
- 核对「教练不读系统内容」：观察消息、工具调用与返回、状态名、错误码、调试日志是否可能进入语音或气泡；`leak_detector.dart` 的覆盖范围和误报。

## 4. 本地记忆、成长档案与聊天历史

- 分别追踪谁写、谁读、何时读写、存在哪里、按什么标识关联。区分会话内存、`SharedPreferences` 中的 JSON、独立文件和 API 传输的 JSON。看不到后端存储的，标为未验证。
- 涉及模块：`lib/memory/*`（`MemoryProvider`、`MemoryService`、`LocalMemoryStore`、`SyncedMemoryStore`、`RemoteMemoryStore`、`growth_profile.dart`、`session_summary.dart`、`profile_loader.dart`）、`ChatInbox`、`memory_page.dart`、`training_records_page.dart`、`body_metrics_page.dart`、`user_preferences_page.dart`、`workout_session_report_api.dart`。
- 确认「教练记忆」与「成长档案／训练记录」是同一数据源、同一次训练分别保存，还是没有联动。不能因字段相似或都是 JSON 就认定是同一份。
- 隐私要求：教练长期记忆只保存在本机，不上传、不做云端持久化、不跨设备同步。
  - 这是已确定的产品决策：记忆只存本机，不同步后端。代码里仍留有同步路径：`MemoryProvider.syncWithBackend`（默认来自 `--dart-define=LINA_MEMORY_SYNC`，默认 false，另有运行时 `setSync`）、`SyncedMemoryStore`、`RemoteMemoryStore`、`MemoryApi`。请核对：发布构建下它是否一定关闭、全工程是否有调用 `setSync(true)` 或打开该开关的位置。凡是可能打开同步的入口，都列为问题，建议删除。`docs/lina-memory-api.md` 描述的后端同步方案已不采用，不能把它当作需求依据。
  - 检查记忆原文或摘要是否通过其他途径离开本机：发给云端实时模型的 Prompt 与工具结果、训练报告上传（`workout_session_report_api.dart`）、日志（`logger` 脱敏范围）、埋点、系统备份。临时发给云模型与云端持久化要分开报告，前者也要标注是否符合产品预期。
  - 核对「清除全部记忆」是否清干净本机副本和内存缓存，换账号和退出登录（`MemoryProvider.reset`）后是否会串到下一个用户。
- 对比四个入口实际能读取什么：训练状态、工具结果、对话历史、本地记忆、成长档案。区分「共享数据」与「共享会话」，不假定从电话切到训练或聊天后能接着聊。

## 5. 其他需要顺带核对的项目

- 权限与降级：麦克风、通知、精确闹钟、相机被拒绝或中途撤销时，各入口的表现，是否有明确提示，是否会卡在加载。
- 网络：弱网、断网、凭证接口失败（`/app/qwen/realtime/credential`）、WebSocket 中断后的重连与用户提示；模型不可用时不得用本地教练语音顶替，但安全保护仍应独立执行。
- 资源：长时间训练的屏幕常亮（`screen_awake.dart`）、唤醒词与实时会话是否同时占麦克风、挂断后相机、麦克风、播放器是否全部释放。
- 日志隐私：确认日志不含 token、验证码、记忆原文和完整对话。

## 6. 交付报告

1. 故障表：入口及状态｜复现步骤｜预期与实际｜第一处断点或最后一个正常事件｜运行证据｜影响范围。
2. 四个入口的链路对照表：触发方式｜会话起止｜输入与输出｜注册工具｜数据源与共享范围｜失败与降级行为。
3. 工具对照表（工具名｜所属入口｜参数校验｜状态限制｜是否需确认｜回传｜实测结果），以及记忆、成长档案、聊天历史的数据流表（写入方｜读取方｜存储位置｜是否离开本机）。
4. 按优先级列问题，每条附文件路径和行号、触发条件、用户影响、最小修复建议。优先标出：语音卡死、工具无法调用或误报成功、本地话术绕过模型、记忆离开本机、会话串线、麦克风或播放资源未释放。
5. 每条结论标注证据等级：「代码已核对」「现有测试已覆盖」（可参考 `test/` 下对应目录）「真机已复现或验证」「待验证」。没有运行证据的不写成已通过；无法真机验证时，给出可复现步骤和需要的日志。

本轮只交审计报告，不直接修复，不展开完整的训练交互专项测试。
