# 聆悦健身（Lumi AI 私教）

基于 Flutter、端侧实时姿态与腕部识别、千问实时语音构建的 AI 私教健身客户端。

## 核心特性

- **端侧姿态计数与形态纠错**：内置 YOLO 640/320 姿态模型、腕部塌腕分类模型与 `pec_fly_sdk` 因果规则引擎，覆盖蝴蝶机夹胸、坐姿推胸、平板推胸、上斜推胸、哑铃侧平举、坐姿推肩、俯身反向飞鸟七大动作。
- **Lumi 实时语音带教**：从首页「开始 AI 指导」或单动作详情页进入统一训练流程（动作演示 → 机位引导 → 准备确认 → 起组倒数 → 情境自适应组中带练 → 组间休息与复盘）。端侧算法持续提供动作观察，训练语音通过 `qwen3.8-omni-flash-realtime` 生成，显式指定音色 `Tina` 播放下行 PCM。断网时自动降级保留屏幕状态、端侧计数与非人声提示音。
- **AI 教练对话页**：支持文字与按住说话流式问答，接入排期查询、训练实绩与录像核对、个人资料与身体数据记录、长期偏好与生理期关怀记忆。
- **教练对话与电话**：文字、按住说话、主动拨号、接听提醒和实时带训共用 `qwen3.8-omni-flash-realtime / Tina`。可以在对话中指定下一次训练提醒电话的来电时刻。支持用户主动拨打及定时训练前提醒来电，语音查看排期、单次推迟或长期修改训练时间、记录偏好与身体状况，挂断后自动生效并在对话框生成变更通知。
- **观测边界**：七个动作都传送可见的相位和行程。已开启的肩、肘等测量只作背景；正式规则判定单独传送，没看清不算通过。Android 的坐姿推胸、上斜推胸、平板推胸和坐姿推肩默认启用塌腕分类器；同人同帧确认后即送教练，不等单次结束。平板推胸没有启用肩肘正式规则，侧平举、推肩和反向飞鸟的试验阈值不当成正式纠错。
- **安全与日志脱敏**：网络请求、会话与异步异常统一经结构化日志记录，自动脱敏密码、短信验证码与鉴权令牌。

## 环境要求

请先安装兼容 `Dart SDK ^3.12.2` 的 Flutter SDK，并确认环境正常：

```sh
flutter doctor
```

需要单独验证千问 Omni Realtime 语音来源时，可在本机配置开发测试密钥 `QIANWEN_API_KEY`，显式运行：

```sh
flutter test tool/diagnostics/live_voice_origin_test.dart
```

该诊断使用合成提示与静音输入，不开麦、不外放，逐帧比对真实网关下行与生产语音桥送播的 PCM。常规回归测试不依赖云端服务。

## 快速开始

安装依赖并运行：

```sh
flutter pub get
flutter run
```

常用质量检查命令：

```sh
dart format .
flutter analyze --no-pub
flutter test --no-pub
```

## 构建说明

`.env` 会作为 Flutter 资源打包。用于分发或安装到真机的正式包中，`.env` 仅允许包含公开配置（`APP_VERSION` 与公开 HTTPS `LINA_API_BASE_URL`），严禁写入千问长期开发密钥；正式客户端统一向业务后端 `/app/qwen/realtime/credential` 按需换取短期临时令牌。

Android Release 构建需在本机或 CI 私密的 `android/key.properties` 中配置正式签名（`storeFile`、`storePassword`、`keyAlias`、`keyPassword`，切勿提交至仓库），再执行：

```sh
flutter build apk
```

iOS 构建：

```sh
flutter build ios
```

## 相关文档

- [历史 Audio Live 协议联调记录](docs/qwen-audio-live.md)
- [真机测试清单](docs/真机测试清单.md)
- [记忆接口约定](docs/lina-memory-api.md)
- [偏好训练时间接口约定](docs/lina-preferred-time-api.md)
- [腕部塌腕识别参考](docs/wrist-small-part-literature.md)
