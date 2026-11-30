# Lina 架构图证据索引

范围：只读梳理 `/Users/heshenao/lina` 当前 Flutter 客户端，对照两份用户附件标出当前 / 目标 / 待确认。未修改业务代码。

## 1. 目标需求证据（用户附件）

| ID | 目标要求 | sourceRefs | 置信度 |
| --- | --- | --- | --- |
| T-STATE | 8 状态：Prepare_Demo / Prepare_CameraGuide / Prepare_ReadyCheck / Prepare_Countdown / Guiding / Resting / ForcedPause / Completed；不得跳过或新增 | `AI健身应用-工程开发文档-1.md` §2 L41-54 | 高 |
| T-SKELETON | Guiding 一律不渲染骨骼线；仅复盘回放已上传视频时渲染并高亮错误关节 | 同上 §0 L15、§3.2 L66-69 | 高 |
| T-REP | 有效重复=完整阶段+置信度阈值+可选严重错误不计次 | 同上 §3.1 L60-64 | 高 |
| T-ERR | 连续错误 4 预警 / 6 ForcedPause，阈值可配置 | 同上 §3.3 L71-74 | 高 |
| T-AEC | 官方 SDK 端侧 AEC：audio_update_manually / updateRefAudio / nui_push_reference_data / play_start / play_over / smart_turn_v2；禁止戴耳机提示（附件仍写 NUI SDK；当前已替换为纯 Dart WebSocket + 系统 AEC，见 C-VOICE / C-AEC） | 同上 §0 L18、§3.4 L76-85 | 高 |
| T-PROMPT | 必须使用附件完整 Prompt，不得修改核心约束 | 同上 §0 L19、§6 L160；`Lina实时指导Prompt最终版-1.md` L8-96 | 高 |
| T-TOOLS | 至少 adjust_weight / skip_action / end_session / pause / resume | 同上 §6 L161 | 高 |
| T-API | `/api/v1/**` 17 个接口；Token 鉴权；video_consent / memory_enabled 检查 | 同上 §5 L131-153、§7 L168-175 | 高 |
| T-SNAPSHOT | 会话快照字段固定；本地持久化与恢复；App 被杀后提示恢复 | 同上 §4.3 L114-127、§8 L184 | 高 |
| T-VIDEO | 视频上传前检查 video_consent；短时效签名 URL；复盘回看 | 同上 §5 L146-148、§7 L172-173 | 高 |
| T-HOTUPDATE | 配置热更新：规则阈值/Prompt/动作配置带 version；启动、进入训练前、建立语音会话前拉取；失败用旧缓存不阻塞；新字段向后兼容；YOLO 模型本体与核心逻辑不热更 | 最新工程文档 §11 L211-257（2026-11-30 第三版附件） | 高 |
| T-BACKEND | 后端配合清单：新增 `DELETE /api/v1/memory/{item_id}`；plan/today 含 suggested_weight/weight_range/reason/note；config/rules 含错误-关节映射；主动电话由后端定时调度+呼叫结果记录+配合推送 | 《后端配合清单（详细版）》§2 L19、§6 L40-42、§7 L45-46、§8 L48-51（第三份附件） | 高 |

## 2. 当前架构证据（代码）

