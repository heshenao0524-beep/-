# 聆悦 AI 教练修改方案

依据：`docs/验收报告_AI自主判断.md`（已按本次核实修订）。日期：2026-11-27。
做法：报告的问题分 8 组，每组先对照当前代码核实，再拟最小改法，由另一个 agent 独立复核（问题是否真实、改法是否可行、会不会破坏安全护栏和现有测试），最后检查各组之间的冲突。其中「工具接线」「记忆」两组的 agent 连续 3 次因网络断开失败，改由我直接读代码核实，没有经过独立复核。
本方案只写怎么改，没有改任何代码。行号以当前代码为准，改前请按内容再定位一次。

## 一、已定的决定（2026-11-27 确认）

下面几项和设计文档 `docs/lina-realtime-coach-plan.md` 冲突，或者是产品取舍。已按下表定下，涉及设计文档的，改代码时同步改文档。

| 编号 | 问题 | 决定 | 理由 | 影响的改动 |
| --- | --- | --- | --- | --- |
| D1 | 干净的一组走「原地休息」这条路 | 保留路由；只告诉模型页面去向这个事实，不再说「做得很好」 | 不用低头看手机的体验是对的；违规的是替模型下结论 | B3-3、B4-3，改设计文档 §5 第 8 步、§6.4 |
| D2 | 疲劳交给模型的形式 | 发原始用时，去掉 rising/high 标签 | 阈值没用这几个动作验证过，只看速度也片面；交给模型综合判断 | B3-2，改设计文档第 206、541 行和 §6.3 示例 |
| D3 | 组中回应 12 字上限 | 文字改成风格提示；token 上限先不动，等真机确认是否截断 | 多数时候短话是对的，但纠错加提醒常超过 12 字 | B7，改设计文档 §7.2 第 6 条和 §16 |
| D4 | 不足 2 次的组被本地丢弃 | 模型要求复盘时不丢弃；其他情况保留规则，只把事实告诉模型 | 规则来自真机问题，有道理，但不能吞掉模型的复盘 | B5-6 |
| D5 | 电话里关键词命中时本地写入整句原话 | 删掉，只由模型的 `save_body_status` 写入；安全提示照常显示 | 误命中也照写，重复，且是关键词替模型决定记什么 | B6-5，改设计文档第 267、420 行 |
| D6 | 扩充安全关键词 | 不扩充 | 训练里误命中代价高，这些表达已会交给模型；改为修 VAD 让短句「疼」不丢 | B6-9 不做，B2-2 照做 |
| D7 | 通话后对话页通知的口吻 | 改成中性系统提示 | 这句话是本地写的，用第一人称就是冒充教练 | B6-6，改设计文档第 402 行 |
| D8 | 提醒电话开场的五步顺序 | 先在真机上对比新旧两版再决定是否合并 | 代码注释记录过只给目标时模型说一句就停 | B6-7 |
| D9 | 离线语音遗留代码 | 删除，连同 `sherpa_onnx`、`flutter_tts` 依赖；如有人在用开发构建，先单独存一份 | 它是唯一的本地 TTS 路径，留着可能被接回去 | B9-1、B9-2，改 `README.md:69` |
| D10 | 三个过时测试 | 改测试，页面不动 | 页面里的相关代码是有意注释掉的，文档注释也对得上 | B0 |
| D11 | 教练静音时的安全回复 | 照常播放 | 只在用户说疼时出现，优先于静音 | B2-4 |
| D12 | `correct_rep_count` 的做法 | 完整做法：屏幕、记录、编排器三处一起改到用户说的数 | 计数是核心功能，教练说「以他为准」屏幕却不改，最伤信任 | B5-3 |
| D13 | 清除全部记忆的范围 | 清掉偏好、身体状况、每组历史和训练摘要，弹窗文字写准确；退出登录保留，注销账号时删除本机记忆 | 用户点的是「全部」 | B8-5、B8-7 |

其余改动都是缺陷修复，不和设计文档冲突，可以直接做。

## 动手前：先建立版本管理

这个项目目录不是 git 仓库，改错了没法回退，也看不出改了什么。目录里已有 `.gitignore`（排除了 `.env`、`.env.*`、`/build/`、`.dart_tool/`），说明它是从某个仓库复制出来的。

如果有对应的 GitHub 仓库，按下面做，不覆盖远端已有的历史：
1. 把远端仓库克隆到一个新的空目录，先不动这里。
2. 对比远端默认分支和这个目录的差异，确认这个目录是在远端哪个版本之上改的、有没有远端有而这里没有的提交。
3. 在克隆里新建分支（例如 `local-1126`），把这个目录的内容放进去提交，作为修改前的基线。推送这个分支前先确认，不直接推默认分支。
4. 之后每一批修改单独提交在后续分支上，出问题可以单独回退。

提交前要排除的：`.claude/settings.local.json`；`assets/models/asr/`、`assets/models/kws/`（共约 107 MB，其中 `asr/offline/model.int8.onnx` 78 MB，接近 GitHub 单文件 100 MB 的上限，按 D9 本来也要删）；`android/.gradle/`。

