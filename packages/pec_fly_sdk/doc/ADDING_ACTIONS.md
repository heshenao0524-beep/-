# 统一周期计数与新增动作接入规范

## 当前实现

本副本在原有 `evaluator/config.dart`、`typed_evaluator.dart` 和 `session/typed_session.dart` 内扩展，保留公开 `PecFlySession`、worker、历史帧及端点事件结构。默认走 `_segment`；坐姿推胸配置了 `counting_wrist_travel_min`，在同一评价器内改走腕部位移计数路径 `_segmentWristTravel`。

| action_id | 动作 | 特征 | 周期 | 当前评价范围 |
|---|---|---|---|---|
| pec_fly_handle | 蝴蝶机夹胸 | 原双腕横向间距 | open_close_open | 原评价规则，耸肩合拢/展开各30%～70% |
| seated_chest_press | 坐姿推胸 | bilateral_projection_v1，左右向内 | return_effort_return | 不同步、节奏、肩倾斜继续反馈；三条通用规则仅观察 |
| flat_chest_press | 平板推胸 | bilateral_projection_v1，双侧向上 | return_effort_return | 本轮仅计数；未验证的纠错规则禁用 |
| incline_chest_press | 坐姿上斜推胸 | bilateral_projection_v1，本机位双侧向上 | return_effort_return | 不同步、肩倾斜继续反馈；推出不足、回位过快、耸肩仅观察 |
| dumbbell_lateral_raise | 哑铃侧平举 | bilateral_projection_v1，双侧向上 | return_effort_return | 计数跨front/斜机位通用；raise_short/raise_over/front_raise为静默占位规则 |
| seated_shoulder_press | 坐姿推肩 | bilateral_projection_v1，双侧向上 | return_effort_return | 计数跨front/斜机位通用；press_short/lower_too_deep/elbow_back为静默占位规则 |
| rear_delt_fly | 后飞鸟 | bilateral_projection_v1，背面机位双侧向外 | return_effort_return | 仅back机位；bilateral_sync/shrug_ratio/open_over为静默占位规则 |

肩部三个动作的return/effort参考和各规则阈值均为按截图估计的占位值，未用视频标定；新增指标`upper_arm_over_shoulder_width`（肩到肘画面长度/肩宽）仅供elbow_back假设验证。App创建会话时机位取动作的`required_view`，后飞鸟因此以`back`运行。

内置坐姿推胸使用统一投影特征；旧 `seated_chest_press_front_v1` + `chest_press_causal_reversal_v1` + `retract_push_retract` 配置仅在不启用已移除的push_extension时仍可解析。与当前内置action/profile兼容、且不启用已移除规则的旧投影rules覆盖仍有效，可启用其他传统规则并屏蔽新增规则，不自动改写或升级。周期不匹配或启用push_extension的旧文件校验失败后回退内置规则，不会回退到旧action/profile。

## 配置职责：动作、机位、参数

- `actions/<id>.json`：动作身份、特征算子、左右投影方向、阶段名称、计数模式、支持机位、profile/rules文件路径。
- `profiles/<id>/<camera>.json`：机位标识、固定坐标/尺度约定、质量和滤波设置、左右各自的回位/发力标定参照、标定来源及限制。
- `rules/<id>.rules.json`：`cycle_counting`周期参数，以及独立纠错规则的阈值、持续证据和评价阶段。

尺度由当前训练者的稳定肩部窗口估计后冻结；行程参照来自已选机位profile，不在每次动作中自动缩小，也不使用整段未来极值归一化。各动作可使用不同参数；共用的是参数语义与周期算法。

### 动作特征例子

```json
{
  "feature_extractor": "bilateral_projection_v1",
  "rep_segmenter": "causal_reversal_v1",
  "rep_cycle": "return_effort_return",
  "required_view": "front",
  "motion_feature": {
    "mode": "bilateral",
    "normalization": "session_shoulder_width",
    "phase_labels": ["PUSHING", "RETURNING"],
    "left": {"point": "left_wrist", "origin": "left_shoulder", "axis": [-1, 0]},
    "right": {"point": "right_wrist", "origin": "right_shoulder", "axis": [1, 0]}
  }
}
```

这是坐姿推胸方向示例；平板和上斜的左右axis均为 `[0,1]`。坐标原点位于同侧肩部；可选其他已列入profile.primary_required的关键点对，SDK不会执行JSON中的自定义公式。两侧point/origin必须不同且在必需点清单中；双肩、双腕仍为当前接入的基本要求。

设冻结肩横轴eH的画面x方向为正，eU=(eH.y,-eH.x)为其朝画面上方的垂直轴，B0为固定肩宽。axis=[a,b]必须为单位向量：

```
x_side = dot(point-origin, a*eH+b*eU) / B0
q_side = (x_side-reference_return) / (reference_effort-reference_return)
q = (q_left+q_right)/2
```

