# Lina 实时语音：Live 接入与验收

这不是在旧 `/realtime` URL 上替换模型名。网关模型是 `qwen-audio-3.1-live`，前台模型是 `qwen-audio-4.0-realtime-preview`。训练、教练通话、按住说话及准备回合的静默判定默认请求 Live。采取 **Client** 模式，不另外配置云端 Responses 推理模型。

## 启用

- **千问 AI 开发平台**：不使用百炼业务空间 ID 或地域。后台用本平台的 Key 向 `https://maas.qianwenaiapi.com/api/v1/tokens?expire_in_seconds=1800` 签发临时令牌，并通过 `/app/qwen/realtime/credential` 将该令牌和固定的 `websocketUrl`（`wss://maas.qianwenaiapi.com/api-ws/v1/live?model=qwen-audio-3.1-live`）下发给手机。若后台仍返回同一平台的旧 `/api-ws/v1/realtime` 地址，且只有该平台的 `st-` 临时 Bearer 令牌、没有其他接入配置，客户端使用固定的同主机 Live 地址；不把百炼或其他主机的凭证用于这个兼容路径。生产包仍由业务后台负责按需换发，不得把永久 Key 放进 APK。
- **USB 真机验收专用**：仅 debug 且 `--dart-define=LINA_LIVE_DEVICE_TEST=true` 时从应用私有 cache 下的 `qianwen-live-test.json` 读取短期 `token` 和 Unix 秒 `expires_at`。过期不会尝试其他平台。诊断入口 `tool/diagnostics/qianwen_live_phone_test_app.dart` 在显式放入 `qianwen-live-probe.once` 标记后仅验证一次真实服务端确认与合成问候的下行 PCM，不录音、不播放、不上传用户资料。正式构建不使用这个入口或测试文件。需要续期时在开发机运行 `python3 tool/diagnostics/provision_qianwen_live.py --serial <adb设备序号>`，输入本地不回显，不必重装或在聊天中发送 Key。
- **只有使用阿里云百炼时**：后台 `/app/qwen/realtime/credential` 应签发该业务空间、该地域且有 Live 权限的短期 Bearer 凭证。返回 `websocketUrl`（专属 `wss://<业务空间>.<地域>.maas.aliyuncs.com/api-ws/v1/live?model=qwen-audio-3.1-live`），或同时返回 `workspaceId` 和 `region`。如果同时提供，二者必须一致。
- 针对仍只返回旧地址的测试后台，也可构建时传入一对非机密参数：`flutter run --dart-define=LINA_QWEN_WORKSPACE_ID=<真实业务空间> --dart-define=LINA_QWEN_REGION=cn-beijing`。将占位符换成真实值；凭证仍由后台签发。客户端接受示例的 `cn-beijing` 和 `ap-southeast-1`，应以实际开通的地域和模型权限为准。不要在代码、安装包、聊天、日志中放永久 Key。若上游不接受现有临时凭证，应由后台调整鉴权或使用服务端中继，不把永久 Key 下发给手机。
- 缺配置、租户不一致或 Live 握手失败时不冒充切换成功，也不再保留旧 `/realtime` 协议回退。
- 以 `Live 配置已确认：qwen-audio-4.0-realtime-preview / client` 为握手验收依据，不以「已连接」或拿到临时凭证为依据。日志不代表扬声器实际说了什么。

## 职责与边界

前台负责听与说。异步加载的用户偏好与训练阶段快照在建连及干净会话轮换时写入系统指令背景，应用主动触发的带教观察始终在干净新连接的首帧上行音频前发送（预热备用连接 `0ms` 切换，绝不发送无 `delegation_id` 的孤儿 `session.commentary.append` 或上行音频后的二次 `message` 条目，保证前台工具结果回传 `0` 网关拒收）。前台发出结构化函数调用后，按 `call_id` 仅执行一次并写回 `session.item.create`（`function_call_output`）；不使用旧版 `response.create` 或 `input_audio_buffer.commit`。查询当前动作、组次、实时已完成次数与最近检测状态统一走只读前台工具 `get_current_workout`（若服务端发起带 `delegation_id` 的 Client 委派亦兼容应答）；读历史仍走已有业务工具，开组、暂停、续练等必须经过训练状态机与对应前台工具。没有检测结果，不能说动作标准。