没有远端仓库时，就在项目根目录执行 `git init`，同样排除上面这些，提交一次当前状态作为基线；或者至少把整个目录复制一份。

## 二、分批修改

每批改完都能单独跑测试。批次顺序考虑了改同一个文件的先后，见第三节。工作量：S 半天以内，M 一到两天。

## 进度（分支 `fix/b0-b2`，未推送）

B0、B1、B2 已完成并各自提交，复核后又做了一轮修正，全量测试 1015 个通过。实现和方案不同的地方：

- **B2-2（VAD）**：没有把 `_lastLoudMs` 加一个片长，而是把说话起点往前推一个片长（`_speechStartMs = now - 片长`）。算出的时长一样准，提交时机不变，也不用假设每片是 100 毫秒。
- **B2-4（静音）**：桥层加了 `setOutputMuted()`：静音时停掉正在播的那一句，但安全提醒正在说时不打断它。
- **B1**：重试和建议按钮不再清掉用户正在输入的内容；只有最后一条失败提示能重试。
- 额外加的测试：失败后什么时候重建会话、静音经运行时传到真实的桥、重连后静音仍然有效。

## 进度补充（B6-5、B3）

B6-5 已完成（9d8f21b）：电话里关键词命中不再写记忆，所以 B2 不用再等它。B3 已完成：
- 向心时长改在顶点事件上记录，按第几次存（`SetStats.concentricMsByRep`），暂停后接着做拿不到时长的那几次会留空，不会让后面的错位。
- 去掉本地的 rising/high 标签和阈值，组中满 6 次后给「最先记到的 3 次、最近记到的 3 次的平均」，组末给「第几次多少秒」。
- 组末观察只写事实：目标次数、各错误出现在第几次（排好序）、每次用时、页面接下来去哪。**不再写休息多少秒**（页面按计划和教练调长的时间自己定，原来写的 90 秒经常不对）。
- 整个训练的最后一组告诉教练「进复盘页」（页面一直是这样，原来观察说「留在训练画面」是错的）。
- 强制复盘后「继续训练」不再清掉前面几次的错误和用时（`startSet(continuing: true)`）。
- 提示词里加了「用时只用来判断，不要把秒数念给他」。

还没做、已知的缺口：
- 观察里没有「提前停止 / 被强制复盘」这个事实，教练只能从完成次数和目标次数推断。
- 教练的 `end_set` 工具不会让页面换屏，但观察会说「进复盘页」，这个不一致属于 B5-1，B3 没有让它变好也没有变差。
- `correct_rep_count` 改了次数后，用时和错误的次数编号不会跟着改（B5-3）。
- 页面上的「全程很稳」「redoSet 里的脚本句」等属于 B4、B5。

## 进度补充（B4、B5，分支 `fix/b4-b5`）

B4、B5 已完成，独立复核后又修了一轮，全量测试 1073 个通过。和方案不同、或方案之外多做的：
- **B5-1 结束这一组**：工具让训练页停下（`coach_end`），之后走页面原有的一组结束流程。暂停着调用会被拒绝并说明「先继续」；按钮在暂停时结束这一组，状态机会先恢复再进一组结束，教练能收到收尾。
- **B5-2 暂停和继续**：只在做组中有效，休息页、复盘页、还没开始时调用会被如实拒绝，不再假装成功。识别被系统停了（切后台）时说「继续」也能恢复。
- **B5-3 改次数**：以 SDK 已确认的次数为基准改，改的那一刻有一次动作做到一半时，屏幕和教练也不会差一次。改之前那几次迟到的纠错不再记到新编号上。页面自己的错误记录也按新次数裁掉。训练页已经在停止中时改不了，教练会被告知。
- **B5-4 结束训练**：第一次调用会被拒绝，他回答以后再调用才执行。他说「疼」不算回答；状态变了（比如这一组结束）要重新问。做到一半的那一组会先记进成绩和历史。
- **B5-5 休息时间**：新增 `extra_seconds`（「再给我半分钟」）。返回实际的休息总秒数，没改成会说原因；倒计时走完以后再加，从现在往后加。
- **工具没做成时一定让教练说**，哪怕在休息或暂停里（原来休息里拒绝了也不出声）。
- **B4 额外**：教练没连上或静音时不显示「语音与画面同步」；「同类错误连续 N 次」只在还连着时显示，他改过来就消失；强制复盘页标题改成「训练已暂停」；被教练叫停过但没记到错误的组，复盘页写「这一组中途暂停过一次」。
- 提示词和工具说明对齐：「继续」「暂停」「再给我半分钟」「结束训练要先问」都写进去了。

已知、这次没改：
- `test/call/call_page_test.dart` 有 3 个测试把训练排在当天 23:00、再改到 23:30，每天 23:00 到零点之间跑会失败（时间已过，改动被正常拒绝）。是测试的问题，和改动无关，需要给它固定时钟。
- 暂停状态下不能改次数（状态机只允许继续和结束），会提示「先继续再改次数」。
- 休息页 `rest_in_place.dart` 的标题「放松一下」「休息好了」、完成页「今天的训练完成了」仍是固定说法，复核认为是轻微问题，没改。

