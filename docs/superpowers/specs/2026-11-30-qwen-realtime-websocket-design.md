# 千问实时语音直连 WebSocket（替换 NUI SDK）设计

日期：2026-11-30
状态：设计已确认，待写实施计划

## 背景与目标

现在 App 通过阿里云 NUI SDK 接入 `qwen-audio-3.1-realtime-flash`。真机上暴露出三个问题：

1. **轮次裁判在端侧。** SDK 的本地 VAD 一直开着，每轮“说完了”都由本地 VAD 决定，服务端 `smart_turn_v2` 的语义判断（等待、过滤“嗯/啊”、用户开口即取消回复）没有真正用上。
2. **打断只做了一半。** 打断只在本地停播放，服务端并不知情；服务端约 4 秒就把 20 秒的话生成完，用户第 10 秒插话时它认为“已经说完”，整段留在对话历史里，模型于是重复。
3. **SDK 对客户端错误的处理过重。** 官方规定客户端错误只是通知、连接保持；SDK 却会结束整个对话。另外每次打断都销毁重建 AudioTrack，推断是收音卡顿的原因。

目标：把轮次和打断的裁判权交给服务端，让打断、等待、接话达到官方描述的效果，满足商用。

## 已确认的决策

| 决策 | 结论 |
|---|---|
| 接入方式 | 绕过 SDK，直连官方 WebSocket 接口 |
| 鉴权 | 后台 `POST /app/qwen/realtime/credential` 下发 30 分钟临时 Key（已在线）；调试包可用 `--dart-define` 传入长期 Key 作为备用 |
| 迁移范围 | 来电通话、训练教练、AI 指导对话页全部迁移，迁完后删除 NUI SDK |
| 回声消除 | 改用系统自带的（录音源用语音通话模式），真机验证 |

## 官方协议要点（设计依据）

- 地址 `wss://.../api-ws/v1/realtime?model=<model>`，请求头 `Authorization: Bearer <key>`。
- 输入音频 PCM 16kHz 16bit 单声道，Base64，建议每 20–40 ms 一帧；输出 PCM 24kHz 16bit 单声道。
- 轮次模式由 `session.update` 的 `turn_detection` 决定：`smart_turn_v2`（推荐，服务端判断）、`server_vad`、`null`（手动提交）。仅在首次发音频前可改。
- `smart_turn_v2` 下：`input_audio_buffer.commit` / `.clear` 被忽略；无语义声音经 `conversation.item.ambient_audio_transcription.*` 透传，不触发回复；有效语音可能被撤回（`speech_stopped` 带 `reason=turn_invalid`）。
- 用户在模型播报期间开口，服务端取消当前回复并返回 `response.done`（`status=cancelled`）。
- `response.cancel` 仅在推理中允许，否则返回错误。客户端错误（`invalid_request_error`）不中断连接；`server_error` 终止连接。
- `conversation.item.create` 支持 `system` / `user` / `assistant` 角色和 `function_call_output` 类型。
- `session.update` 支持 `instructions`、`voice`、`tools`（`{type: function, function: {name, description, parameters}}`）、`input_audio_transcription.language`、`max_history_turns`、`enable_speech_emotion`。
- `turn_detection` 可带 `threshold`（默认 0.5）和 `voiceprint_audio_urls`（仅首次生效）。

## 架构

```
麦克风(record，系统回声消除) ──PCM 16k──▶ RealtimeSession(WebSocket) ◀── JSON ── 千问服务端
                                               │ response.audio.delta (PCM 24k)
                                               ▼
                                        PcmPlayerSink ──▶ flutter_pcm_sound（常驻，打断只清缓冲）
```

所有新代码放在 `lib/voice/realtime/`。调用方（`CallController`、`CoachSession`、`AiCoachPage`）只依赖 `RealtimeBridge` 和 `BridgeEvent`，接口不变。

### 1. `realtime_socket.dart`：通道

- 接口 `RealtimeTransport`：`Stream<String> messages`、`send(String json)`、`close()`。
- 实现 `RealtimeWebSocket`：`dart:io` 的 `WebSocket.connect`，带 `Authorization` 头；握手超时 10 秒；`pingInterval` 20 秒。
- 复用现有的 `credential_retry.dart`：凭证被拒（401/403）时强制刷新一次重试；超时不重试，迟到的连接关掉。
- 凭证来源：默认走 `fetchQwenRealtimeCredential`；若构建时传了 `LINA_QWEN_API_KEY`，则直接用它拼地址（仅供调试包）。长期 Key 不进仓库、不打日志。

