# 手机健身视频中的塌腕识别：文献与可迁移做法

检索截至 2026-11-18。目标是单目 RGB 手机视频里小尺度手腕的**局部状态**（正常／塌腕，即异常背伸／看不清），不是手腕有无、整个动作分类或精确角度测量。本次检索未找到在真实健身房、跨人和跨场景、含遮挡且有这三个标签的公开对口基准；下面区分直接证据和迁移假设。

## 最贴近腕部状态的证据

- **Ouled Laghzal 与 El Ouadi，Procedia Computer Science 2026：[汽车制造场景的腕部 CNN 分类＋RULA](https://www.sciencedirect.com/science/article/pii/S1877050926011683)**。是本次找到的最接近现有腕部图像分类架构的工作。出版方摘要称用真实工厂拍摄的 3,000 张腕部图像训练 CNN，区分姿态“可接受／不可接受”，报告准确率 94%；腕分类之外，另用姿态关键点做实时 RULA 工效学评估。只核实到摘要，骨干、按人划分、遮挡覆盖、类别明细和手机端延迟均未确认。94% 不是塌腕召回，不能与项目 E0 对比。[DOI](https://doi.org/10.1016/j.procs.2026.04.155)
- **Lee 等，IEEE THMS 2022：[Video-Based Automatic Wrist Flexion and Extension Classification](https://stacks.cdc.gov/view/cdc/230158/cdc_230158_DS1.pdf)**。最直接的任务先例。逐帧用 OpenPose 取肘、腕和中指掌指关节，以前臂轴和手轴的有符号夹角分屈曲／中立／背伸；采用工效学 ±15° 分界，不训练专用分类头，也没有“看不清”类。实验室是 16 人、61 段侧拍移网球视频的 1,464 帧（正文表 I），以投影到图像平面的光学动捕作参照，三类平均召回 72.40%，背伸召回 77.12%。工厂部分仅保留 262 张侧视帧，人工剔除检测失败帧，参照是可看双视角的人类观察者；三类平均召回 76.03%，背伸召回 91.95%（表 II），不能与手机健身端到端召回直接比较。非正对运动平面的补充试验角度 RMS 误差由 12.64° 升至 23.25°，该组平均分类召回并未下降（§IV-D）；前臂旋前／旋后可让真实背伸投影得近似中立（§V）。**几何适合作为可见侧视切片的诊断基线，不宜把 ±15° 或任意视角的 2D 角当作真值。**
- **2025–2026 单目角度验证**：[DeepLabCut 腕角研究](https://www.mdpi.com/2076-3417/15/7/3552) 在 16 人的受控场景用斜视 GoPro；最佳联合模型的一次划分中屈伸 MAE 为 10.9°（§3.3），掌指关节、腕中心、尺骨坐标比肘部坐标重要。研究使用可见标记，证据是“该保留哪些结构”，不是无标记手机精度。[MediaPipe 腕角验证](https://www.mdpi.com/2076-3417/16/3/1202) 用单台 1080p/60 fps GoPro、对照八机位光学系统；10 人坐姿、正对矢状面、完整腕活动范围，左右腕 RMSE 中位数分别为 9.59°／8.74°（表 1）。没有验证握器械、窄角度区分或跨视角泛化。
- **最近的手机数据源**：[MobiPhysio（2026）](https://pmc.ncbi.nlm.nih.gov/articles/PMC12992533/) 含 22 人、354 段腕背伸康复训练视频；全库按参与者、视角与采集条件组织（含实拍低光、抖动、遮挡、低分辨率等变体）。可借它的切片设计，或检查腕背伸素材能否用作辅助数据；这是主动做腕背伸的康复动作，标签是片段及动作评分，不是负重时的逐帧塌腕标签。

## 健身和局部状态类比

| 原始研究 | 能借什么；不能借什么 |
| --- | --- |
| [Fitness-AQA，ECCV 2022](https://www.ecva.net/papers/eccv_2022/papers_ECCV/html/5907_ECCV_2022_paper.php) | 真实健身房中，视角、光线、衣着和器械遮挡会破坏通用姿态估计，自监督的健身域特征在其错误分类任务上优于通用 2D/3D 姿态基线。深蹲、杠铃划船、过顶推举，不是专项塌腕基准。 |
| [Ko 等，IEEE Access 2024](https://doi.org/10.1109/ACCESS.2024.3516723)；[GymSense，IEEE SIEDS 2023](https://www.jasonforsyth.net/pdf/chowdhury-sieds-2023.pdf)；[Song 等，Sport Science 2025](https://www.kci.go.kr/kciportal/ci/sereArticleSearch/ciSereArtiView.kci?sereArticleSearchBean.artiId=ART003297567) | Ko 等用手机视频、YOLOv5 和 MediaPipe 评估卧推等动作，[发布的反馈项目](https://github.com/PSLeon24/AI_Exercise_Pose_Feedback#feedback)没有单列塌腕；GymSense 明确未测卧推腕角；Song 等确实比较了卧推中立腕和背伸腕，但设备是九台红外相机和无线肌电，不是单目识别实验。 |
| [BioCoach，CVPR 2026](https://openaccess.thecvf.com/content/CVPR2026/html/Ji_From_3D_Pose_to_Prose_Biomechanics-Grounded_Vision-Language_Coaching_CVPR_2026_paper.html) | 把动作阶段与关节运动质量用于流式反馈；值得借的是按动作阶段汇总证据，而非用大模型取代腕分类器。论文没有塌腕指标，也报告了极端视角、衣着和遮挡对骨架的影响。 |
| [Baek 等，IISE 2025](https://pubmed.ncbi.nlm.nih.gov/40745998/) | 单目 RGB 上先估 3D 手部骨架，再识别握工具的握型。12 人预设任务上宏 F1 89.4%；说明“关键点＋小分类头”可作为消融方向，不代表遮挡健身视频表现。 |
| [EgoForce，SIGGRAPH 2026](https://dfki-av.github.io/EgoForce/) | 联合手与前臂裁剪做 3D 恢复，前臂缺失时以缺失标记与先验补全。支持比较仅手腕与手＋前臂输入；头戴近景、指标是 3D 关键点误差，补全的姿态不等于拍到了证据，不应据此对遮挡帧强制报正常。 |
| [WiLoR，CVPR 2025](https://rolpotamias.github.io/WiLoR/)；[MediaPipe Hands（2020）](https://arxiv.org/abs/2006.10214) | 如果问题是上游找不到手，WiLoR 的复杂光照、遮挡数据和先定位再重建流程可作离线对照；其手部网络不判塌腕。MediaPipe Hands 有端侧追踪先例，但[手关键点](https://developers.google.com/edge/mediapipe/solutions/vision/hand_landmarker)不含前臂；若与人体姿态模型联合，用映射回同一帧的 2D 坐标做对照，不直接混用两个模型各自定义的 3D 坐标。 |
| [RT-BENE，ICCVW 2019](https://openaccess.thecvf.com/content_ICCVW_2019/html/GAZE/Cortacero_RT-BENE_A_Dataset_and_Baselines_for_Real-Time_Blink_Estimation_in_ICCVW_2019_paper.html)；[ReflecTrace，IUI 2026](https://lclab.org/projects/reflectrace) | RT-BENE 从眼睛 ROI 做开／闭分类，基线含 MobileNetV2，数据另标极端角度和标注分歧导致的不确定（不是三分类模型）。ReflecTrace 报告商品手机上的眼部 ROI 管线约 22 ms 端到端，用于角膜反射交互；支持测整条本机管线，不是腕模型的延迟估计。 |

## 对现有 224×224 MobileNetV3-Small 的优先验证

项目旧验证划分：[E0/E1 报告](D:/Keep/MobileNetV3-Small/runs/E0_E1_20261117-182600/REPORT.md)中，E0 三种子平均宏 F1 66.39%、塌腕召回 46.68%，约 51.4% 的真实塌腕判成正常；E1 分别 65.85%、45.15%；[E2](D:/Keep/MobileNetV3-Small/runs/20261118-124039-955555/val_metrics.json)仅 seed 42，塌腕召回从同种子的 45.21% 到 43.49%。这是历史验证，不是现测试集证据；不足以证明所有低光增强都无效，足够支持先排查漏掉的是哪种证据，而不是继续加大全局亮度扰动。

1. **先判断信息是否在图里。** 对同一批漏判对照原视频、原生像素与实际 ROI；标记手轴或前臂出框、器械遮挡、镜头前伸、低光／模糊、临界动作及可见却误判。特别复核前臂朝镜头造成的投影缩短，不能把短投影当作可靠的裁剪尺度。比较当前 crop 与同分辨率、保留掌指关节至远端前臂的定向 crop，别盲目放大裁框而让腕占比更小。可用 [Finer-CAM（CVPR 2025）](https://arxiv.org/abs/2501.11309) 对比塌腕与正常的判别区域，结合手／前臂与背景遮罩对照；热图本身不是因果证明。
2. **让“看不清”真正表示证据不足。** 满足侧视和关键点可见度条件时，把手轴／前臂夹角作为辅助特征或独立基线；视角不适合时不使用硬阈值。优先补采可确认的困难正样本（暗处、快动作、跨器械、跨人），与确实不可判的帧分开；在连续可见帧上比较短窗口聚合与单帧，避免跨遮挡、跨手或跨人沿用上一结论。
3. **固定验证协议再比较。** 按人、原视频／拍摄场次分组，另留未见健身房或设备；同时报塌腕召回、精确率和误报、可判覆盖率及端到端召回（含 ROI 失败），分层报告真实低光、模糊、遮挡、视角和裁剪前腕部像素尺寸。在目标手机按实际相机帧率测整条链的延迟及有效反馈延迟。以上是待验证的迁移假设，不是这些论文给出的产品收益。