复核提出但这次没改的：
- **B2-3 和电话**：分句后，电话里更多句子会命中关键词，每次命中会把整句话写进身体状况记忆（B6-5 才删掉这个写入）。例如「没有，疼的时候我会告诉你」以前不触发，现在会触发并写入。**B2 不要在 B6-5 之前单独发给用户。**
- **B2-2 的噪声风险**：门槛降到 250 毫秒后，器械磕碰更容易被当成一句话提交给服务端转写（多花转写，教练可能对杂音回应）。先看真机上新加的日志（时长、峰值音量、每片长度），再决定要不要加「至少几片响声」的要求。
- 重连失败时旧连接不会被关闭、旧响应的迟到音频可能在静音时漏出一小段、客户端连接超时后套接字没关（原有问题）。都是低风险，没处理。

### B0 修好 3 个过时测试（先做，给后面一个干净的测试基线）

- `test/mine/body_metrics_page_test.dart:46`：`'11月9日 · 今天'` 改成 `'11月9日'`。页面只在日期是今天时加「· 今天」，测试写死了 11 月 9 日。如果想保留对「今天」的覆盖，可以给页面加一个可注入的 `now`（`TrainingPlanPage` 已有同样写法）。S。
- `test/mine/mine_page_test.dart`：第 31 行的标题列表去掉「隐私与账号」；第 38 行「LINA · 陪你把训练变成习惯」改成「聆悦健身 · 陪你把训练变成习惯」。账号信息仍可通过点用户名进入。S，按 D10。
- `test/plan/training_plan_page_test.dart:46-47`：删掉对「19:00」「设置时间」的断言，排期时间已有模型层测试覆盖。S，按 D10。
- 三个测试在第一处失败后就停了，后面的断言从没跑过，改完必须重跑。`docs/lina-progress.md:99-104` 记录了这三个失败，修好后一并更新。

### B1 文字聊天失败时不再冒充教练（P1，最优先）

文件：`lib/pages/coach/ai_coach_page.dart`。

1. 删除 `_localReply`。
2. `_ChatRole` 增加 `system`；`_ChatMessage` 增加可选的 `retryText`。
3. `_send` 的 `catch (_)` 改成：先 `linaLog('chat', '文字提问失败：${e.runtimeType}: $e')`；只有超时或连接已断开时才丢弃当前客户端（避免一次服务端错误就丢掉上下文）；然后插入一条 system 消息「没有连上教练，这条消息没有发出去」，带「重试」。点重试时删掉这条提示和它前面那条用户消息，再重新发送，用户消息不会重复。
4. `_MessageBubble` 增加 system 样式：居中、灰色小字、无头像、无气泡边框。
5. `_sendVoice` 的失败分支：把教练气泡「语音服务暂时没连上，先用文字告诉我也可以。」换成 system 消息「语音没有发出去，可以再录一次或打字」，同时调用 `_stopVoice()`，停掉可能已经播了一半的教练语音。
6. 成功路径加一行日志，只记长度不记内容：`linaLog('chat', '教练回复 ${reply.length} 字')`。这样才能完成报告第 5 节第 0 项「确认文字聊天走了模型」。
7. 可选：Hero 区「都可以告诉我」改成「都可以和 Lina 聊」（品牌文案，你决定）。

测试：现有测试没有覆盖失败文案，预计不会失败。新增：传输层抛异常时点建议按钮，断言找不到「组数减半」、能找到系统提示和「重试」；重试成功后用户消息只出现一次；服务端返回 `error` 事件时显示系统提示而不是教练气泡。工作量 M。

做完这一批，再冷启动 App 验证新 API Key（报告第 5 节第 0、10 项）。

### B2 语音通道与安全关键词的缺陷（不涉及设计冲突）

按下面顺序改，前三项都在 `lib/voice/realtime/qwen_realtime_bridge.dart`。

1. **断线重连后发声槽卡死**：在 `_open()` 里拿到新传输之后、赋给 `_transport` 之前，重置每个连接的状态：`_slot.clear()`、`_transcript.clear()`、`_leaked = false`、`_record = null`、`_speechStartMs`/`_lastLoudMs`/`_bufferSinceMs` 置空、取消 `_audioEndTimer`。`rollover()` 里先 `await oldSub?.cancel()` 再 `_open()`，避免旧连接迟到的结束事件释放新请求。不要重置下面第 4 项的 `outputMuted`。新增一条桥层的重连测试（现在没有）。S。
2. **本地 VAD 丢掉短句**：`_trackUtterance` 里把最后一个响帧的时长算进去：`_lastLoudMs = now + pcm16.length ~/ 32`（16 kHz 单声道 16 位，每毫秒 32 字节，来自 `coach_runtime.dart` 的录音配置）；`minUtteranceMs` 从 400 降到 250。音量阈值 1200 先不动，加一行只含数字的校准日志（峰值音量、时长、帧长度，不含音频和文字），等真机数据再调。现有 4 个 VAD 测试已推演过，结果不变。S。
3. **安全关键词跨分句误判**（`lib/coach/safety_keywords.dart`）：`triggered()` 先按「，。！？；、：,.!?;:…」和换行切成分句，每个分句再跑现有逻辑，不加新正则。`test/coach/safety_keywords_test.dart:37` 断言「不，疼」不触发，要改成触发，测试名改成「否定只在本分句内生效」。注意：电话里每多一次命中，就多写一条身体状况记忆（见 D5），建议和 B6-1 一起上线。S。
4. **教练静音无效**：不要去实现 `ListenMode.intentOnly`，改成静音播放输出。桥层加 `bool outputMuted = false`；`_onAudioDelta` 里照常做首帧记录和发事件，只在「未静音或这是安全回复」时写入播放器。`CoachRuntime` 加 `setCoachMuted(bool)`，静音时清空播放队列。`session_page._toggleMute` 改为调用它，不再改收音模式。模型照常运行，计数和纠错不受影响。按 D11。S。
5. 可选：泄露检测的工具名检查。在桥层 `connect()` 里没有注入检测器时，用本次的工具列表自动构造一个，调用方不用改。现在工具名都已被下划线规则拦住，只影响日志分类，优先级最低。

