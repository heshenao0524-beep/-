# 性能 — 已测（桌面）+ 未测项

> ⚠️ 以下全部是构建机上的**桌面 x64 Dart** 实测，**不能**预测手机 **arm64** AOT。按任务约束，桌面 Dart
> 结果不替代设备端 AOT 结论。设备端数字需要用 Android 工具链构建 profile APK（本机无该工具链——见
> `LIMITATIONS.md`）。

## 测试环境
- CPU/OS：Windows x64（构建机）。
- Dart：3.13.7（stable），Flutter SDK 3.47.8，位于 `D:/Keep/sdk/flutter`。
- 构建模式：`dart compile exe`（AOT）。
- 负载：回放 `angle_normal`（231 帧）× 150 次 = 34,650 次计时的 `update()` 调用；内存用同一输入循环喂 40,000 帧
  的单次连续会话。
- 对照：同机、同输入、同方法下，对基线评价器（`delivery/yolo-flutter-app-main/example/lib/fitness`）测一遍。

## 每帧延迟 — `update()`（AOT，x64，三次运行的范围）
| 指标 | 基线评价器 ms | 类型化 SDK ms |
|---|---|---|
| p50 | 0.388–0.391 | 0.054 |
| p95 | 0.605–0.617 | 0.082–0.087 |
| p99 | 1.445–1.463 | 0.340–0.342 |
| max | 2.99–3.91 | 1.20–1.31 |

在这台机器上，类型化 SDK 的 p50 约为基线的 1/7。这是桌面 x64 AOT 数字，不代表手机 arm64。差异来自去掉了
Python 风格的动态分发层，但本次没有做逐项归因，不展开解释。

## 内存 — 长会话的有界性（x64 AOT，整进程 RSS）
单次连续会话喂入 40,000 帧（约 22 分钟 @30fps）：
```
基线评价器： 18 → 57 → 57 → 57 → 57 → 57 → 57 → 57 → 57   MB
类型化 SDK： 17 → 60 → 73 → 59 → 59 → 60 → 60 → 60 → 59   MB
```
两者都有界，没有随帧数增长的漂移（history 队列 `maxlen = 4096`）。类型化 SDK 稳态约高 2–3 MB，中间有一次
73 MB 的峰值，随后回落。这是整进程 RSS（含 Dart 运行时），不是 SDK 对象本身的大小。**类型化重写没有降低内存**，
此前文档里"可能略减"的推测没有被测量支持。

## 编译代码体积（x64 AOT，仅供参考）
- `replay.exe`（算法 + 回放/JSON 框架）：约 6.85 MB（此前 `_legacy` 版本约 7.39 MB）。
- 这是 x64 可执行文件整体大小，不是 arm64 对 Android APK 的贡献。

## 复现
```
cd packages/pec_fly_sdk
dart compile exe tool/bench.dart -o bench.exe && ./bench.exe <input.jsonl> 150
dart run tool/mem_probe.dart <input.jsonl> 40000
```

## 未测（缺口，如实说明）
- Android arm64 AOT 的每帧延迟、内存、对 APK 的体积贡献——本机无 Android 工具链。
- 实时相机流下的 isolate 消息开销 / 结果积压——需在真机上跑 App。本次**不**声称任何提速或体积缩减；本
  重构只是把同一算法搬迁，无设备端实测不断言性能变化。