| ID | 当前事实 | sourceRefs | 置信度 |
| --- | --- | --- | --- |
| C-ENTRY | 正式入口：MainShell 四 Tab；HomePage / ExerciseDetailPage → SessionPage；AiCoachPage 主动拨打；ReminderHost → CallPage | `lib/pages/shell/main_shell.dart:43-59`；`lib/pages/home/home_page.dart:266`；`lib/pages/home/exercise_detail_page.dart:373`；`lib/pages/call/reminder_host.dart:316` | 高（路由/实例化证据） |
| C-STATE | 当前 TrainingState 10 状态 + allowedTransitions；页面阶段 SessionStage{demo,inSet,forcedReview,rest,done} 并行 | `lib/coach/training_state.dart:2-13,85-137`；`lib/coach/session_plan.dart:56-71`；`lib/coach/session_flow.dart:28,59-131` | 高 |
| C-RUNTIME | CoachRuntime.start 创建状态机、QwenRealtimeBridge、Orchestrator、CoachSession、ConnectionSupervisor；失败则无教练继续 | `lib/coach/coach_runtime.dart:161-247` | 高 |
| C-TOOLS | 当前训练工具：start_set / pause_training / resume_training / end_set / correct_rep_count / dispute_error / record_weight / start_review / set_rest_time / finish_training / save_preference / recall_exercise_history / save_body_status | `lib/coach/coach_tools.dart:6-139` | 高 |
| C-PROMPT | 当前训练 Prompt 为“AI自主判断”重写版；L51 仍写“戴着耳机” | `lib/coach/coach_prompts.dart:44-112`，尤其 L51 | 高 |
| C-ERR | 强制复盘由模型工具 start_review 触发，每组最多一次；连续错误计数仅 UI 展示；无 4/6 硬阈值 | `lib/coach/coach_tools.dart:62-66`；`lib/coach/coach_session.dart:365,403`；`lib/pages/session/session_page.dart:1006`；`lib/pages/session/live_overlay.dart:344-346` | 高 |
| C-VISION | YOLOView → FitnessWorker isolate → pec_fly_sdk → SdkPerceptionAdapter → CoachSession；有效重复由 SDK complete_reversal_confirmed / complete_settled_return 计数 | `lib/pages/counter/exercise_counter_screen.dart:1294-1323`；`lib/fitness/fitness_worker.dart:6`；`packages/pec_fly_sdk/lib/src/evaluator/typed_evaluator.dart:2824-2831`；`lib/coach/sdk_perception_adapter.dart:23` | 高 |
| C-SKELETON | App 未调用 setShowOverlays；Android 原生 showOverlays 默认 true。是否实际绘制骨骼线需真机确认 | `packages/ultralytics_yolo/android/.../YOLOView.kt:303,1791-1792`；`lib/` 无 setShowOverlays 调用（grep）；示例 `yolo_showcase.dart:457/461` | 中（静态证据，未运行时验证） |
| C-VOICE | 千问实时纯 Dart WebSocket；全双工 smart_turn_v2、对话页 null；无 NUI 符号 | `lib/voice/realtime/qwen_realtime_bridge.dart:255`；`lib/voice/realtime/realtime_chat_client.dart:173`；`lib/voice/realtime/realtime_session.dart:245-276`；全仓 grep 无 audio_update_manually/updateRefAudio/nui_push_reference_data | 高 |
| C-AEC | 系统语音通话通道 + 系统 AEC/降噪（record echoCancel/noiseSuppress、Android voiceCommunication、iOS VoiceChat 模式）；播放 clear/淡出 | `lib/coach/coach_runtime.dart:67-85`；`packages/flutter_pcm_sound/ios/Classes/FlutterPcmSoundPlugin.m:126`；`lib/voice/realtime/pcm_player_sink.dart:65-72`；`packages/flutter_pcm_sound/lib/flutter_pcm_sound.dart:91` | 高（Android）；中（iOS 运行时未验证） |
| C-API | 当前后端契约为 `/app/**`；lib 中无 `/api/v1/` 匹配 | `lib/api/login_api.dart:30-116`；`lib/api/business/schedule_api.dart:14-90`；`lib/api/business/workout_session_report_api.dart:31,61`；grep `/api/v1/` 无命中 | 高 |
| C-MEMORY | 记忆本地优先，按 userId 隔离；后端同步代码齐全但 syncWithBackend 默认 false | `lib/memory/memory_provider.dart:15-43`；`lib/memory/memory_store.dart:28`；`lib/api/business/memory_api.dart:20/28` | 高 |
| C-REPORT | 训练档案只读 GET；模型含 videoUrl 但页面未消费；无客户端上报接口 | `lib/api/business/workout_session_report_api.dart:16-61`；`lib/models/workout_session_report.dart:62`；`lib/pages/mine/training_records_page.dart:75-81` | 高 |
| C-VIDEO | 无训练录像/上传/回放；仅演示视频播放；RestReviewPage.compareBuilder 生产未传参 | `lib/pages/session/demo_page.dart:72`；`lib/pages/session/rest_review_page.dart:34`；session_page 构建未传 compareBuilder（grep）；`lib/app/privacy_consent.dart:119` 明示不上传不保存 | 高 |
| C-SNAPSHOT | 训练中断恢复仅进程内 resumeFromRep；未发现跨进程会话快照持久化 | `lib/coach/session_flow.dart:37,48,88-108`；全仓未见 session snapshot 存储代码 | 中（否定性证据） |
| C-REMINDER | 提醒电话链路完整：ReminderHost → ReminderPlanner/Scheduler → LocalNotificationBackend → CallPage；后台准时性需真机验证 | `lib/pages/call/reminder_host.dart:103-136,316`；`lib/call/reminder_scheduler.dart:58`；`lib/call/local_notification_backend.dart:15-21` | 高（结构）；中（运行时） |
| C-ISOLATION | Token Bearer；401 清会话；换账号清凭证/记忆/提醒；本地键按 userId | `lib/network/lina_api_client.dart:46,452`；`lib/app/app_session.dart:227-241`；`lib/memory/memory_store.dart:28` | 高 |
| C-LEGACY | PoseVoicePage / WakeWord / ASR / TrainingSpeech 无正式入口；QwenRealtimeClient.speakPrompt 无调用方 | `lib/pages/work/pose_voice_page.dart:15`；grep 无路由引用；`docs/验收报告_AI自主判断.md:106` | 高 |