### 2. `realtime_session.dart`：协议层

不含业务逻辑，只做三件事。

**建会话。** 连接后收到 `session.created` 即发 `session.update`：`modalities ["audio","text"]`、`voice`、`instructions`、`tools`、`input_audio_transcription.language = "zh"`、`turn_detection`（全双工入口用 `{type: "smart_turn_v2"}`，对话页用 `null`）。收到 `session.updated` 后才算就绪。

**上行。** `appendAudio(pcm16)` 把音频切成 40 ms 一帧（1280 字节）Base64 后逐帧发 `input_audio_buffer.append`。另提供 `createItem`、`responseCreate`、`responseCancel`、`updateInstructions`。

**下行解析。** 把服务端 JSON 解析成类型化的 `RealtimeEvent`，未知类型归为 `unknown` 并记日志：

| 服务端事件 | 类型化事件 |
|---|---|
| `input_audio_buffer.speech_started` | `speechStarted` |
| `input_audio_buffer.speech_stopped` | `speechStopped(reason)` |
| `input_audio_buffer.committed` | `committed(itemId)` |
| `conversation.item.input_audio_transcription.delta` / `.completed` | `userTranscriptDelta` / `userTranscript(text)` |
| `conversation.item.ambient_audio_transcription.*` | `ambientTranscript(text)` |
| `response.created` | `responseCreated(responseId)` |
| `response.audio_transcript.delta` / `.done` | `coachTextDelta` / `coachTextDone(text)` |
| `response.audio.delta` | `audioDelta(pcm24k)` |
| `response.output_item.done`（`type=function_call`） | `functionCall(callId, name, arguments)` |
| `response.done` | `responseDone(responseId, status)` |
| `error` | `error(type, code, message)` |

**对话历史。** 会话内维护最近 10 轮的用户和教练文本，供断线重连时回放。

### 3. `QwenRealtimeBridge`：会话桥

实现 `RealtimeBridge`，替换 `NuiRealtimeBridge`。保留与会话协议无关的逻辑：观察的优先级队列（安全提示不被报数打断）、工具调用分发、系统内容泄露拦截、延迟日志、监听模式。去掉所有依赖 SDK 的部分：本地 VAD、AEC 参考音频定时器、按时间估算播放进度。

依赖注入 `RealtimeTransport` 工厂、`AudioSink`、时钟，单测用假通道。

### 4. 录音与播放

**录音。** `RecordMicInput` 的配置改为：Android 用 `AndroidAudioSource.voiceCommunication`，打开 `echoCancel` 和 `noiseSuppress`，`audioManagerMode = modeInCommunication`，`speakerphone = true`。iOS 用 `playAndRecord` 类别加回声消除选项和语音通话模式（需要 `flutter_pcm_sound` 的 iOS 实现设置 `AVAudioSession.Mode.voiceChat`）。iOS 只改代码不做真机验证。

**播放。** `flutter_pcm_sound` 增加 `clear` 方法：Android 清空 `mSamples` 队列，iOS 清空 `mSamples`，都不销毁 AudioTrack / AudioUnit。清空前对最后 20 ms 做淡出，避免爆音。`PcmEngine` 接口加 `clear()`，`PcmPlayerSink.flush()` 改成调用 `clear()`，不再 `release()`；`release()` 只在 `dispose()` 时调用。播放插件通过现有的低缓冲回调向 `PcmPlayerSink` 报告已播放的帧数。

## 轮次与打断行为

裁判权全部交给服务端 `smart_turn_v2`，端侧不再有本地 VAD。

| 场景 | 服务端事件 | App 的动作 |
|---|---|---|
| 用户开口（教练在说） | `speechStarted` | 清空本地播放并发 `UserSpeechStart`；若服务端这轮回复还在生成，由它自己取消，App 不发 `response.cancel` |
| 用户说到一半停下 | 由服务端判断 | 不做任何事 |
| 用户“嗯”“啊” | `speechStopped(turn_invalid)` 或 `ambientTranscript` | 只记日志，不触发回复、不打断 |
| 用户说完 | `userTranscript` | 发 `UserTranscript`，等服务端自动回复 |
| App 主动打断（静音、挂断、泄露拦截、新观察替换） | 无 | 清播放；回复生成中才发 `response.cancel`，返回的错误只记日志 |

### 打断后不复述

服务端生成速度远快于播放速度，用户插话时服务端多半已经 `response.done`。处理方式：