### B3 疲劳数据接通，给模型的组末观察只写事实（P2、P3）

1. **修通疲劳数据（纯缺陷，不需要决定）**：`lib/coach/orchestrator.dart` 的 `_onRepPhase` 里，把记录向心时长从 `RepPhase.end` 挪到 `RepPhase.peak`，并放在 `_announcePeak` 之前，这样本次的时长会进入本次的观察。`lib/coach/replay.dart` 的 peak 步骤也要解析 `concentricMs`。`perception_event.dart:22` 的注释「通常在 end 时才有」改正。
   - 测试：`test/coach/orchestrator_test.dart` 的 `concentric time feeds fatigue` 是把时长放在 end 事件上喂的，会失败，改成在 peak 事件上喂，并断言 `bridge.sent.last`。新增一条集成测试：用 `SdkPerceptionAdapter.onFrame` 喂真实的帧序列，管道接到编排器，断言第 7 次峰值的观察里有速度信息，防止两边再次对不上。S。
   - 注意：只做这一步不做第 2 步，会让「吃力明显」这个本地结论在真机上开始生效。
2. **用原始数字代替疲劳标签（按 D2）**：`observation_builder.dart` 的 peak 和 setEnd 里，把「速度：最近3次明显变慢 / 最近3次非常慢，吃力明显」换成原始数字。复核建议峰值观察只发一行平均值（满 6 次时，前 3 次与最近 3 次的平均用时，单位秒），组末观察再发每次用时的完整列表。删掉 `_fatigue`、`Fatigue` 枚举、`SetStats.fatigue` 和阈值参数、`CoachConfig.fatigueRising/fatigueHigh`。`coach_prompts.dart:66` 那句保留，现在模型能看到数字了。
   - 设计文档 §6.2 第 199 行的状态示例里本来就有原始 `concentric_ms` 数组，所以只有「去掉标签」与设计文档冲突。
   - 测试：`test/coach/set_stats_test.dart` 的疲劳测试删除；`observation_builder_test.dart:27`、`orchestrator_test.dart:209` 改成断言数字行。S。
3. **组末观察不再替模型下结论（按 D1）**：页面路由和 `isCleanSet` 不动，只改告诉模型的话。
   - `ObservationBuilder.setEnd` 增加可选参数 `targetReps`，单独写一行「目标 N 次」；错误写成「塌腕 2 次（第 5、9 次）」，被他否认过的加「（他认为没有这个问题）」。
   - 干净那条路：「这一组做得很好，他不用看复盘，留在训练画面休息 N 秒……」改成「接下来：不进复盘页，留在训练画面休息 N 秒；休息时你保持安静」；「具体夸他这一组好在哪」改成「按这组的实际情况说一句收尾」。
   - 不干净那条路：保留「接下来：复盘页，休息 N 秒」这个页面事实，去掉「然后让他去看手机上的复盘」这类脚本句。
   - `coach_prompts.dart:67`「组结束时一句收尾，告诉他去看手机上的复盘」改成按「接下来」那一行的去向说。
   - 是否提前停止目前编排器拿不到，要从 `session_page` 经 `coach_runtime.onSetStopped` 传进来；如果这次不做，在方案里记为已知缺口。
   - 测试：`test/session/session_flow_page_test.dart:514` 的 `contains('不用看复盘')` 改成 `contains('不进复盘页')`，并加 `isNot(contains('做得很好'))`。S。
4. 顺带：`lib/memory/growth_profile.dart` 的成长文字也进 setEnd 和峰值观察，它的结论性措辞在 B8 处理。

### B4 去掉冒充教练的界面文案（P4）

放在 B3 之后，因为 `session_page.dart` 和 `session_flow_page_test.dart` 两批都要改，B3 定了措辞再改一次。