## 3. 当前 → 目标差距（图中菱形）

| 差距 | 当前证据 | 目标证据 | 状态 |
| --- | --- | --- | --- |
| 状态机不一致 | C-STATE | T-STATE | 缺失/需重做 |
| Prompt 不一致 | C-PROMPT | T-PROMPT | 缺失/需替换 |
| 工具集不一致 | C-TOOLS | T-TOOLS | 部分（pause/resume 语义有，名称/adjust_weight/skip_action/end_session 缺） |
| 连续错误阈值 | C-ERR | T-ERR | 缺失（当前模型决策） |
| 官方 AEC | C-AEC / C-VOICE | T-AEC | 缺失 |
| 骨骼线控制 | C-SKELETON | T-SKELETON | 待确认（可能默认绘制） |
| API 契约 | C-API | T-API | 缺失 |
| 会话快照/恢复 | C-SNAPSHOT | T-SNAPSHOT | 缺失 |
| 视频上传/复盘 | C-VIDEO / C-REPORT | T-VIDEO | 缺失 |
| 记忆后端同步 | C-MEMORY | T-API `/api/v1/memory` | 部分（客户端就绪，默认关；后端未实现） |
| 戴耳机文案 | C-PROMPT L51 | T-AEC / §9.2 | 冲突 |
| 配置热更新 | 规则/动作配置内置本地，无版本化远程拉取与缓存回退（全仓未见 config version 拉取代码） | T-HOTUPDATE | 缺失 |
| 主动电话调度 | C-REMINDER（本地通知调度） | T-BACKEND §8（后端定时调度+呼叫记录+推送） | 部分（客户端链路完整，后端调度缺失） |
| 记忆删除接口 | C-MEMORY（本地优先，后端同步默认关闭；未见 `/api/v1/memory/{item_id}` 删除调用） | T-BACKEND `DELETE /api/v1/memory/{item_id}` | 缺失 |

## 4. 验证限制与待确认

- 未运行测试：`flutter test --no-pub` 因网络无法访问 github.com 且离线 pub cache 缺 flutter_timezone 失败；不能声称测试通过。
- 未安装 Graphviz：`command -v dot` 无结果；DOT 为可维护源，Canvas SVG 为派生视图，未生成官方 SVG 导出。
- 未真机验证：骨骼线是否实际绘制、iOS AEC 效果、后台提醒准时性、外放回声实测。
- 后端不在本仓库：`/app/**` 与附件 `/api/v1/**` 的服务端实现均无法从客户端代码确认。
- 文档内部待确认：附件头部模型写 `Qwen-Audio-3.1-flash`，§6 写 `qwen-audio-3.1-realtime-flash`；当前代码使用后者（`lib/voice/qwen_realtime_client.dart:45`）。
- 第三版工程文档编号瑕疵：出现两个 §12（可后续考虑项 / 代码交付标准），交付标准子节仍写 10.1-10.4；且 §11 已把配置热更新写成带要求的机制章节，§12 表格仍列其为"非当前必须"，定位矛盾，改造前需用户确认热更新是否本期必做。
- 后端配合清单的 `DELETE /api/v1/memory/{item_id}` 未出现在工程文档 §5 的 17 接口列表中，两份文档接口集合不一致，以清单为补充。
- 改造未开始：用户要求等明确说“开始”后再改业务代码。