1. 桥接层按字节记录每条回复的已播放进度（24 kHz 16 bit 单声道，每毫秒 48 字节）。
2. 收到 `speechStarted` 时，若上一条回复在本地还有未播放的音频，取已播放部分对应的转写，截到最后一个句末标点（。！？；），得到“用户实际听到的最后一句”。
3. 发 `conversation.item.create`，角色 `system`，内容：“用户刚打断了你，他只听到你说到「…」为止，后面的没有听到。不要复述已经说过的内容；先回应用户这句，再决定要不要补说没说的部分。”此时用户的这句话尚未提交，这条消息排在它之前进入历史。
4. 提示词加一条规则：被打断后不复述，先回应用户新说的话。

若回复已经全部播完才插话，不注入这条消息。

### 监听模式

- `full`：正常上传音频。
- `intentOnly`（训练强制暂停）：照常上传音频拿转写；服务端一开始回复（`responseCreated`）就发 `response.cancel`，丢弃音频。
- `muted`：不上传音频。

### 断线与错误

- 连接断开（非 App 主动关闭）：自动重连一次，换新凭证，重发 `session.update`，回放最近 10 轮对话文本，发 `Reconnected`。断线时正在生成的回复算作被打断。重连失败发 `Disconnected`。
- `error` 事件 `type=invalid_request_error`：只记日志，连接保持。
- `error` 事件 `type=server_error`：按断线处理。

### 提示词热更新与 rollover

- `rollover(systemPrompt)`：关闭旧连接，新建会话，回放最近 10 轮对话文本。
- 运行中改提示词：`session.update` 的 `instructions` 在 IDLE 时可改；若服务端报错则走 `rollover`。

## 对话页（按住说话）

`NuiChatClient` 换成 `RealtimeChatClient`，用同一个 `RealtimeSession`，`turn_detection` 为 `null`：录完一段音频后逐帧 `append`，发 `input_audio_buffer.commit`，再 `response.create`。文字提问走 `conversation.item.create`（`user` / `input_text`）加 `response.create`。单轮 60 秒超时、服务端错误只失败当前提问，这两条沿用现状。

## 上线顺序

每步真机通过再进下一步。

1. **回声消除验证。** 先只把现有 SDK 版本的录音配置改成系统回声消除，打一通电话，看 Lina 说话时服务端是否误判为用户开口。不通过就先调录音参数，通过了才往下做。
2. **协议层。** `realtime_socket`、`realtime_session` 配单测（假通道：建会话、事件解析、错误不中断、重连回放）。同时给播放插件加 `clear` 和淡出。
3. **桥接替换。** `QwenRealtimeBridge` 接入三个入口，配单测（打断、注入“听到哪了”、无效轮不触发、工具调用、只取转写模式）。真机验收。
4. **清理。** 删除 `packages/lina_realtime_nui` 及其测试和依赖，跑全量 `flutter test` 和 `dart analyze`。

## 验收标准

单元测试覆盖：

- `session.update` 的字段（模式、中文转写、音色、工具格式）。
- 音频按 40 ms 切帧上传。
- 每种服务端事件解析成正确的类型化事件，未知类型不抛异常。
- `speechStarted` 清播放；有未播放音频时注入 `system` 消息，内容截到最后一个句末标点；播完才插话不注入。
- `turn_invalid` 和环境音转写不产生 `UserTranscript`、不清播放。
- `intentOnly` 下 `responseCreated` 即取消。
- 回复生成中才发 `response.cancel`。
- 断线重连后回放历史并发 `Reconnected`；重连失败发 `Disconnected`。
- `invalid_request_error` 不断连接。
- 播放插件 `clear` 后再写入不需要重新 `setup`。

真机验收（Android，三星 SM_S9360）：

| 项目 | 通过标准 |
|---|---|
| 句中打断 | Lina 在 1 秒内停下；回应用户新说的话，不复述 |
| 接话“嗯” | Lina 不停、不重新回复 |
| 说到一半停 2 秒再继续 | Lina 等用户说完，不抢话 |
| 收音 | 打断瞬间没有卡顿；转写没有韩文乱码 |
| 回归 | 报数、改时间、记偏好、挂断等工具调用照常；训练页和 AI 指导页可用 |

## 不在本次范围

- 声纹增强（`voiceprint_audio_urls`，需要用户语音的公网地址）。
- 动作名热词（`corpus.vocabulary`）。
- iOS 真机验证。