上行是 16 kHz 单声道 PCM16LE，20 ms 一帧；下行是 24 kHz PCM16LE。Live 前台没有旧版逐条 `response.done`，客户端根据下行分片及已缓冲音频估计本地发声边界，不冒充服务端完句或扬声器回执。准备流程仍按完整转写做独立语义判定；无可靠回合时重新询问，不以静音时长、相机检测或关键词作为同意。

## 验收

`flutter test --no-pub test/voice/live_coaching_test.dart` 使用模拟服务事件，覆盖地址和配置、上下行音频、工具去重、异步委派、准备改口、单次请求接话倒数以及纠错排队。**它不验证真实声学体验。**

### 区分慢开口、慢接话和播放断续

- 用上述 USB debug 诊断入口，显式设置应用私有 `cache/qianwen-live-latency.once` 后启动。一次性走训练和电话的真实语音桥，但只发送合成提示和静音，输出丢到测试播放端，不打开麦克风、摄像头或发起电话。可额外放入 `cache/qianwen-latency-synthetic.pcm`（只允许开发者生成的 16 kHz 单声道 PCM16 测试音，最多 10 秒，运行时删除）。
- `connectMs` 是连接及配置，`promptToSinkMs` 从发开场到第一个有效 PCM 交给测试播放端。`warmMs` 仅是已预热的准备判定，不含用户说话、等待完整转写、主会话生成倒数或扬声器延迟。`lastInputToReplyStartMs` 从发送合成测试音最后一帧到随后第一条回复的送播起点，另行核实输入转写是否到达、是否误切回复，不等同声学端到端。
- 真实桥的「首段送播」区分请求到音频、首包在客户端暂存；自动接话没有客户端请求时间，不填为零。真实听感与蓝牙路由仍需手动复核。不要把 `AudioTrack` 的 underrun 次数直接当成句中卡顿次数（句间本来也有静音）。
- 复查先字幕后 PCM、倒数的自然停顿、用户插话，以及进组后的第一条纠错必须及时排出；`test/voice/live_playout_timing_test.dart` 另有一段脱敏的合成服务包到达时序，可离线重放，不含用户音频。

真机分别从首页、单动作入口进入，确认没说话时 Lina 主动介绍本次动作；听到准备询问后试「我可以开始了」「可以……先等等」，只有前者能进入倒数。听同一句接话和 3、2、1，记录实际等待、卡顿和是否被截断，不只看字幕。运动中用已支持检测的动作产生可复现反馈；分别验证实时纠错、过期提醒不播、用户插话、查询训练记录、弱网重连后不重复开组。不要将转写或真实用户音频上传至共享日志。

千问 AI 开发平台：[Live 网关](https://platform.qianwenai.com/docs/api-reference/qwen-audio-live/websocket-access)、[签发临时 API Key](https://platform.qianwenai.com/docs/api-reference/more/generate-a-temporary-api-key)。

阿里云百炼协议文档：[WebSocket 接入](https://help.aliyun.com/zh/model-studio/qwen-audio-live-websocket-access)、[客户端事件](https://help.aliyun.com/zh/model-studio/qwen-audio-live-client-events)、[服务端事件](https://help.aliyun.com/zh/model-studio/qwen-audio-live-server-events)。

### 原生双工和打断验收（Android）

普通电话、演示、摆机位、组中、休息、暂停只上传一次用户音频，让 Live 前台直接接话，不把 ASR 当作清音命令，也不将转写当成新的用户消息再请求回答。准备确认、倒数和安全仍受业务控制。下行第一段保护窗口与系统内容拦截仍在；正常停顿按模型 PCM 播放，只有连续静音帧已到播放时间且存在显著落后的旧声音，才追平队列。Android 硬清音同时清除软件队列、在途旧代和 AudioTrack 中尚未播放的样本，不重建麦克风。

USB debug 诊断入口可在应用私有 `cache/qianwen-duplex-synthetic.pcm` 放一段**人工合成**的 16 kHz 单声道 PCM16LE（最长 10 秒，例如打断热身讲解并问能否喝水），启动一次即删除。先以数字静音验证 Android 播放头在 clear 后停止并可恢复，再在电话和演示语音桥各一次发起合成交叠。`firstQuiet320Ms` 为从发送插话到测试播放端收到累计 320 ms 连续安静 PCM 的时间，不是人耳听见的打断延迟；`asrMs` 单列，不作让话依据。`answeredWater` 是这个固定合成问题的测试断言，不参与业务判断。开放环境中的本人声音、外放回声、蓝牙路由需另外实听。