1. `rest_review_page.dart` 的 `_notice`：教练头像 `CoachOrb` 换成中性图标；只留事实。「在第 X 次。下一组先把这一点做稳，不用加快速度。」→「在第 X 次。」；「完成了 N 次，已经记录。休息好再继续。」→「完成了 N 次，已经记录。」；「这一组没有发现需要纠正的动作 / 保持这个状态，下一组继续。」→「这一组没有检测到动作错误」。测试 `session_pages_test.dart:173` 改文案。S。
2. `session_page._rest()` 不再传本地拼的 `nextFocus`（「下一组，只关注这一点 / 把“X”做稳」），删掉 `_nextFocus`，页面参数保留以后给模型用。这是设计稿 3 的内容，按 D1 的原则（不替模型下结论）先隐藏。S。
3. `session_page._restInPlace`：「12 / 12 · 全程很稳」→「12 / 12」，夸奖只来自模型的那句话。测试 `session_flow_page_test.dart:498` 改。按 D1。S。
4. `demo_page.dart:186`：删掉「先看动作，我会一步一步带你完成。」这一行（最小改动）；要提示就写成「看完演示后点“看完了，摆放手机”」，和真实按钮一致。S。
5. `live_overlay.dart`：「同类错误 N / 3」→「同类错误连续 N 次」，删除 `consecutiveLimit`；`live_overlay.dart:72`、`session_page.dart:855` 注释里「离强制复盘还有多远」改掉。测试 `session_pages_test.dart:428-436` 改文案和测试名。`docs/lina-progress.md:160` 同步更新。S。
6. `forced_review_page.dart`：「连续 N 次出现 X，已为你暂停训练。」→「本组 X 出现 N 次，训练已暂停。」（N 是总次数）。「继续后教练会盯紧这个动作」删掉。标题「先停一下，调整动作。」可选改成「训练已暂停」，会影响三条流程测试。S。
7. `live_overlay._coachPanel` 的标题改成：静音时「AI 私教 · 已静音」，连接就绪时「AI 私教 · 正在指导」，其他情况只写「AI 私教」，连接状态交给已有的状态标签。计数页状态条里两句教练口吻的提示改成中性：「已识别到你 · 说“开始”或点开始」「已回到画面 · 说“继续”或点继续」。新增测试：连接中和不可用时找不到「正在指导」。S。

### B5 让模型调用的工具真正生效（P6、P7）

这一批由我直接读代码拟定，没有经过独立复核，动手前建议再请人看一遍。涉及 `lib/coach/coach_session.dart` 的 `_onToolCall` 和 `lib/pages/session/session_page.dart` 的 `_attachCoach`。原则：工具成功只在页面真的做了以后返回；做不到就如实返回原因，让模型自己转述。

1. **`end_set`**：`CoachSession` 加回调 `onEndSetRequested`。工具里有回调时只调用回调，不再直接调 `orchestrator.endSet()`。页面把它接到 `_setController.stop('coach_end')`，之后走现有的 `_onSetStopped('coach_end')` → `_finishSet` → `onSetStopped(clean:)` → `orchestrator.endSet(clean:)`，不会结束两次，也不会再出现「工具结束时一律当不干净」的问题。`coach_end` 本来就被 `_onSetStopped` 当作主动结束处理，只是之前没人发出。没有回调时（单元测试）保持旧行为。S。
2. **`pause_training` / `resume_training`**：加回调 `onPauseRequested` / `onResumeRequested`，页面接到 `_togglePause()`（只在页面当前状态和请求相反时调用）。`_togglePause` 自己会调 `session.pause()/resume()` 改状态机，所以工具里有回调时不要再调 `machine.pause()`，否则会转两次。返回值按调用后的状态机判断。这样「离开画面 15 秒自动暂停后说继续」也能恢复识别。暂停状态下 `start_set` 仍被拒绝（`training_state.dart` 的 paused 只允许继续和结束），提示词里已写「继续」用 `resume_training`，不用改。S。
3. **`correct_rep_count`**（按 D12，用完整做法）：
   - 不采用的最小做法（S），仅供参考：如实返回失败，`{'ok': false, 'reason': '次数以屏幕上的计数为准，现在改不了'}`，不再假装改了；同时把 `coach_prompts.dart` 里「以他为准」改成「承认可能数错了，告诉他屏幕上的数」。
   - **采用**完整做法（M）：`RepCounterOffset` 增加 `correctTo(n)`（运行中 `_start += n - shown`，暂停中直接改冻结值）；`EmbeddedSetController` 增加 `setCount(n)`，计数页更新显示并回报次数；`SdkPerceptionAdapter` 同步调整 `_offset`，保证下一次峰值从 n+1 报起；最后 `orchestrator.repCount = n`。三处要一起改，否则还是会被下一次峰值覆盖。
