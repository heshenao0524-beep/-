# YOLO 联动 MobileNetV3 腕部识别与语音播报：集成方案

**目标项目：** `D:/Keep/work/1/fullter_-li-na`（本次读取到 `master` 的 `4207f0b`）。  
**状态：** 待确认的设计方案；不改应用代码、不复制模型进 App、不启动训练。  
**首发范围：** Android 坐姿推胸，训练中持续检查锁定训练者的双腕，确认塌腕后自动播报；其余动作和 iOS 保留当前行为。诊断、试点播报、默认启用是三个独立验收阶段，不把现有权重直接当生产模型。

## 1. 已核对的基线

- 「迁移」聊天记录与本地 Git 一致：原项目已包含迁移提交 `146a843`，不再以旧迁移工作区为开发目标。保留自动选人、`TrainerLock`、SDK 计数、规则、静默观察项以及已删除的 `push_extension`。迁移聊天明确保留低帧率限制：此方案不修改 10fps 下 SDK 躯干指标的行为；新腕部状态不依赖该躯干比例规则。
- [动作详情页](D:/Keep/work/1/fullter_-li-na/lib/pages/home/exercise_detail_page.dart#L343)的「开始 AI 指导」仍只是提示建设中。目前 [计数页](D:/Keep/work/1/fullter_-li-na/lib/pages/counter/exercise_counter_screen.dart#L635) 有真实 YOLO/SDK 链路，但用户不能从该按钮直接走通；接回入口是交付的一部分，与迁移聊天中计划的入口修复去重。原计数页是本次接入点，不是 `pose_voice_page.dart` 示例，也不是大模型聊天教练。
- Android 已有 LiteRT 2.1.5，App 已依赖 `flutter_tts: 4.2.5`，Android manifest 已声明 TTS 服务查询。无需安装另一个 TFLite 插件，无需唤醒词、麦克风、ASR 或调用 Qwen。
- 已定位 [seed42_normal_fp32.tflite](D:/Keep/MobileNetV3-Small/exports/seed42_normal_fp32.tflite) 及[导出报告](D:/Keep/MobileNetV3-Small/exports/seed42_normal_fp32.json)，大小 2,325,988 字节，SHA-256 `4fbe0a056816be10f64aaa6e4fe0a7d8ae2168411d8dbadfb03fa310db494526`。读取 FlatBuffer 核实输入 float32 `[1,224,224,3]`，输出 float32 `[1,3]`。报告中的 `E0_seed42_normal/best.keras` 已不在原路径；现有 `E0_seed42_normal_best/best.keras` 在导出脚本的固定随机输入上与 TFLite 最大绝对差约 `5.36e-7`，与报告吻合；这是强一致性证据，不等于已验证两个 Keras 路径的文件哈希。这份导出应按 **E0 seed42** 管理，不标为 R1。不要复制 `INITIAL_UNTRAINED_wrist_fp32.tflite`。
- 与该导出一致的 [候选训练记录](D:/Keep/MobileNetV3-Small/runs/E0_seed42_normal_best/test_metrics.json)显示：测试准确率 61.53%，Macro-F1 49.16%，塌腕召回 63.60%；正常样本 202/671 被判为塌腕，看不清仅判对 15/130。这是**单帧原始分类**结果，不是加了时间门槛后的播报结果。验证集上单靠将塌腕分数提到 0.80，也只有约 14.18% 的帧级召回；不能只提高阈值就默认开放语音。

## 2. 接法取舍

| 接法 | 决定 |
| --- | --- |
| **原生同帧腕部推理 + Flutter 确认事件 + 本地语音** | 推荐。YOLO 仍跑姿态，Android 复用像素和 LiteRT，Flutter 继续决定锁定的是谁与何时提示。SDK 继续只处理几何输入；摄像头、计数与腕部的故障互相隔离。 |
| 把 YOLO 模型换成腕部分类、另开相机或传全帧给 Dart | 不采用。换模型不能再定位腕部；第二路相机或 JPEG/跨平台整帧会额外拷贝，难保证同帧且容易降低姿态帧率。 |
| 把腕部分数直接写进 SDK 通用几何规则 | 不采用。会把模型、线程和时序耦合到迁移好的 SDK；没有必要为新播报改变已有计数或规则输出。 |

```text
CameraX 当前分析帧 → YOLO26 pose（不替换）
  ├─ 姿态事件 → PoseFrameAdapter → TrainerLock → 原 SDK 计数 / 规则
  └─ 同帧像素 + 对应关键点 → 腕部 ROI → MobileNetV3（单工作线程）
                              ↓
     同组、同帧、同一锁定人 → 左右腕分别确认 → 屏幕提示 / 中文播报
```

## 3. 模型、实时取图与接口

### 3.1 模型资产和加载

- 将明确选中的 FP32 产物及精简清单放到 `assets/models/wrist/`，由 [pubspec.yaml](D:/Keep/work/1/fullter_-li-na/pubspec.yaml)显式登记。不要把 Keras、训练图片、整个训练目录或绝对训练路径打包。清单固定 `modelId`、TFLite SHA-256、标签顺序和预处理版本；替换权重必须更新清单、重跑对齐校验和播报阈值校准。
- 新建 Android `WristClassifier.kt`，复用 [LiteRtModel.kt](D:/Keep/work/1/fullter_-li-na/packages/ultralytics_yolo/android/src/main/kotlin/com/ultralytics/yolo/LiteRtModel.kt#L27)的 CPU float 路径；用 APK 打包资产验证签名名、真实张量规格、布局和分数，不把 wrapper 推测的 square-RGB 当唯一依据。若现有 wrapper 无法按实际签名取形状，只给腕部加载适配，不改变姿态模型默认行为。一个会话只加载一个版本，复用输入缓冲；不走 YOLO 的通用图片分类后处理。
- 输入先按训练约定取正向 RGB，双线性等比例缩放居中补黑至 `224×224`，再 `/255.0`，不进行运动模糊或第二次归一化。模型内已完成 `[-1,1]` 变换，输出 softmax 顺序固定为 `normal / dorsiflexion / unclear`；不重复 softmax。失败时标记「腕部识别不可用」，不触发 YOLO 的致命 `modelError`。

### 3.2 同帧裁剪和调度

- 在 [YOLOView.kt 的 `onFrame`](D:/Keep/work/1/fullter_-li-na/packages/ultralytics_yolo/android/src/main/kotlin/com/ultralytics/yolo/YOLOView.kt#L1508) 中 `p.predict(...)` 返回后取**同一次分析帧的 Bitmap 和检测点**。姿态点是正向图像像素，原 Bitmap 仍在传感器方向；按 [ImageUtils.kt](D:/Keep/work/1/fullter_-li-na/packages/ultralytics_yolo/android/src/main/kotlin/com/ultralytics/yolo/ImageUtils.kt#L183) 的相同旋转定义对齐。仅预览镜像，前摄不交换解剖左右；不使用屏幕叠层坐标、相邻帧或 YOLO 的 320 输入张量裁腕。
- 新建 `WristCropper.kt`，先对齐 [crop_wrists.py](D:/Keep/MobileNetV3-Small/crop_wrists.py#L135)：左肘腕索引 7/9，右 8/10；肘腕置信度 ≥0.35；选择前臂、可靠上臂 ×0.85 与肩宽 ×0.65 中最大的可用尺度，最小参考长度 24 px；以腕为中心，边长 `ceil(max(64, 2.2 × 参考长度))`；完整方框可平移但不截小，过贴边无效。约定以 Python 的精确验证和合成坐标夹具为准，训练裁剪用 YOLOv8，真机换成 YOLO26 后仍需对标真实画面。
- 真机腕部像素来自分析帧：当前页面请求 `480×360`，`720p` 并非该分析帧的实际尺寸。先量实际分辨率、有效 ROI 比例和原因；如果细节不足，单独比较更高分析分辨率和姿态掉帧，不静默改低质量门槛，不更换姿态模型。
- 每次姿态推理都有机会送入腕部分支。用采集时间做**独立**限速，初始以 **5 次/秒，每次最多推两腕**做性能与回放；只有确认双腕吞吐、队列和姿态帧率达标，才提高到更高频或每个 YOLO 输出帧。使用一个独立 worker、最多一帧在途、无等待队列，忙就跳过，不用旧结果冒充本帧。只复制实际 ROI 缓冲并移交所有权，不保留 `ImageProxy`、不在相机线程等待分类。不使用现有姿态 `inferenceFrequency` 限腕部；不修改 SDK 采样频率。
- **试点支持单人已锁定。** 原生只在帧内唯一通过已有姿态解析条件的候选可识别时计算；Flutter 仍用 `TrainerLock` 验证该帧身份。多人或身份有歧义则腕部不可评估，原多人动作计数逻辑不变。后续需要多人健身房覆盖时再把预算扩展到有限候选，只消费锁定人自己的结果；不改成“每帧认最大的人”。

### 3.3 跨原生与 Dart

- 在 [YOLOPlatformView.kt](D:/Keep/work/1/fullter_-li-na/packages/ultralytics_yolo/android/src/main/kotlin/com/ultralytics/yolo/YOLOPlatformView.kt#L174)沿用低频 typed event 直发方式，添加独立原生方法（启停并带 `sessionToken`）和 `type=wristInference` 事件；[Dart YOLOView](D:/Keep/work/1/fullter_-li-na/packages/ultralytics_yolo/lib/yolo_view.dart#L153)已有 typed event 分流，[YOLOViewController](D:/Keep/work/1/fullter_-li-na/packages/ultralytics_yolo/lib/widgets/yolo_controller.dart#L249)增加腕部订阅。不要把腕部结果送入会吞并姿态帧的 `pendingStreamData`，也不要把异步结果回填到“最新姿态帧”。
- 事件至少含：`sessionToken`、`captureTimestampNs`、`analysisInputFrameIndex`、原始 `detectionIndex`、`modelId`，左右腕各自三分数或不可评估原因、原生处理耗时。不传图像、视频。给 [PoseFrameAdapter](D:/Keep/work/1/fullter_-li-na/lib/fitness/pose_frame.dart#L42)保留原始检测索引，避免无效人在 Dart 被过滤后重排；索引只是帧内关联，不能当 track ID。现有 SDK 的 `toMessage` 序列化保持原样。
- Flutter 用固定小容量关联缓存按 token、时间戳、帧索引与原始检测索引匹配（两种到达顺序均可）。有效窗口暂定 300ms，用单调钟测应用侧等待；在原生实际投递时也检查该结果从 analyzer 收到帧至今的单调时钟年龄，超过 300ms 不发。不混用 Dart 时间、系统墙钟和 CameraX 传感器时间计算延迟。找不到已被锁定的同帧人物、重复、倒序、过期、镜头重绑或跨组结果直接丢弃。姿态事件若被合并丢弃，对应腕部结论无效，不补找其他帧。若会话内 0.5 秒没有新的有效腕部结果，侧别状态改为不可评估并撤销待播资格，不能一直显示或播报上一个状态。

## 4. 从分类到语音：判断一直运行，播报只在确认时发生

产品起点：**仅训练进行中**持续判断，不按动作阶段停止分类，从而满足推出、回位期间都在检查。准备、暂停、无锁定人、失锁、后台、页面退出及不可评估不播。若独立真机试点显示某一动作阶段误报集中，再对该动作单独增加经验证的阶段门槛；不拿可能陈旧的 SDK `row.phase` 硬拦当前帧。

| 判断或播报项 | 试点初值（不是生产阈值） |
| --- | --- |
| 单腕候选 | ROI 可评估；`dorsiflexion` 为最高分且 ≥0.80；`unclear` 最高、裁不到或结果过期都不构成确认。 |
| 持续证据 | 按**左、右分别**处理：5Hz 时至少连续 3 个有效塌腕候选，首尾 ≥0.40 秒，相邻 ≤0.30 秒；对高采样率用时间跨度和样本数双门槛，不在 3 张高帧率图后立即播。中间出现正常、看不清、判定失败或太长断档，清除候选；单纯没有请求采样不是一条正常观测。 |
| 触发 | 新的确认事件只播一次；左「左手手腕保持中立」、右「右手手腕保持中立」。若处理同一帧时双侧均首次确认，合成「双手手腕保持中立」；若另一侧稍后确认，走同样的时效与冷却，不事后补念过期的侧别。 |
| 恢复和去重 | 持续保持同一塌腕即使冷却结束也不重复；同侧只有正常为最高分且 ≥0.70 持续 ≥0.60 秒后才允许新的异常事件。看不清/失联让当前结论失效、撤掉待播资格，**不视为恢复正常**；失锁停止该组，重开组才重新选择人。全局播报冷却暂定 5 秒。 |
| 音频调度 | 一次仅一条，不堆队列。同一时刻忙时只可保留一条最新事件，只有仍确认、未过期（建议 1 秒）、仍同组且未静音才可播；否则直接丢。确认与播报不阻塞姿态回调或 worker。 |

- 在 App 侧新增可纯测的 `WristFeedbackGate`，输入仅为同帧、同人的有效侧别分数 / 缺失及采集时间，输出新异常事件和当前状态。新增训练页专用 `TrainingSpeech` 持有一个 `FlutterTts`，配置 `zh-CN`，借用现有教练的系统 TTS 设置但不调用 ASR/Qwen。屏幕放「腕部提醒」和静音入口；只在试点构建显式开启时允许腕部语音，未达到验收默认静音。TTS 无中文语音包、初始化/播报异常或超时，都保留文字和现有计数；系统语音可能联网，不能把所有 TTS 引擎都宣称为离线，如需完全离线则锁定已安装的离线语音或另用本地固定提示音频。
- [计数页现有 SDK errors](D:/Keep/work/1/fullter_-li-na/lib/pages/counter/exercise_counter_screen.dart#L277)仍显示原有结果；首版**只给腕部事件增加语音**，不把现有规则的 `active_rules.FAIL` 批量变成语音（其中有静默观察项）。
- `_stop` 会等待已经在途的 SDK 帧；现有 `_generation` 不是同步停语音的保证。停止/换镜头/退出/后台/静音时，先同步失效相应 token、清空待播、停止当前 TTS，再异步清理。静音仅停音频，腕部视觉仍可运行，重新打开不重播静音期间的旧事件；native worker 的 create/run/close 串行，换摄像头或退出使旧回包无效。默认不抓拍、不上传，调试日志仅记模型版本、结果、拒绝原因、耗时及播报事件。

## 5. 改动位置及逐步验收

| 阶段 | 改哪里 / 交付范围 | 通过条件 |
| --- | --- | --- |
| **1 · 接回训练入口** | `exercise_detail_page.dart` 的 `_startTraining`；将计数页现有动作编码映射提到共享处，详情页与计数页共用。与「迁移」聊天正在计划的入口修复只做一次。 | 动作库和今日计划都可进入支持动作的 `ExerciseCounterScreen`（先验坐姿推胸）；不支持时明确提示、不启动相机，手动训练路径不变。当前有测试预期“不支持也进入再提示”，修复时显式调整该条测试，不能当作无关失败掩盖。 |
| **2 · 离线模型与金标** | 打包资产、清单、`WristCropper.kt`、`WristClassifier.kt`。 | 用固定张量及三类真实 ROI 比对桌面 TFLite/Android LiteRT，三类分数绝对差建议 ≤1e-3；用 Python/Kotlin 对齐 ROI、双线性和有效边框行为，覆盖前后摄、0/90/180/270°、贴边、颜色通道和左右腕。APK release 能加载正确模型；缺资产、坏模型、坏标签时 YOLO/SDK 照常。 |
| **3 · 实时静默联调** | `YOLOView.kt`、`YOLOPlatformView.kt`、Dart controller、`pose_frame.dart`、计数页；仅诊断。 | 构造错人、多候选、乱序、重复、丢帧、换镜头、跨组、结果复制与过期夹具，保证不会串人/串组。回放比较关/开腕部时 SDK 计数及原规则输出；真机对照同视频测姿态有效帧率、采集间隙、腕部延迟与覆盖，建议姿态有效 FPS 下降 ≤10%、无新增因腕部导致的 >250ms 锁人丢失、腕部端到端 P95 ≤200ms、10 分钟热机无队列积压。 |
| **4 · 试点语音** | `WristFeedbackGate`、`TrainingSpeech`、小型页面入口及关停。沿用 `test/counter/fitness_tuning_test.dart` 的事件注入方式。 | 用假时钟/TTS 先测：单帧不播、同侧持续只播一次、同帧双侧合并、自然缺失不能触发、遮挡不允许重播、可靠恢复后可再播、忙时丢过期、停止/失锁/静音后无迟到语音、TTS 缺失时文字可用。Android release 真机确认文字/中文声音、媒体音量、蓝牙、热机、切镜头和切后台。 |
| **5 · 校准与上线判断** | 收集另行同意的离线验收视频，不把 App 输入默认保存；按人员/视频拆校准集与独立验收集。 | 覆盖清晰、真实拖影、暗光、遮挡、多人及前后摄；按**塌腕事件**统计正常训练每分钟误播、真实塌腕事件召回、从开始到实际出声延迟、左右侧正确率与不可评估比例。默认启用的建议门槛：正常训练误播 ≤0.1 次/分钟、可评估塌腕事件召回 ≥70%、真事件播报 P95 ≤1.2 秒、首发支持机位中可见腕覆盖率 ≥80%；同时报告全量事件召回、分层样本数，对样本不足或不达标的场景不做默认启用。 |

第 1–4 阶段交付的是**可自动播报的受控试点版**，不是永久静默的诊断版；第 5 阶段通过后才另行决定生产默认开启。正式验收前冻结标注和指标：以人工独立标注的同侧持续异常区间为真事件，播报开始落在同侧区间且未匹配过才算命中，正常时段播报为误播，同侧重复另计；双侧语音分别与对应侧匹配。可评估范围以人工标注的画面可见性定义，不用模型自己的裁剪成功来筛掉难例。建议独立试点至少覆盖 10 位训练者、60 分钟正常片段和 50 个可评估真实异常事件，并按人/视频报告区间或分布；不足只记录试点数据，不据此放开默认开关。

实施时固定基线提交与模型哈希，先写失败测试再改代码，分别执行 `flutter analyze`、`flutter test`、SDK 测试及 `flutter build apk --release`，记录是否出现**新增**失败。历史合并验收记录中的存量失败不能当作当前测试结果；已批准保留的 10fps 行为保持不变。关掉腕部开关应立刻跑回旧路径，不需要回滚迁移或重装姿态模型。

**默认决策待确认：** Android + 坐姿推胸先试点，使用当前 E0 seed42 权重；训练时持续看双腕，确认后自动播报，生产默认启用必须经过独立真机验收。如果上线范围必须包含 iOS、所有动作或多人连续提醒，需分别补端侧运行时、适用动作数据和人选策略，不能把 Android 单人试点的结论外推。