发力时x与q都应增加；effort参考必须大于return参考。投影允许负值，q不裁剪到[0,1]。COCO左右映射、预览镜像与实际输入坐标须核验；上述左右方向不能脱离当前机位直接复制。

动作required_view、profile.motion_reference.view、rules.observation_view须保持配置一致；显式机位须在action.supported_views中，否则投影会话拒绝创建。view=unknown保持未确认，不再替换为front，相关规则返回UNKNOWN。坐姿/上斜声明front、left_oblique、right_oblique并不意味着各机位已标定；profile仍是原front试验参照，App仍显式使用front，没有新增斜机位选择入口。

### 机位参照例子

```json
{
  "motion_reference": {
    "view": "front",
    "camera_id": "seated_front_machine_A",
    "status": "trial_not_independently_validated",
    "left": {"return": -0.68, "effort": -0.42},
    "right": {"return": -0.68, "effort": -0.42}
  },
  "endpoints": {"endpoint_radius_sec": 0.06}
}
```

本轮视频试验参考：坐姿两侧=-.68/-.42，平板=.12/1.18，上斜=.08/1.28，单位B0。当前先用左右相同参考验证主周期；部署前应按目标机位分别标定左右，不能当跨人通用标准。新投影profile不使用旧distance_open_ref/distance_close_ref或side_progress，避免同一参数维护两份。蝴蝶机保留原机位标定格式。

### 周期参数（rules JSON顶层）

```json
{
  "cycle_counting": {
    "mode": "bilateral",
    "minimum_phase_excursion_q": 0.35,
    "minimum_side_excursion_q": 0.15,
    "endpoint_reversal_q": 0.10,
    "reversal_confirm_sec": 0.10,
    "maximum_observation_gap_sec": 0.25,
    "maximum_sample_interval_sec": 0.10,
    "settled_return_sec": 0.20,
    "near_return_fraction": 0.85,
    "maximum_settled_range_q": 0.06,
    "minimum_stable_samples": 5
  }
}
```

三种推胸共用这组试验值。最小阶段行程是相对阶段起点的q变化，不是绝对q门槛。每侧都需有同方向的最小运动证据，避免一侧静止时均值制造双侧完整周期；不同步程度不直接决定是否计数。

蝴蝶机也已迁入同一cycle_counting配置，保留原.25q行程、.05q反向、.08秒确认、.95回位及.15秒停稳。minimum_side_excursion_q=0表示沿袭其原合成信号门控；投影动作必须>0。蝴蝶机停稳进度极差由原距离门槛等值换算，当前约.007171q，修改机位标定跨度时应重新核对。新配置中不再在realtime_feedback重复存储周期数值；未含cycle_counting的完整旧配置继续使用原入口参数。

## 共用状态机与计数语义

1. SEEK寻找可靠起点；发力进度累计达到最小阶段行程，进入发力阶段。
2. 发力阶段追踪最大q，回落达到endpoint_reversal_q且持续reversal_confirm_sec，确认发力端。
3. 回位阶段追踪最小q，回位行程也需足够；确认再次发力时完成上一周期，或在起点邻域持续停稳后完成。
4. 停稳路径要求窗口内均回到本次起点的near_return_fraction范围；时间跨度、样本数、相邻采样间隔及进度极差同时满足。
5. 一个周期只完成一次，停在端点不重复计；中段停顿不完成。开头缺失发力不补计，结束未回位不强行补计。

推出不足或不同步可以与一次计数同时出现；计数容差不等于动作合格标准。回位反向路径仍允许幅度不足但可分辨的往复动作记录一次；若需评价回位不足，应增加独立评价规则。

关键点低置信度、出画或错误几何帧不累计确认；长缺失超过配置间隔丢弃被打断周期，重新寻找起点，不填零或跨缺失插值。短缺失附近的极值不能当可靠起点，投影入口会在同一回收邻域寻找具备完整观测窗口的锚点，找不到则等待，不降低质量门槛。

当前仅实现bilateral往复计数。single/alternating、角度特征等未实现能力明确拒绝，不能通过改mode字段获得。保持固定完整周期口径；若未来需要“看到发力端即计数”，应另定义协议，而不是在同一组中切换口径。

## 规则、速度与协议

投影后的D_raw/D_filtered表示左右平均有符号投影（单位B0），qLeft/qRight/q表示各自归一化进度；不能再解释为腕—肩欧氏距离。蝴蝶机D字段仍为原横向腕距，原输出保持一致。

节奏复用有效运动时间逻辑；投影信号发力方向为正。不同步在整个确认发力阶段分别估计左右有效运动开始/结束，取两种时间差最大值，暂>.30秒FAIL，等于PASS。各自速度门槛仍以B0/s配置，不能把角度速度与投影速度混用；本轮投影速度为试验参数。没有可靠左右完整观测时UNKNOWN，不用0秒代替。