4. **`finish_training` 要求确认**：`CoachSession` 加 `_finishPending`。第一次调用只把它置为 true，返回 `{'ok': false, 'reason': '需要他明确说要结束，请先问他'}`；用户下一句转写之后，模型再次调用才执行，任何其他状态切换都清掉这个标记。页面的 `onFinishRequested` 在执行前先处理进行中的一组：如果在组中且次数达到 `minRepsForSet`，先把这一组记下再结束；`early` 参数传给总结页，不再丢掉。测试 `test/session/session_flow_page_test.dart:1272` 断言「不确认也直接进总结」，要改成两次调用。S。
5. **`set_rest_time`**：让模型知道结果。`SessionFlow.setRestSeconds` 改为返回实际生效的总时长（未生效返回 null）；工具结果写成 `{'ok': true, 'rest_total': 90, 'rest_left': 52}`，没生效时 `{'ok': false, 'reason': '现在的休息已经有 X 秒了', 'rest_total': X}`。工具描述补一句「seconds 是休息总秒数；他说再多休息一会儿时，在当前总时长上加」。可选：增加 `extra_seconds` 参数，直接走现有的加时逻辑，模型不用自己算。S。
6. **不足 2 次的组（按 D4）**：`_onSetStopped` 里先判断 `_pendingReview`，再判断 `minRepsForSet`；或者把原因 `review` 也当作主动结束。这样模型要求的复盘不会被吞掉变成「重新来」。其他原因不足 2 次时仍然重来，但 `redoSet` 的观察只写事实（「这一组只做了 N 次就停了，不算一组」），去掉「像真人教练一样简短地说一句」「不要说去看复盘」这类脚本句。S。
7. 新增测试（每项一条）：模型调用 `end_set` 后页面离开组中；语音暂停后计数冻结、语音继续后恢复；离开 15 秒后 `resume_training` 能恢复识别；`finish_training` 第一次被拒、确认后执行且进行中的一组进入总结；`set_rest_time` 传了更短的值时返回 `ok: false`；模型要求复盘的 1 次组进入复盘页。

### B6 电话与提醒（P8）

先做不需要决定的 1 到 4，再做依赖决定的 5 到 9。

1. **Prompt 不再让模型承诺「已改好」**（`lib/coach/persona_prompts.dart`）：给共用的 `_timeChangeRules` 加一个参数，说明「工具成功意味着什么」。聊天传「工具返回成功就是已经改好，用自己的话告诉他结果」；电话传「工具返回成功只表示记下了，挂断后才写入，结果会留在对话页」。删掉带引号的示例句「改好了，提醒电话也会跟着改」「我记下了，挂电话后就改好」（第 51、83、84 行）。同一文件第 52、82 行「如实说“这个我现在改不了，你可以在计划页自己调”」改成「如实告诉他现在改不了、可以在计划页自己调，用你自己的话说」；第 21 行示例「手腕这次很稳，上周还老塌」改成「说出具体是哪一点、和以前比怎样」。`test/call/call_session_test.dart:212` 断言的「不要答应，不要假装改了」保留。S。
2. **挂断后结果通知可能没出现**（`lib/call/call_controller.dart`、`lib/call/chat_inbox.dart`、`lib/pages/coach/ai_coach_page.dart`）：现在 `_finish` 先把状态设为结束，页面立刻退出，之后才写入改动和通知，回到对话页时通知可能还没到；提醒来电由 `reminder_host` 打开时，对话页更不会刷新。复核建议的最小改法：仿照 `plan_tools.dart` 里 `ScheduleChanges` 的写法，给 `ChatInbox` 加一个静态广播流，写入通知后发一次事件，对话页订阅后重新加载提示卡。这样两条入口都能覆盖。同时修掉通话页里永远为空的应用摘要：要么删掉 `_summary()`，要么在写入完成后再读结果。S。
3. **告别语被截断**（`call_controller.dart`）：6 秒告别兜底从收到 `end_call` 时就开始计时。在 `CoachAudioStart` 时，如果已经请求挂断，就取消旧计时器，改用一个更长的「说话上限」（新增 `CallLimits.speakingCap`，建议 15 秒），说完由现有的 `CoachAudioEnd` 正常挂断。S。
4. **训练中保护**：`trainingInProgress` 在生产代码里从未传入。用一个计数器（不用布尔值，避免两个训练页生命周期重叠时出错）：`SessionPage` 的 `initState` 加一、`dispose` 减一，`CallController` 默认读它。`PlanEditor.planLongTerm` 增加 `skipToday`，训练进行中时不挪今天这次，并在工具结果里说明。文字聊天的改时间也接上同一个检查。挂断后真正写入时再检查一次。M。
5. **关键词写记忆（按 D5）**：删除 `CallController` 里 `UserTranscript` 分支的 `memory.addBodyStatus(e.text, source: MemorySource.call)`，保留 `onSafety`。`memory_models.dart` 的导入还要保留。同步修改设计文档第 267、420 行。新增测试：先来一句命中关键词的转写，再来一次模型的 `save_body_status`，断言只有模型写的那一条。S。
6. **对话页通知口吻（按 D7）**：`chat_inbox.dart` 成功那句「刚才电话里说好的，我已经帮你改好了」按结果选标题：全部生效写「电话里约定的修改已生效」，有一部分附带原因（比如默认构建下偏好时间接口关闭）写「电话里约定的修改，有一部分要你再确认」。失败和未接来电的文字本来就是中性的，不动。测试 `chat_inbox_test.dart:34`、`ai_coach_page_test.dart:380,452` 改文案。S。
7. **提醒开场（按 D8，先真机对比）**：`call_session.dart` 的 `reminderOpening()` 保留事实和 160 token 预算，把 `[需要回应]` 改成「他刚接起来还没开口。按这通电话要做到的，用你自己的方式把提醒一次说完，上面的安排要让他知道，说完停下来等他。用口语说时间，不要念数字格式。这一轮只说话，不要调用任何工具。」问好、叫名字这些要求已经在系统提示词的 `_reminderFlow` 里。代码注释说只写目标时模型说一句就停，所以合并前先在真机上对比新旧两版。S。
8. **通话页安全提示**（`call_page.dart`）：「听到你说不舒服，记得先停下休息，有需要就咨询医生。」显示在 Lina 名字下面，改成「你提到身体不适：请先停下休息，必要时咨询医生。」S。
9. **安全关键词扩充（按 D6 不做）**：这次不做。以后如要做，在 B2-3 之后，只加明确的急症说法，不用「想吐」（「我想吐槽一下」会误触发，训练里会打断教练并停止发送动作观察）；可以用「要吐」「想吐了」，或者把「吐槽」加进无害短语，并补反例测试。

