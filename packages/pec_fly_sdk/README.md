# pec_fly_sdk

支持蝴蝶机夹胸与三种推胸的纯 Dart 因果评价 SDK，抽取自 Ultralytics `yolo-flutter-app` 基线。不依赖
Flutter、相机、网络、文件系统、模型权重、音频或全局可变状态。基于冻结的配置快照做确定性逐帧评价；isolate、
资产、推理与界面由移动端适配层负责。

```dart
import 'package:pec_fly_sdk/pec_fly_sdk.dart';

final session = PecFlySession.createSession(config, view: 'front');
for (final frame in frames) {
  final result = session.update(frame); // row + events + active_rules + errors/successes
}
final summary = session.finish('right_censored');
```

## 文档
- `doc/API.md`——公开 API 与生命周期、非法调用处理。
- `doc/PROTOCOL.md`——输入/输出协议（COCO-17、时间戳、结果状态）。
- `doc/BOUNDARIES.md`——算法/移动端/前端/后端职责。
- `doc/ADDING_ACTIONS.md`——新增动作的「仅改配置」vs「需新增代码」。
- `doc/CONFIG.md` + `doc/migration/MIGRATION.md`——schema（1.0）、校验、迁移（空操作）。
- `doc/REPLAY_REPORT.md`——行为等价证据（11 个线上指标场景，max_delta 0.0）。
- `doc/PERFORMANCE.md`——已测桌面延迟/内存（非手机数字）。
- `doc/THIRD_PARTY.md`——依赖与算法来源清单。
- `doc/LIMITATIONS.md`——已知限制 + 商用前待办清单。

## 运行
```
dart pub get
dart analyze      # 库代码严格检查零问题
dart test         # 单测、差分与配置回归测试
dart tool/replay.dart <input.jsonl> <output.jsonl>   # 独立回放
```

## 状态（诚实）
核心评价器已是强类型原生 Dart（`lib/src/evaluator/`、`lib/src/numeric/`、`lib/src/session/`），
不再包含 Python 仿真层或 `Map<String,dynamic>` 内部状态。行为已在 11 个线上 150° 打开角场景上与出厂基线
逐字段一致（max_delta 0.0）。旧的 `opening_shortfall_ratio` 打开指标不再支持，配置里出现会在创建会话时被
明确拒绝。本 SDK **不**声称商用级——见 `doc/LIMITATIONS.md`。


本副本支持蝴蝶机、坐姿推胸、平板推胸、坐姿上斜推胸，共用周期状态机。三种推胸采用可配置双侧投影，动作特征、机位参照和周期参数分别配置；平板和上斜当前仅启用计数。沿用原PecFlySession接口，详见[统一周期与新增动作规范](doc/ADDING_ACTIONS.md)。