传统push_extension已彻底移除，不再提供175°评价、配置占位或调参入口；启用该规则的覆盖明确拒绝并回退内置，用户文件不改写。坐姿/上斜旧像素耸肩及elbow_height_open均禁用。坐姿的push_short、elbow_rise、shrug_ratio仅观察；上斜已退休elbow_rise，App读取旧规则覆盖时忽略它，不改写原文件。其余有效旧覆盖仍可调整。观察项计算并记录，不产生对应的实时 errors；完整动作的最终 FAIL 可以进入训练页顶部的事后纠错，但不播报。平板仍仅计数。

实际阈值以对应的内置规则 JSON 或有效规则覆盖为准。当前上斜内置试验候选：推出相位中任一可判侧的腕高峰值（wrist_rise_over_torso）低于0.31为推出不足；回程相位时长小于或等于0.60秒为回位过快，不扣回程中途停顿，也不计推出端等待。两项都仅观察，尚未做真机标定。字段及证据语义见[CONFIG.md](CONFIG.md)。

新周期输出rep_cycle=return_effort_return，阶段名取action.motion_feature.phase_labels。为兼容原调用，open/close和opening/closing字段保留，对应回位/发力；push/retracted别名也保留。外部接入应以rep_cycle与阶段配置解释含义；开头/结尾截断仍记录相应状态，不增加completed_reps。

## 后续新增动作步骤

1. 确认动作和机位是否具有可靠的二维往复投影；明确人体侧别、发力轴及完整周期口径。
2. 如果可复用bilateral_projection_v1，复制最接近的动作三件套，修改ID、名称、路径、方向、机位及左右固定参照。profile/rules.exercise必须与action_id一致。
3. 只启用已实现且已为该动作验证的纠错规则；投影动作保留return_range条目（可禁用），否则校验失败。push_extension不再要求或支持；历史enabled=false占位仅作为未知禁用条目接受，不会计算。现有五种metric_threshold指标可配置复用，全新指标仍需SDK代码；未标定规则保持feedback_enabled=false。
4. 以PecFlySession.validateConfig和真实createSession校验，回放正常、错误、静止、单侧静止、短缺失、长中断、中途停顿、截断起止、不规则采样、低帧率及不同机位。确认次数、端点和UNKNOWN语义，验证不影响既有动作。
5. SDK调用方可以直接传新三件套，无需在Dart追加动作ID分支。Flutter App仍须在actions/index.json加入ID并将三件套列入pubspec.yaml；动作列表沿用现有页面，不新增worker。
6. 若投影不可观测，或者需要角度特征、单侧/交替计数及新纠错指标，则先在已有对应层补实现与测试，不能仅增加JSON。

App外部规则覆盖根据内置动作目录和规则路径解析，不再单独维护第二份动作ID白名单。已登记动作的`<应用文档目录>/fitness_overrides/<action_id>.rules.json`支持完整规则覆盖，校验通过后下一组生效。动作目录、动作定义、机位profile仍是内置资产；本轮没有新增远程动作目录/profile下载，所以不能只向手机目录丢三份JSON就新增动作。更新已接入动作cycle_counting数值无需重装，改变内置特征或机位profile仍需重新打包。

## 历史验证与限制（非本次增量迁移验收）

以下保留统一周期阶段的历史记录，其中“本轮”指该历史阶段，不代表2026-11-11增量迁移的当前测试数量或真机结论。

本轮实际Dart SDK回放：坐姿20261020_153321为4次、平板20261020_155640为3次、上斜20261020_154905为3次。使用本次指定视频的YOLO26n、640输入、桌面PyTorch姿态输出；不是手机TFLite实测。平板容器报告388帧、OpenCV实际解码387帧，按实际帧回放，未补造尾帧。

蝴蝶机13场景、2708帧完整JSON与修改前字节一致；包括计数、错误、缺失、尺度变化、低帧率、静止和耸肩两种模式。SDK测试涵盖三种投影方向在10/15/30fps、单侧静止、稀疏采样、长缺失、截断、重置快照、新ID配置与非法参数。

SDK 96项、Flutter应用61项测试全部通过，SDK及应用相关源码严格静态分析通过。最终回放汇总与配置/输入输出校验值见 `D:/Keep/work/unified-cycle-three-videos/SDK统一周期验证.json`。修改前最小源码快照保留在该目录的 `before_unified`，不含构建缓存、模型等完整运行依赖。

视频参考和周期参数是在这些样本上探索选定，不能作为跨人准确率。没有进行肩背动作视频验证、交替计数、Android真机或新APK构建。相关原始姿态、SDK输入输出和汇总保存在 `D:/Keep/work/unified-cycle-three-videos`；这与此前仅Python原型结果不同，本节报告的是实际SDK回放。