### B7 组中回应长度（P5，按 D3）

1. 文字改成风格提示：`observation_builder.dart:51`「不超过 12 个字」→「尽量短，一般不超过 12 个字」；`coach_prompts.dart:79`「组中不超过 12 个字」→「组中尽量短，一般十来个字」。保留每次峰值都要回应。测试 `observation_builder_test.dart:29` 的完整字符串要改。S。
2. token 上限先不动。先用 `tool/qwen_probe.dart` 或报告第 5 节第 1 项在真机上确认 24 token 会不会截断语音。如果会，再在 `CoachConfig` 加单独的 `maxSetReplyTokens`，默认值取适中的 36 左右，不要一下子放到 60。`coach_config.dart:20` 注释说「换算由桥接层处理」，实际在 `orchestrator.dart:139`，顺手改正。

### B8 记忆与隐私（只存本机）

这一批也由我直接读代码拟定，没有经过独立复核。

1. **Android 关闭自动备份**：`android/app/src/main/AndroidManifest.xml` 的 `<application>` 加 `android:allowBackup="false"`；如果目标 SDK 是 31 以上，再加 `android:dataExtractionRules` 指向一个排除全部数据的规则文件，否则新系统上的设备间迁移仍可能带走数据。iOS 上 `SharedPreferences` 写在 `NSUserDefaults`，会随 iCloud 或电脑备份，是否要把记忆改存到排除备份的文件，需要另外评估。S。
2. **日志不写用户原话**：`qwen_realtime_bridge.dart:434` 的 `linaLog(_area, '听到用户：$text')` 改成只记长度，比如 `'听到用户一句话（${text.length} 字）'`。如果调试时需要原话，放在 `kDebugMode` 判断里。`lib/utils/lina_log.dart` 的注释写着「不要传入……用户原话以外的隐私内容」，也改成「不要传入用户原话」。顺带检查其他 `linaLog` 调用是否带有工具参数或教练说的话。S。
3. **成长文字不替模型下结论**（`lib/memory/growth_profile.dart`）：去掉「已经改好了」「在好转」「之前改好过一阵又出现了」「比以前做得满」「比以前吃力」，改成数字：「最后一次出现在 N 天前，之后 K 组没出现」「最近 Y 组里出现在 X 组」「这次幅度比以前多/少 Z%」。`fixedAfterSets` 和 0.2 阈值随之删除。相关测试要改断言。S。
4. **Prompt 不再声称有聊天和电话摘要**：`coach_prompts.dart:43`、`persona_prompts.dart:16,43,72` 的「最近的训练、聊天和电话摘要」改成「最近的训练摘要」。如果以后要做聊天和电话摘要，应该由模型在结束时通过工具写入，不用本地模板。S。
5. **清除全部记忆**：只存本机时不需要墓碑，`MemoryService.clear()` 不再把被删笔记的原文写进墓碑；单条删除同理。按 D13，`clear()` 继续清掉偏好、身体状况、每组历史（成长档案）和训练摘要，弹窗文字改成如实列出这四项，去掉「训练记录不受影响」。S。
6. **删除同步代码**：`MemoryProvider.syncWithBackend`、`setSync`、`_synced`、`syncTick`，`SyncedMemoryStore`、`RemoteMemoryStore`、`MemoryApi`、`memory_merge.dart`，以及 `test/memory/memory_merge_test.dart`、`synced_memory_store_test.dart` 和 `memory_provider_test.dart` 里的同步用例。`memory_page.dart` 订阅了 `syncTick`，要一起去掉。`docs/lina-memory-api.md` 标为不再采用。这样「记忆只存本机」由代码结构保证，不再依赖构建参数。M。
7. 按 D13：退出登录时磁盘上的记忆保留（按用户 ID 隔离）；注销账号成功后删除该用户的本机记忆。S。

### B9 清理遗留代码（最后做）

1. **离线语音（按 D9）**：删除 `lib/voice/training_speech.dart`、`test/voice/training_speech_test.dart`、`lib/pages/work/pose_voice_page.dart`、`lib/voice/asr_service.dart`、`lib/voice/wake_word_service.dart`，更新 `README.md:69` 和 `test/coach/ai_coach_page_test.dart:122` 过时的注释。S。
2. **依赖与资源（在 1 之后）**：`pubspec.yaml` 去掉 `sherpa_onnx`、`flutter_tts`；`AndroidManifest.xml` 去掉 `TTS_SERVICE` 查询，改第 6 行注释；`ios/Runner/Info.plist:34` 的麦克风用途说明「语音唤醒和语音指令识别」改成实时语音教练（App 审核会看这句话）；`assets/models/asr`（102 MB）和 `assets/models/kws`（4.8 MB）只在磁盘上，没有打进安装包，可以删。重新执行 `flutter pub get` 和 `pod install`；`ios/Podfile.lock` 本来就过时，重新生成会带出一大段无关改动。M。
3. **`speakPrompt` 与 `audioOutput`**（`lib/voice/qwen_realtime_client.dart`）：没有任何调用方，连同 `_audioPending`、`_audio` 和相关分支一起删。把 `if (_speakTo != null && !audioOutput)` 改成 `if (_speakTo != null)`，现有两条断言仍会通过。S。
4. **`CoachConfig` 的 5 个未用字段**：`personLostAfter`、`personLostReminderGap`、`idleInSetAfter`、`pausedAskAfter`、`reviewPerSetLimit` 没有任何读取。设计文档里的「组中空闲 8 秒」「暂停 10 分钟询问」并没有实现，删掉字段时把它们记为未实现的功能。S。
5. 可选：`AboutPage`、`CacheListPage`、`FileUploadPage`、`TextContentPage`、`AvatarDialog` 等没有入口的页面，确认不再规划后再删。

## 三、顺序与冲突

建议顺序：B0 → B1 → B2 → B3 → B4 → B5 → B6 → B7 → B8 → B9。所有决定已定（见第一节），按批次顺序做即可；动手前先完成「建立版本管理」。下面这些文件被多批修改，同一时间只能有一个人改，按批次先后来：

- `lib/pages/session/session_page.dart`：B2-4（静音）、B3-3、B4-2、B4-3、B4-5、B5 全部、B6-4。B5 改动最多，放在 B4 之后。
- `lib/coach/observation_builder.dart`、`orchestrator.dart`、`coach_prompts.dart`：B3 内部按 1 → 2 → 3 的顺序，B7 在 B3 之后，B8-3 的成长文字也会出现在这两处观察里。
- `lib/coach/coach_config.dart`：B3-2 删疲劳阈值，B7-2 可能加 token 字段，B9-4 删 5 个未用字段，按这个顺序。
- `lib/voice/realtime/qwen_realtime_bridge.dart`：B2-1 → B2-2 → B2-4，B8-2 改日志。B2-1 的重置列表不能包含 B2-4 的静音标记，否则重连后静音会失效。
- `lib/coach/persona_prompts.dart`：B6-1 和 B8-4 改相邻的行，一起提交。
- `lib/call/call_controller.dart`：B6-2、B6-3 都改挂断时序，一起改、一起测；B6-5 删关键词写入。
- `lib/coach/safety_keywords.dart`：B2-3 先改分句，B6-9 如果要做放在之后；B2-3 会让电话里多一些命中，所以最好和 B6-5 同时上线。
- `lib/pages/coach/ai_coach_page.dart`：B1、B6-2、B6-4。
- `lib/voice/qwen_realtime_client.dart`：B9-3 删除代码；如果以后做「聊天重连后带上历史」，在它之后改。
- 共用测试 `test/session/session_flow_page_test.dart`：B3-3、B4-3、B4-6、B5-4 都会改它，在最后一个改它的批次里统一更新。

## 四、这次没有给出改法的问题

- **聊天重连后历史丢失**：断线后新会话没有之前的对话，提示词也只在第一次发送时构建一次，训练和电话里新写的记忆进不了聊天。复核认为原方案需要改：回放历史时要排除正在发送的那条消息，从通话页返回时要避开 `_sending` 状态。工作量 M，建议在 B1 和 B9-3 之后单独做。
- **凭证失败时不强制刷新**：凭证在内存缓存约 29 分钟，鉴权失败时不会重新获取。需要先确认服务端鉴权失败的返回形式，再决定在哪一层清缓存。
- **训练里的 `onSafety` 没有接线**：关键词命中时训练页不记录任何东西。按「只由模型写记忆」的原则，这可能本来就是对的，需要你确认要不要在训练报告里留个标记。
- **安全命中后屏幕计数和达到目标自动结束不停**：要不要一起暂停，属于产品决定。
- 训练页的麦克风没有做半双工，只靠系统回声消除，教练自己的声音是否会被录成用户说话（比如教练问「疼不疼」触发关键词），需要真机验证。

## 五、改完后要验证的

- 每批改完跑 `flutter test`，B0 之后应当全部通过。
- B1 之后冷启动 App，按报告第 5 节第 0、10 项确认新 API Key 生效、聊天失败时只显示系统提示。
- B2、B5 之后做报告第 5 节第 3、4、5、8、13、14 项。
- B3、B4 之后做第 2、6 项，并对比原地休息页和复盘页的文字与教练说的话是否一致。
- B6 之后做第 12 项，另外测一次提醒来电：挂断后对话页是否马上出现结果通知。
